#!/usr/bin/env bash
# Run on an Apple silicon Mac from the project checkout. No Apple credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
  echo 'Use an Apple silicon Mac for the macOS preview.' >&2
  exit 1
}
bash tool/prepare-macos.sh
flutter pub get
bash tool/bundle-macos-webp.sh
flutter build macos --release --no-pub
app="build/macos/Build/Products/Release/Mana Reader.app"
test -x "$app/Contents/Helpers/cwebp"
test -s "$app/Contents/Resources/WebP-LICENSE.txt"
lipo "$app/Contents/MacOS/Mana Reader" -verify_arch arm64
codesign --verify --deep --strict --verbose=2 "$app"
# Use the PDF engine from the assembled product in the test harness.
flutter test --no-pub --dart-define=MANA_TEST_CWEBP="$PWD/build/macos-webp/cwebp-test"
# Run native bookmark tests in the actual app sandbox.
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/build/macos" \
  CODE_SIGN_IDENTITY=- -quiet test
