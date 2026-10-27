#!/bin/bash
# Builds "OSTT Dictation.app" and a DMG to drag it from into Applications.
# Runs on macOS with the Xcode command line tools.
#
#   scripts/build-app.sh <version> [<signing identity>]
#
# Without an identity the app is signed ad hoc, and macOS asks for its
# permissions again after every build.

set -euo pipefail

version=${1:?usage: build-app.sh <version> [<signing identity>]}
identity=${2:--}
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build"
app="$out/OSTT Dictation.app"

rm -rf "$out"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swift build --package-path "$root" -c release --arch arm64 --arch x86_64
cp "$(swift build --package-path "$root" -c release --arch arm64 --arch x86_64 --show-bin-path)/OSTTDictation" \
  "$app/Contents/MacOS/"
sed -e "s/@VERSION@/$version/" -e "s/@BUILD@/${GITHUB_RUN_NUMBER:-1}/" \
  "$root/Resources/Info.plist" >"$app/Contents/Info.plist"

iconset="$out/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

codesign --force --sign "$identity" --identifier io.github.kristoferlund.ostt-dictate "$app"
codesign --verify --strict "$app"

stage="$out/dmg"
mkdir -p "$stage"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "OSTT Dictation" -srcfolder "$stage" -format UDZO -ov "$out/OSTT-Dictation-$version.dmg" >/dev/null
echo "$out/OSTT-Dictation-$version.dmg"
