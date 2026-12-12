#!/bin/sh
set -eu

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
build_dir="$repo_dir/target"
architecture=$(uname -m)
app_dir="$build_dir/macos/Heckmeck.app"
obs_dir=${HECKMECK_OBS_APP:-/Applications/OBS.app}
syphon_source="$obs_dir/Contents/Frameworks/Syphon.framework"
syphon_license="$obs_dir/Contents/PlugIns/mac-syphon.plugin/Contents/Resources/syphon_license.txt"
frameworks_dir="$app_dir/Contents/Frameworks"
syphon_dest="$frameworks_dir/Syphon.framework"

developer_dir=${DEVELOPER_DIR:-$(xcode-select -p)}
standard_xcode=/Applications/Xcode.app/Contents/Developer
if [ -z "${DEVELOPER_DIR:-}" ] && [ ! -x "$developer_dir/usr/bin/xcodebuild" ] &&
    [ -x "$standard_xcode/usr/bin/xcodebuild" ]; then
    developer_dir=$standard_xcode
fi

set --
if [ -f "$syphon_source/Syphon" ] && [ -f "$syphon_source/Resources/default.metallib" ] &&
    [ -f "$syphon_license" ]; then
    if [ -x "$developer_dir/usr/bin/xcodebuild" ]; then
        syphon_build="$build_dir/syphon"
        DEVELOPER_DIR="$developer_dir" sh "$repo_dir/tools/build-macos-syphon.sh" "$syphon_build" "$architecture"
        syphon_source="$syphon_build/product/Syphon.framework"
        syphon_license="$syphon_build/product/Syphon-License.txt"
    else
        printf '%s\n' "Using OBS's bundled Syphon framework. If the source opens at 0×0, use OBS's OpenGL renderer." >&2
    fi
    mkdir -p "$frameworks_dir" "$app_dir/Contents/Resources"
    rm -rf "$syphon_dest"
    ditto --norsrc "$syphon_source" "$syphon_dest"
    cp "$syphon_license" "$app_dir/Contents/Resources/Syphon-License.txt"
    set -- -I "$repo_dir/macos/CSyphon" -F "$frameworks_dir" -framework Syphon \
        -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
else
    rm -rf "$syphon_dest"
    rm -f "$app_dir/Contents/Resources/Syphon-License.txt"
fi

cargo build --locked --manifest-path "$repo_dir/Cargo.toml" --target-dir "$build_dir" \
    --release --package heckmeck-bridge
mkdir -p "$app_dir/Contents/MacOS"
swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
    -target "$architecture-apple-macosx14.0" -module-cache-path "$build_dir/swift-cache" \
    -I "$repo_dir/macos/CHikmicro" "$repo_dir"/macos/Sources/*.swift \
    "$@" "$build_dir/release/libheckmeck_bridge.a" -o "$app_dir/Contents/MacOS/Heckmeck"
cp "$repo_dir/macos/Info.plist" "$app_dir/Contents/Info.plist"
sh "$repo_dir/tools/build-macos-icon.sh" "$app_dir"
if [ "$#" -gt 0 ]; then
    codesign --force --sign - "$syphon_dest"
fi
codesign --force --sign - "$app_dir"
codesign --verify --deep --strict "$app_dir"
printf '%s\n' "$app_dir"
