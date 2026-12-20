#!/bin/bash
# Build on Apple silicon before flutter build macos. Requires Xcode and CMake.
# Only SDK libraries may remain dynamically linked. No Homebrew install is
# needed by readers. Packaging must sign the helper before signing the app.
set -euo pipefail

[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
  echo "Build the macOS tablet encoder on an Apple silicon Mac." >&2
  exit 1
}
root="$(cd "$(dirname "$0")/.." && pwd)"
output="$root/build/macos-webp"
work="$(mktemp -d "${TMPDIR:-/tmp}/mana-webp.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
cd "$work"

fetch() {
  local src="$1" url="$2" bits="$3" hash="$4"
  curl --proto '=https' --proto-redir '=https' --fail --silent --show-error \
    --location --retry 3 "$url" --output "$src.tar.gz"
  echo "$hash  $src.tar.gz" | shasum -a "$bits" --check
  mkdir "$src"
  tar -xzf "$src.tar.gz" --strip-components 1 -C "$src"
}

# Release digests from Homebrew (webp), vcpkg (libpng) and libjpeg-turbo.
fetch webp https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz \
  256 e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564
fetch png https://github.com/pnggroup/libpng/archive/v1.6.59.tar.gz \
  512 2d753e764846a0a75a10f2a00c6f4ae23d2ae37237c69d59d5e619da3f143d59f4ea9ce29c1fb39435df1cef77877c83b042a2275934c353a6603061da2d2dd9
fetch jpeg https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.2/libjpeg-turbo-3.2.2.tar.gz \
  256 6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a

sdk="$(xcrun --sdk macosx --show-sdk-path)"
prefix="$work/deps"
configure() {
  local src="$1"
  shift
  cmake -S "$src" -B "$src-build" -G 'Unix Makefiles' \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_SYSROOT="$sdk" \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib "$@"
}
zlib=(-DZLIB_LIBRARY="$sdk/usr/lib/libz.tbd" -DZLIB_INCLUDE_DIR="$sdk/usr/include")
configure png "${zlib[@]}" -DPNG_FRAMEWORK=OFF -DPNG_SHARED=OFF \
  -DPNG_STATIC=ON -DPNG_TOOLS=OFF -DPNG_TESTS=OFF
configure jpeg -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_TURBOJPEG=OFF \
  -DWITH_TOOLS=OFF -DWITH_TESTS=OFF
for codec in png jpeg; do
  cmake --build "$codec-build" --parallel 4 --target install
done
configure webp "${zlib[@]}" -DWEBP_LINK_STATIC=ON -DBUILD_SHARED_LIBS=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_GIF=ON -DWEBP_BUILD_CWEBP=ON \
  -DPNG_PNG_INCLUDE_DIR="$prefix/include" -DPNG_LIBRARY="$prefix/lib/libpng16.a" \
  -DJPEG_INCLUDE_DIR="$prefix/include" -DJPEG_LIBRARY="$prefix/lib/libjpeg.a"
cmake --build webp-build --parallel 4 --target cwebp
encoder=webp-build/cwebp
otool -L "$encoder" | awk 'NR>1 && $1 !~ "^(/usr/lib/|/System/Library/)" {print "Unbundled library: " $1; exit 1}'
codesign --force --sign - "$encoder"
"$encoder" -version
"$encoder" -quiet -lossless -exact -o "$work/check.webp" -- - < "$root/assets/manareader.png"
test -s "$work/check.webp"
sips -s format jpeg "$root/assets/manareader.png" --out "$work/check.jpg" >/dev/null
"$encoder" -quiet -q 90 -sharp_yuv -resize 256 0 -o - -- - < "$work/check.jpg" > "$work/small.webp"
test -s "$work/small.webp"

mkdir -p "$output"
# The non-sandboxed Flutter test harness needs its own ad-hoc signed copy.
install -m 755 "$encoder" "$output/cwebp-test"
cat > inherit.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.inherit</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign "${MANA_MAC_SIGN_IDENTITY:--}" --options runtime \
  --identifier com.infernalinsights.manareader.cwebp --entitlements inherit.plist "$encoder"
codesign --verify --strict "$encoder"
{
  echo 'The Mana Reader tablet encoder includes libwebp 1.6.0, libpng 1.6.59 and libjpeg-turbo 3.2.2.'
  echo 'This software is based in part on the work of the Independent JPEG Group.'
  cat webp/COPYING webp/PATENTS png/LICENSE jpeg/LICENSE.md jpeg/README.ijg
} > "$output/LICENSE.txt"
install -m 755 "$encoder" "$output/cwebp"
