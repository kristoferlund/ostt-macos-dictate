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

# mediaremote-adapter (BSD-3-Clause) pauses music and videos while recording:
# /usr/bin/perl loads its framework to reach MediaRemote, which only answers
# entitled processes since macOS 15.4. Built from a pinned, checksummed release.
# ADAPTER_PREBUILT names a folder with the framework, the script and LICENSE,
# for the packaging tests.
adapter_version=0.9.1
adapter_sha256=f8f5e10fe179740d33fe5f70742e8fd042a2879241877e750be6c74c13a0e385
if [[ ${ADAPTER_PREBUILT:-} ]]; then
  adapter_built="$ADAPTER_PREBUILT"
else
  adapter_src="$out/mediaremote-adapter"
  curl -fsSL -o "$out/mediaremote-adapter.tar.gz" \
    "https://github.com/ungive/mediaremote-adapter/archive/refs/tags/v$adapter_version.tar.gz"
  echo "$adapter_sha256  $out/mediaremote-adapter.tar.gz" | shasum -a 256 -c -
  mkdir -p "$adapter_src"
  tar -xzf "$out/mediaremote-adapter.tar.gz" -C "$adapter_src" --strip-components 1
  cmake -S "$adapter_src" -B "$adapter_src/build" -DCMAKE_BUILD_TYPE=Release >/dev/null
  cmake --build "$adapter_src/build" --target MediaRemoteAdapter >/dev/null
  adapter_built="$adapter_src/build"
  cp "$adapter_src/bin/mediaremote-adapter.pl" "$adapter_src/LICENSE" "$adapter_built/"
fi
mkdir -p "$app/Contents/Frameworks"
cp -R "$adapter_built/MediaRemoteAdapter.framework" "$app/Contents/Frameworks/"
cp "$adapter_built/mediaremote-adapter.pl" "$app/Contents/Resources/"
cp "$adapter_built/LICENSE" "$app/Contents/Resources/mediaremote-adapter-LICENSE.txt"
adapter_framework="$app/Contents/Frameworks/MediaRemoteAdapter.framework"

iconset="$out/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$root/Resources/AppIcon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

# The adapter framework is signed first, so the app's signature seals it.
if [[ ${DEVELOPER_ID_APPLICATION:-} ]]; then
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$adapter_framework"
else
  codesign --force --sign - "$adapter_framework"
fi
if [[ ${DEVELOPER_ID_APPLICATION:-} ]]; then
  codesign --force --options runtime --timestamp --entitlements "$root/Resources/OSTTDictation.entitlements" \
    --sign "$DEVELOPER_ID_APPLICATION" "$app"
elif [[ ${SIGNING_KEY:-} && ${SIGNING_CERT:-} ]]; then
  rcodesign sign --pem-file "$SIGNING_KEY" --pem-file "$SIGNING_CERT" --timestamp-url none "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
bash "$root/scripts/verify-bundle.sh" "$app"
# Media pausing depends on macOS letting perl reach MediaRemote. Report, but do
# not fail the build, if this macOS does not: dictation works without it.
if ! /usr/bin/perl "$app/Contents/Resources/mediaremote-adapter.pl" "$adapter_framework" get >/dev/null 2>&1; then
  echo "warning: mediaremote-adapter could not read now playing information on this Mac" >&2
fi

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
