#!/usr/bin/env bash
# Package a validated release, or an explicitly requested CI test disk image.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${MANA_MAC_APP:-build/macos/Build/Products/Release/Mana Reader.app}"
test -x "$app/Contents/Helpers/cwebp"
codesign --verify --strict --deep "$app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
case "${1:-}" in
  --test) name="Mana-Reader-$version-macOS-arm64-test-only" ;;
  --release)
    : "${MANA_MAC_SIGN_IDENTITY:?Set Developer ID Application identity}"
    : "${MANA_NOTARY_PROFILE:?Set a notarytool Keychain profile}"
    name="Mana-Reader-$version-macOS-arm64"
    # Expect a signed, hardened and notarized app exported from Xcode.
    mkdir -p build
    codesign -d --entitlements - "$app" > build/macos-release-entitlements.plist
    plutil -lint build/macos-release-entitlements.plist
    if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.cs.disable-library-validation' \
        build/macos-release-entitlements.plist >/dev/null 2>&1; then
      echo 'Build a Developer ID archive with library validation enabled.' >&2
      exit 1
    fi
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
    ;;
  *) echo "Use --test or --release" >&2; exit 2 ;;
esac
mkdir -p build/dmg
dmg="build/dmg/$name.dmg"
stage="$(mktemp -d "${TMPDIR:-/tmp}/mana-package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Mana Reader.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -format UDZO -volname "Mana Reader" -srcfolder "$stage" "$dmg"
hdiutil verify "$dmg"
if [[ "$1" == --release ]]; then
  codesign --timestamp --sign "$MANA_MAC_SIGN_IDENTITY" "$dmg"
  xcrun notarytool submit "$dmg" --keychain-profile "$MANA_NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose "$dmg"
fi
(cd build/dmg && shasum -a 256 "$name.dmg" | tee "$name.dmg.sha256")
