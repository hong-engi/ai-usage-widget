#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source_dir="$project_dir/Sources"
output_dir="$project_dir/build"
app_dir="$output_dir/AI 사용량 위젯.app"

mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$output_dir/module-cache"
cp "$source_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$source_dir/usage.py" "$app_dir/Contents/Resources/usage.py"
xcrun --sdk macosx swiftc -parse-as-library \
    -target "$(uname -m)-apple-macos14.0" \
    -module-cache-path "$output_dir/module-cache" -O \
    "$source_dir/Widget.swift" "$source_dir/AccountProcesses.swift" -o "$app_dir/Contents/MacOS/DesktopQuota"

plutil -lint "$app_dir/Contents/Info.plist"
codesign --force --sign - "$app_dir"
codesign --verify --strict "$app_dir"
printf 'Built %s\n' "$app_dir"
