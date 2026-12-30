<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/AppIcon.icon/Assets/heckmeck-dark.png">
    <img src="assets/AppIcon.icon/Assets/heckmeck-bright.png" width="112" alt="Heckmeck app icon">
  </picture>
</p>

<h1 align="center">Heckmeck</h1>

<p align="center">
  A macOS and browser thermal camera viewer for the <strong>HIKMICRO Mini2Plus V2</strong>.<br>
  Preview live video, inspect raw thermal recordings, and share the preview with OBS.
</p>

<p align="center">
  Heckmeck is an independent project with no affiliation with or endorsement from HIKMICRO.
</p>

<p align="center">
  <a href="#build-and-run">macOS</a> ·
  <a href="#web-preview">Web preview</a> ·
  <a href="#obs-and-virtual-camera">Use with OBS</a> ·
  <a href="docs/camera-protocol.md">Camera protocol</a> ·
  <a href="LICENSE.md">MIT License</a>
</p>

<p align="center">
  <a href="assets/heckmeck-screenshot.png">
    <img src="assets/heckmeck-screenshot.png" width="840" alt="Heckmeck showing a live thermal image in the Iron palette, with markers and Celsius readings for the hottest and coolest points">
  </a>
</p>

## Build and run

Use macOS 14 or later, Rust 1.85 or newer, and the Xcode Command Line Tools with Swift 6.
With Xcode 26 or later available, the build packages both icon appearances for macOS 26 and later. The bright icon is used on older macOS releases and in builds made with Command Line Tools alone.

```sh
sh tools/build-macos-preview.sh
open 'target/macos/Heckmeck.app'
```

To install Heckmeck for your macOS user, run these commands from the repository after building. If you’re upgrading, quit Heckmeck and move the old copy in `~/Applications` to the Trash first. `ditto` merges into an existing bundle, so copying over it can leave files from the old build.

```sh
ditto target/macos/Heckmeck.app "$HOME/Applications/Heckmeck.app"
open "$HOME/Applications/Heckmeck.app"
```

Connect the camera and click **Live Preview**. Grant camera access when macOS asks. Choose **Iron** or **Gray** in the sidebar. **Rotate 90°** turns the image clockwise with each click. **Mirror Image** flips the displayed image left to right at any rotation. **Temperature Scale** overlays the selected palette with the camera’s minimum and maximum Celsius readings when available. The scale is approximate because the camera adjusts the preview brightness separately.

Heckmeck remembers whether Live Preview is enabled and resumes when the camera reconnects, including after relaunch. Click **Stop Live Preview** or open a recording to turn off Live Preview. Heckmeck also remembers the palette, mirror setting, rotation, and temperature-scale toggle.

Click **Take Snapshot** to save the current live or recorded image as a PNG in macOS Photos. The snapshot includes the current palette, rotation, mirror setting, temperature markers, and scale if enabled. Grant Photos access when macOS asks.

Enable **Temperature at Pointer** in the sidebar to see an estimated Celsius reading as you move over a live or recorded image. Heckmeck remembers this setting between launches.

## OBS and virtual camera

The build looks for OBS in `/Applications/OBS.app`. If OBS is installed elsewhere, set `HECKMECK_OBS_APP` to its app bundle path before building.

With Xcode installed, the build downloads a pinned Syphon revision on the first build. That revision identifies the shared frames as BGRA, which OBS's Metal renderer requires to import them. Install Xcode's Metal Toolchain component if prompted. Command Line Tools-only builds use the Syphon framework bundled with OBS.

For OBS Studio 33.0.3, select **OpenGL** under **Settings → Advanced → Video → Renderer**, then restart OBS. In this version the Syphon Client can show a solid color under Metal even after it imports the frame at full size.

