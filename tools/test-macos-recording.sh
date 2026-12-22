#!/bin/sh
set -eu

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
build_dir="$repo_dir/target"
test_dir="$build_dir/macos"
architecture=$(uname -m)

cargo build --locked --manifest-path "$repo_dir/Cargo.toml" --target-dir "$build_dir" \
    --release --package heckmeck-bridge
mkdir -p "$test_dir"
swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    -target "$architecture-apple-macosx14.0" -module-cache-path "$build_dir/swift-cache" \
    -I "$repo_dir/macos/CHikmicro" "$repo_dir/macos/Sources/Recording.swift" \
    "$repo_dir/macos/Sources/ThermalPresentation.swift" \
    "$repo_dir/macos/Tests/RecordingCheck.swift" "$build_dir/release/libheckmeck_bridge.a" \
    -o "$test_dir/recording-check"
"$test_dir/recording-check" "$repo_dir/tests/fixtures/mini2plus-v2.raw"
