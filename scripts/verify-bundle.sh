#!/bin/bash
# Verify the universal app itself; OSTT is installed separately by the user.
set -euo pipefail
app=${1:?usage: verify-bundle.sh <app>}
for obsolete in Helpers/ostt Helpers/ffmpeg Resources/ThirdParty/FFmpeg Resources/ThirdParty/OSTT; do
  [[ ! -e "$app/Contents/$obsolete" ]] || { echo "Unexpected bundled runtime: $obsolete" >&2; exit 1; }
done
adapter="$app/Contents/Frameworks/MediaRemoteAdapter.framework/MediaRemoteAdapter"
[[ -f "$adapter" && -f "$app/Contents/Resources/mediaremote-adapter.pl" ]] || { echo "Missing mediaremote-adapter" >&2; exit 1; }
xcrun lipo "$adapter" -verify_arch arm64 x86_64
binary="$app/Contents/MacOS/OSTTDictation"
[[ -x "$binary" ]] || { echo "Missing executable: $binary" >&2; exit 1; }
xcrun lipo "$binary" -verify_arch arm64 x86_64
otool -arch all -L "$binary" | awk '
  /^[[:space:]]/ && $1 !~ /^\/usr\/lib\// && $1 !~ /^\/System\/Library\// {
    print "Non-system dependency: " $1 > "/dev/stderr"; bad = 1
  }
  END { exit bad }
'
otool -arch all -l "$binary" | awk '
  $1 == "cmd" { legacy = ($2 == "LC_VERSION_MIN_MACOSX") }
  $1 == "minos" || (legacy && $1 == "version") {
    found++
    split($2, v, ".")
    if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) {
      print "Deployment target exceeds macOS 15.0: " $2 > "/dev/stderr"; bad = 1
    }
  }
  END { if (!found) { print "No deployment target found" > "/dev/stderr"; bad = 1 }; exit bad }
'
