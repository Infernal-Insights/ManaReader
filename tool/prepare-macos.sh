#!/usr/bin/env bash
# Populate only the Mac asset catalog using the existing reader artwork.
set -euo pipefail
cd "$(dirname "$0")/.."
icons=macos/Runner/Assets.xcassets/AppIcon.appiconset
for size in 16 32 64 128 256 512 1024; do
  sips -z "$size" "$size" assets/manareader.png \
    --out "$icons/app_icon_$size.png" >/dev/null
done
plutil -lint macos/Runner/{Info.plist,DebugProfile.entitlements,Release.entitlements}
