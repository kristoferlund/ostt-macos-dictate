#!/bin/bash
# Builds "OSTT Dictation.app" and a DMG to drag it from into Applications.
# Runs on macOS with the Xcode command line tools.
#
#   scripts/build-app.sh <version>
#
# Developer ID signing + NOTARIZE=1 enables Apple notarization when available.
# The existing self-signed PEM certificate remains usable for development.

set -euo pipefail

version=${1:?usage: build-app.sh <version>}
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/build"
app="$out/OSTT Dictation.app"
export MACOSX_DEPLOYMENT_TARGET=15.0

if [[ ${NOTARIZE:-0} == 1 ]]; then
  : "${DEVELOPER_ID_APPLICATION:?Notarization requires a Developer ID Application identity}"
  : "${NOTARY_KEYCHAIN_PROFILE:?Notarization requires a notarytool keychain profile}"
fi

bash "$root/scripts/prepare-runtime.sh"

rm -rf "$out"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$root/.runtime/bin/ostt" "$root/.runtime/bin/ffmpeg" "$app/Contents/Helpers/"
cp -R "$root/.runtime/ThirdParty" "$app/Contents/Resources/"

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

if [[ ${DEVELOPER_ID_APPLICATION:-} ]]; then
  # Sign nested code first; --deep is not a substitute for signing each helper.
  for binary in "$app/Contents/Helpers/ostt" "$app/Contents/Helpers/ffmpeg"; do
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$binary"
  done
  codesign --force --options runtime --timestamp --entitlements "$root/Resources/OSTTDictation.entitlements" \
    --sign "$DEVELOPER_ID_APPLICATION" "$app"
elif [[ ${SIGNING_KEY:-} && ${SIGNING_CERT:-} ]]; then
  rcodesign sign --pem-file "$SIGNING_KEY" --pem-file "$SIGNING_CERT" --timestamp-url none "$app"
else
  codesign --force --sign - "$app/Contents/Helpers/ostt"
  codesign --force --sign - "$app/Contents/Helpers/ffmpeg"
  codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
bash "$root/scripts/verify-bundle.sh" "$app"

if [[ ${NOTARIZE:-0} == 1 ]]; then
  ditto -c -k --keepParent "$app" "$out/notarization.zip"
  bash "$root/scripts/notarize.sh" "$out/notarization.zip"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
fi

stage="$out/dmg"
mkdir -p "$stage"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
dmg="$out/OSTT-Dictation-$version.dmg"
hdiutil create -volname "OSTT Dictation" -srcfolder "$stage" -format UDZO -ov "$dmg" >/dev/null
if [[ ${DEVELOPER_ID_APPLICATION:-} ]]; then
  codesign --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$dmg"
fi
if [[ ${NOTARIZE:-0} == 1 ]]; then
  bash "$root/scripts/notarize.sh" "$dmg"
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
echo "$dmg"
