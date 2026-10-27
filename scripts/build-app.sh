#!/bin/bash
# Builds "OSTT Dictation.app" and a DMG to drag it from into Applications.
# Runs on macOS with the Xcode command line tools.
#
#   scripts/build-app.sh <version>
#
# With SIGNING_KEY and SIGNING_CERT naming PEM files, the app is signed with
# that certificate by rcodesign, which must be on PATH. Signed with the same
# certificate, a new build keeps the permissions macOS granted the last one.
# Without them it is signed ad hoc, and macOS asks for them again.

set -euo pipefail

version=${1:?usage: build-app.sh <version>}
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build"
app="$out/OSTT Dictation.app"

rm -rf "$out"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# Multiple --arch flags select Xcode's build system, unavailable with the
# command line tools alone, so each architecture is built on its own.
binaries=()
for arch in arm64 x86_64; do
  swift build --package-path "$root" -c release --arch "$arch"
  binaries+=("$(swift build --package-path "$root" -c release --arch "$arch" --show-bin-path)/OSTTDictation")
done
xcrun lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/OSTTDictation"
sed -e "s/@VERSION@/$version/" -e "s/@BUILD@/${GITHUB_RUN_NUMBER:-1}/" \
  "$root/Resources/Info.plist" >"$app/Contents/Info.plist"

iconset="$out/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

if [[ ${SIGNING_KEY:-} && ${SIGNING_CERT:-} ]]; then
  rcodesign sign --pem-file "$SIGNING_KEY" --pem-file "$SIGNING_CERT" --timestamp-url none "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

stage="$out/dmg"
mkdir -p "$stage"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "OSTT Dictation" -srcfolder "$stage" -format UDZO -ov "$out/OSTT-Dictation-$version.dmg" >/dev/null
echo "$out/OSTT-Dictation-$version.dmg"
