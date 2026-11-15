#!/bin/bash
# Fail packaging if either architecture needs a newer OS or a developer's libs.
set -euo pipefail
app=${1:?usage: verify-bundle.sh <app>}
for relative in MacOS/OSTTDictation Helpers/ostt Helpers/ffmpeg; do
  binary="$app/Contents/$relative"
  [[ -x "$binary" ]] || { echo "Missing executable: $binary" >&2; exit 1; }
  xcrun lipo -verify_arch arm64 x86_64 "$binary"
  otool -L "$binary" | awk '
    /^[[:space:]]/ && $1 !~ /^\/usr\/lib\// && $1 !~ /^\/System\/Library\// {
      print "Non-system dependency: " $1 > "/dev/stderr"; bad = 1
    }
    END { exit bad }
  '
  otool -l "$binary" | awk '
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
done

# Restricted PATH simulates a Finder launch without Homebrew. Run each native
# architecture in CI, plus a real conversion matching Berget's realtime path.
helpers="$app/Contents/Helpers"
PATH=/usr/bin:/bin "$helpers/ostt" --version
PATH=/usr/bin:/bin "$helpers/ffmpeg" -version
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
# A 16 kHz, mono, signed-16 WAV containing 100 ms of silence.
printf 'RIFF\244\014\000\000WAVEfmt \020\000\000\000\001\000\001\000\200\076\000\000\000\175\000\000\002\000\020\000data\200\014\000\000' > "$temporary/input.wav"
dd if=/dev/zero bs=3200 count=1 >> "$temporary/input.wav" 2>/dev/null
PATH=/usr/bin:/bin "$helpers/ffmpeg" -nostdin -v error -i "$temporary/input.wav" \
  -vn -f s16le -ac 1 -ar 24000 "$temporary/output.pcm"
[[ $(wc -c < "$temporary/output.pcm" | tr -d ' ') == 4800 ]] || {
  echo "Bundled FFmpeg did not produce the expected 24 kHz PCM audio" >&2; exit 1;
}
