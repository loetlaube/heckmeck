#!/bin/sh
set -eu

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
app_dir=$1
icon_document="$repo_dir/assets/AppIcon.icon"
resources="$app_dir/Contents/Resources"
info_plist="$app_dir/Contents/Info.plist"
work_dir=$(mktemp -d "$repo_dir/target/macos/icon.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

developer_dir=${DEVELOPER_DIR:-$(xcode-select -p)}
standard_xcode=/Applications/Xcode.app/Contents/Developer
if [ -z "${DEVELOPER_DIR:-}" ] && [ ! -x "$developer_dir/usr/bin/actool" ] &&
    [ -x "$standard_xcode/usr/bin/actool" ]; then
    developer_dir=$standard_xcode
fi

mkdir -p "$resources"
if [ -x "$developer_dir/usr/bin/actool" ]; then
    xcode_major=$(DEVELOPER_DIR="$developer_dir" xcodebuild -version 2>/dev/null |
        awk '/^Xcode / { split($2, version, "."); print version[1] }')
    if [ "${xcode_major:-0}" -ge 26 ]; then
        deployment_target=$(plutil -extract LSMinimumSystemVersion raw "$info_plist")
        DEVELOPER_DIR="$developer_dir" xcrun actool "$icon_document" \
            --compile "$work_dir" --platform macosx --target-device mac \
            --minimum-deployment-target "$deployment_target" --app-icon AppIcon \
            --output-format human-readable-text --output-partial-info-plist "$work_dir/IconInfo.plist"
        cp "$work_dir/Assets.car" "$work_dir/AppIcon.icns" "$resources/"
        icon_name=$(plutil -extract CFBundleIconName raw "$work_dir/IconInfo.plist")
        plutil -insert CFBundleIconName -string "$icon_name" "$info_plist"
        exit 0
    fi
fi

iconset="$work_dir/AppIcon.iconset"
bright="$icon_document/Assets/heckmeck-bright.png"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    double_size=$((size * 2))
    sips -z "$size" "$size" "$bright" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$double_size" "$double_size" "$bright" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
rm -f "$resources/Assets.car"
