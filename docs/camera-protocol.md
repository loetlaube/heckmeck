# Mini2Plus V2 camera protocol

Heckmeck consumes the Mini2Plus V2’s packed 256×344 stream. The camera advertises it as YUY2, and macOS exposes it as `yuvs`. In this mode, the payload combines a 256×192 thermal sensor plane, metadata, and a camera-rendered preview. The [Rust decoder](../crates/heckmeck-core/src/frame.rs) takes a complete payload. Native capture and USB trace extraction supply those bytes.

## USB transport

The tested revision `0x0409` enumerates as `HIK Camera` with USB vendor and product ID `2bdf:0102`. It exposes UVC 1.1 with VideoControl interface 0, VideoStreaming interface 1, and bulk IN endpoint `0x81`. The control interface has vendor extension unit 10 with GUID `a29e7641-de04-47e3-8b2b-f4341aff003b`.

Two Windows USBPcap captures negotiated YUY2 format index 1 and frame index 1 at 25 fps. The 34-byte UVC Commit on interface 1 set `dwFrameInterval=400000`, `dwMaxVideoFrameSize=209920`, and `dwMaxPayloadTransferSize=4690`. The measured frame rate was approximately 25 fps and complete payloads were 176,128 bytes. One trace issued extension-unit command `03 05` on selector 5 and wrote `01 09` to selector 3 before streaming. Heckmeck selects 256×344 through AVFoundation. It relies on macOS UVC negotiation for live capture.

A complete frame in the first trace used 39 transfers of 4,422 bytes, another of 3,750 bytes, and a 2-byte EOF transfer. Those lengths include the UVC payload header. The [USBPcap extractor](../tools/extract-usb-recording.py) filters by the camera’s device descriptor and bulk endpoint. For each completed bulk transfer it reads the header length, strips the header, assembles data under the current frame ID (FID, bit 0), and closes the frame on EOF (bit 1). It discards frames with incomplete transfers, the UVC error bit (bit 6), unexpected lengths, or missing markers. [USBPcap packet format](https://github.com/desowin/usbpcap/blob/master/USBPcapDriver/include/USBPcap.h)

## Packed frame layout

Offsets are hexadecimal byte offsets into the assembled frame. End offsets are exclusive. Planes are in row order with their origin at the upper left.

| Byte range | Contents |
| --- | --- |
| `0x00000`–`0x18000` | 256×192 little-endian 16-bit sensor counts |
| `0x18000`–`0x18800` | Device metadata and padding. Bytes `dd cc bb aa` at `0x18200` mark the block. |
| `0x18800`–`0x24800` | 256×192 8-bit preview luminance |
| `0x24800`–`0x2a800` | Preview chroma. All 24,576 bytes were `0x80` in the reference captures. |
| `0x2a800`–`0x2b000` | Thermal summary and padding. The first two little-endian words are `0xffff` and `0xeeee`. |

The decoder verifies the frame length and both markers. It exposes the sensor counts and the opaque metadata blocks. The palette renderer maps the luminance plane directly to RGB8. The camera has already adjusted this plane for display.

The macOS capture path strips Core Video row padding before validation. Some captured buffers had the expected markers and entire sensor rows of `0x00`, `0x80`, or `0xff`. The live path skips buffers with any of these fill rows and continues showing the last usable frame.

## Thermal summary

After the two marker words, the summary contains six little-endian 16-bit values.

| Byte offset | Field |
| --- | --- |
| `0x2a804` | Maximum temperature code |
| `0x2a806` | Maximum x coordinate |
| `0x2a808` | Maximum y coordinate |
| `0x2a80a` | Minimum temperature code |
| `0x2a80c` | Minimum x coordinate |
| `0x2a80e` | Minimum y coordinate |

Coordinates range from 0 to 1000 on each axis. Convert them to pixel indices with `round(x × 255 / 1000)` and `round(y × 191 / 1000)`. The decoder hides the summary if either point is out of range, the maximum code is zero, or the minimum code exceeds the maximum. The image is still available in these cases. The observed summary updated at about 2.5 Hz while video ran at 25 fps.

The viewer displays the summary codes as Celsius using `code / 64 − 50`. For example, codes 4591 and 4226 give 21.7 °C and 16.0 °C to one decimal place, matching the temperature readouts captured in the same session. Per-pixel sensor counts require a separate calibration whose conversion is still unverified. The pointer tooltip estimates temperatures by mapping the sensor plane's count range linearly to the camera's latest reported temperature range. It omits the reading when the sensor plane has fill rows or a flat count range, or when the summary is unavailable.

Chromium on macOS exposes the tested camera as 256×344 NV12. Luminance preserves the low bytes of the summary words on row 340. In that capture path, NV12 keeps the upper row's chroma and filters each channel horizontally with `round((previous + 3 × current) / 4)`. The first sample of each channel preserves its marker byte. The web decoder inverts the filter and checks the resulting codes and coordinates. When two high bytes are possible, the resulting temperatures differ by 4 °C. Heckmeck displays their midpoint as an estimate and omits markers whose positions are ambiguous.

The web pointer estimate uses the sensor plane's luminance bytes and the chroma data available in the browser. When chroma was subsampled, nearby sensor counts guide high-byte reconstruction. The estimate maps those recovered counts across the live temperature range and can be less accurate near sharp temperature boundaries.

## Capturing samples

Use the [capture probe](../tools/capture.swift) to save native payloads independently of the viewer. The output is a concatenation of packed frames.

```sh
probe_dir=$(mktemp -d)
swiftc -warnings-as-errors -parse-as-library \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker "$PWD/tools/CaptureInfo.plist" \
  macos/Sources/NativeCamera.swift tools/capture.swift -o "$probe_dir/heckmeck-capture"
"$probe_dir/heckmeck-capture" 344 "$probe_dir/256x344.raw"
```

The [test fixture](../tests/fixtures/README.md) contains two reference frames suitable for offline end-to-end rendering tests.