1. Click **Start Syphon** in Heckmeck.
2. In OBS, add a **Syphon Client** source and select **Heckmeck Thermal**. The feed follows the palette, mirror, rotation, and scale settings. It uses 256×192 in landscape and 192×256 in portrait. Turning on **Temperature Scale** increases the feed to 1024×768 or 768×1024 so the labels stay sharp.
3. For use in another app, click **Start Virtual Camera** in OBS and select **OBS Virtual Camera** there. [OBS Virtual Camera guide](https://obsproject.com/kb/virtual-camera-guide)

Live Preview and Syphon can run independently. They share one camera connection when both are on. If the camera is unplugged, Syphon stays visible in OBS and shows black until the camera reconnects. **Stop Syphon** removes the source.

## Web preview

Use Node.js 22.12 or later.

```sh
cd web
npm ci
npm run dev
```

The Vite dev server prints the local URL and provides hot reloading. Run `npm run build` to produce the static site in `web/dist`, or `npm run preview` to serve the build locally. Camera access requires HTTPS or localhost. Recordings, snapshots, and camera processing stay in the browser.

The app opens with a sample from the Mini2Plus V2. Click **Start camera** and allow camera access to use a webcam. **Auto-detect** tries the native 256×344 packed stream first and falls back to standard camera video when that mode is unavailable. Select **Mini2Plus V2 · 256×344** to require the packed stream, or **Standard webcam** for regular color video.

The packed webcam preview uses the luminance samples that survive browser video conversion and interpolates the missing columns. The app shows the minimum, maximum, and color scale when it can decode the live temperature summary. **Temperature at pointer** estimates Celsius from the sensor data in a supported live stream or raw recording. A leading **≈** marks estimated readings. The app uses WebGL2 for thermal palettes with a Canvas 2D fallback. WebUSB cannot claim the camera’s protected USB Video Class interface from a normal webpage. [WebUSB interface protection](https://usb.spec.whatwg.org/#has-a-protected-interface-class)

For OBS, click **Hide controls** to show the preview against black across the browser viewport. A pointer movement or tap briefly reveals **Show controls**. Press **Esc** to restore the controls from the keyboard. Capture the window or screen in OBS. Browser fullscreen can remove the browser’s own toolbar and tabs.

Run `npm test` from `web` to check the decoder, palette, and orientation against the shared raw fixture.

To publish the web app, select **GitHub Actions** as the source under **Settings → Pages**. The **Deploy Heckmeck Web** workflow tests and builds the app and publishes `web/dist` when the web app or sample changes on `main`. You can also run it from the Actions tab.

## Project layout

- [`crates/heckmeck-core`](crates/heckmeck-core) contains the portable frame decoder, palettes, and command-line renderer.
- [`crates/heckmeck-bridge`](crates/heckmeck-bridge) exposes the decoder to the Swift app through a C interface.
- [`macos`](macos) contains the SwiftUI app, native camera capture, Syphon output, and macOS recording test.
- [`web`](web) contains the static TypeScript preview and its Vite build.
- [`tests/fixtures`](tests/fixtures) holds recorded frames shared by the Rust and macOS tests. [`tools`](tools) contains build and capture scripts.

## Recordings and tests

Select **Open Recording…** to scrub a saved raw capture. A recording contains consecutive 176,128-byte camera payloads with the USB transport headers removed. To extract them from a USBPcap trace that includes the camera descriptor and active video stream, run the following command.

```sh
python3 tools/extract-usb-recording.py capture.pcapng.gz capture.raw
```

The command-line renderer writes a 256×192 PPM and reports the frame’s hot and cold codes and positions. Its frame index starts at zero.

```sh
cargo run --bin heckmeck-render -- tests/fixtures/mini2plus-v2.raw preview.ppm iron 0
cargo test --workspace --locked
sh tools/test-macos-recording.sh
```

The Rust tests exercise the command-line renderer with [captured frames](tests/fixtures/README.md). The macOS test opens the same recording through the viewer’s Swift and Rust bridge. Both run without a camera.

See the [camera protocol](docs/camera-protocol.md) for the USB transport, frame layout, and temperature fields.
