#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source_dir="$project_dir/Sources"
output_dir="$project_dir/build"
app_dir="$output_dir/AI 사용량 위젯.app"

mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$output_dir/module-cache"
cp "$source_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$source_dir/usage.py" "$app_dir/Contents/Resources/usage.py"
icon_dir="$output_dir/icon-sizes"
mkdir -p "$icon_dir"
for size in 16 32 64 128 256 512 1024; do
    sips -z "$size" "$size" "$source_dir/AppIcon.png" --out "$icon_dir/$size.png" >/dev/null
done
python3 - "$icon_dir" "$app_dir/Contents/Resources/AppIcon.icns" <<'PYICON'
from pathlib import Path
import struct
import sys

source, destination = map(Path, sys.argv[1:])
types = ((16, b"icp4"), (32, b"icp5"), (64, b"icp6"), (128, b"ic07"),
         (256, b"ic08"), (512, b"ic09"), (1024, b"ic10"))
chunks = []
for size, kind in types:
    image = (source / f"{size}.png").read_bytes()
    chunks.append(struct.pack(">4sI", kind, len(image) + 8) + image)
payload = b"".join(chunks)
destination.write_bytes(struct.pack(">4sI", b"icns", len(payload) + 8) + payload)
PYICON

xcrun --sdk macosx swiftc -parse-as-library \
    -target "$(uname -m)-apple-macos14.0" \
    -module-cache-path "$output_dir/module-cache" -O \
    "$source_dir/Widget.swift" "$source_dir/AccountProcesses.swift" -o "$app_dir/Contents/MacOS/DesktopQuota"

plutil -lint "$app_dir/Contents/Info.plist"
codesign --force --sign - "$app_dir"
codesign --verify --strict "$app_dir"
printf 'Built %s\n' "$app_dir"
