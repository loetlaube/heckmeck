#!/bin/sh
set -eu

work_dir=$1
architecture=$2
revision=71351d4b484cd2d1917867f7846a5cdca724552d
checksum=9196aceb663bc87a3d9981fb993135cafb23a7df7a832d4cac5138925b6bbb1d
archive="$work_dir/Syphon-$revision.tar.gz"
source_dir="$work_dir/Syphon-Framework-$revision"

mkdir -p "$work_dir"
if [ ! -f "$source_dir/Syphon.xcodeproj/project.pbxproj" ]; then
    if [ ! -f "$archive" ]; then
        download=$(mktemp "$work_dir/download.XXXXXX")
        trap 'rm -f "$download"' EXIT
        curl --fail --location --silent --show-error \
            "https://codeload.github.com/Syphon/Syphon-Framework/tar.gz/$revision" -o "$download"
        printf '%s  %s\n' "$checksum" "$download" | shasum -a 256 -c -
        mv "$download" "$archive"
    else
        printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
    fi
    tar -xzf "$archive" -C "$work_dir"
fi

# This revision tags the shared IOSurface as BGRA, which OBS's Metal renderer requires.
xcodebuild -project "$source_dir/Syphon.xcodeproj" -scheme Syphon \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$work_dir/derived" -quiet \
    CONFIGURATION_BUILD_DIR="$work_dir/product" CLANG_MODULE_CACHE_PATH="$work_dir/clang-cache" \
    ARCHS="$architecture" MACOSX_DEPLOYMENT_TARGET=14.0 CODE_SIGNING_ALLOWED=NO
cp "$source_dir/License.txt" "$work_dir/product/Syphon-License.txt"
