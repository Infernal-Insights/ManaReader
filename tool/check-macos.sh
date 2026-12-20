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
# The ad-hoc app and its embedded frameworks have no shared Team ID.
# Keep this exception out of the Developer ID release entitlements.
codesign -d --verbose=4 "$app" 2>build/macos/signature.txt
if grep -q '^Signature=adhoc' build/macos/signature.txt; then
  preview=build/macos/Preview.entitlements
  cp macos/Runner/Release.entitlements "$preview"
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$preview"
  codesign --force --sign - --options runtime --entitlements "$preview" "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"
# A valid signature alone does not exercise dyld or the Flutter engine.
# Launch only on the disposable runner so local libraries stay untouched.
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  log=build/macos/launch.log
  "$app/Contents/MacOS/Mana Reader" >"$log" 2>&1 &
  pid=$!
  sleep 10
  if ! kill -0 "$pid" 2>/dev/null; then
    cat "$log"
    echo 'The release app exited during startup.' >&2
    exit 1
  fi
  kill "$pid"
  wait "$pid" || true
  echo 'The macOS release app stayed running through startup.'
fi
# Use the PDF engine from the assembled product in the test harness.
flutter test --no-pub --dart-define=MANA_TEST_CWEBP="$PWD/build/macos-webp/cwebp-test"
# Run native bookmark tests in the actual app sandbox.
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/build/macos" \
  CODE_SIGN_IDENTITY=- -quiet test
