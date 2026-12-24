#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source_dir="$project_dir/Sources"
output_dir="$project_dir/build"
app_dir="$output_dir/AI 사용량 위젯.app"
launcher_dir="$output_dir/Claude 3.app"
account_sources=("$source_dir/AccountProcesses.swift" "$source_dir/AccountProfiles.swift" "$source_dir/DuetProfiles.swift")
swift_flags=(-parse-as-library -target "$(uname -m)-apple-macos14.0" -module-cache-path "$output_dir/module-cache" -O)

mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$output_dir/module-cache"
cp "$source_dir/Info.plist" "$app_dir/Contents/Info.plist"
cp "$source_dir/usage.py" "$app_dir/Contents/Resources/usage.py"
cp "$source_dir/login.py" "$app_dir/Contents/Resources/login.py"
# Remove obsolete generated Terminal login commands from incremental builds.
for number in 1 2 3; do
    command_path="$app_dir/Contents/Resources/Claude $number.command"
    if cmp -s "$source_dir/ClaudeLogin.command" "$command_path"; then
        unlink "$command_path"
    fi
done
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

xcrun --sdk macosx swiftc "${swift_flags[@]}" \
    "$source_dir/ProfileLauncher.swift" "${account_sources[@]}" -o "$app_dir/Contents/Resources/ProfileLauncher"

xcrun --sdk macosx swiftc "${swift_flags[@]}" \
    "$source_dir/ProfileApp.swift" "$source_dir/Widget.swift" "$source_dir/AccountSetup.swift" "$source_dir/AccountLogin.swift" \
    "${account_sources[@]}" "$source_dir/DuetCredit.swift" "$source_dir/QuotaNotifications.swift" "$source_dir/QuotaHistory.swift" \
    -o "$app_dir/Contents/MacOS/DesktopQuota"

plutil -lint "$app_dir/Contents/Info.plist"
codesign --force --sign - "$app_dir"
codesign --verify --strict "$app_dir"
printf 'Built %s\n' "$app_dir"

mkdir -p "$launcher_dir/Contents/MacOS"
cp "$source_dir/Claude3Info.plist" "$launcher_dir/Contents/Info.plist"
xcrun --sdk macosx swiftc "${swift_flags[@]}" \
    "$source_dir/Claude3Launcher.swift" "${account_sources[@]}" \
    -o "$launcher_dir/Contents/MacOS/Claude3Launcher"
plutil -lint "$launcher_dir/Contents/Info.plist"
codesign --force --sign - "$launcher_dir"
codesign --verify --strict "$launcher_dir"
printf 'Built %s\n' "$launcher_dir"

duet_executable="$output_dir/DuetLauncher"
xcrun --sdk macosx swiftc "${swift_flags[@]}" \
    "$source_dir/DuetLauncher.swift" "${account_sources[@]}" -o "$duet_executable"
for number in 1 2 3; do
    duet_name="Claude Duet $number"
    duet_dir="$output_dir/$duet_name.app"
    duet_plist="$duet_dir/Contents/Info.plist"
    mkdir -p "$duet_dir/Contents/MacOS"
    cp "$duet_executable" "$duet_dir/Contents/MacOS/DuetLauncher"
    cp "$source_dir/DuetLauncherInfo.plist" "$duet_plist"
    /usr/libexec/PlistBuddy -c "Set CFBundleIdentifier local.claude.duet.profile$number" \
        -c "Set CFBundleDisplayName $duet_name" -c "Set CFBundleName $duet_name" \
        -c "Set DuetProfileNumber $number" "$duet_plist"
    plutil -lint "$duet_plist"
    codesign --force --sign - "$duet_dir"
    codesign --verify --strict "$duet_dir"
    printf 'Built %s\n' "$duet_dir"
done
