#!/bin/bash
# Downloads pinned OSTT releases and builds FFmpeg on the developer/CI Mac,
# never on the end user's computer. Xcode command line tools are sufficient.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
runtime="$root/.runtime"
source "$root/scripts/runtime-versions.env"
mkdir -p "$runtime/downloads" "$runtime/bin" "$runtime/ThirdParty/FFmpeg" "$runtime/ThirdParty/OSTT"

download() {
  local url=$1 destination=$2 checksum=$3
  if [[ ! -f "$destination" ]]; then
    curl --fail --location --retry 3 --output "$destination.download" "$url"
    mv "$destination.download" "$destination"
  fi
  printf '%s  %s\n' "$checksum" "$destination" | shasum -a 256 -c -
}

for arch in aarch64 x86_64; do
  archive="ostt-$arch-apple-darwin.tar.gz"
  checksum=$OSTT_ARM64_SHA256
  [[ $arch != x86_64 ]] || checksum=$OSTT_X86_64_SHA256
  download "https://github.com/kristoferlund/ostt/releases/download/v$OSTT_VERSION/$archive" \
    "$runtime/downloads/$archive" "$checksum"
  tar -xzf "$runtime/downloads/$archive" -C "$runtime"
done
xcrun lipo -create "$runtime/ostt-aarch64-apple-darwin/ostt" "$runtime/ostt-x86_64-apple-darwin/ostt" \
  -output "$runtime/bin/ostt"
cp "$runtime/ostt-aarch64-apple-darwin/LICENSE" "$runtime/ThirdParty/OSTT/LICENSE"
printf 'OSTT %s\nhttps://github.com/kristoferlund/ostt/tree/v%s\n' "$OSTT_VERSION" "$OSTT_VERSION" \
  > "$runtime/ThirdParty/OSTT/NOTICE.txt"

archive="ffmpeg-$FFMPEG_VERSION.tar.xz"
download "https://ffmpeg.org/releases/$archive" "$runtime/downloads/$archive" "$FFMPEG_SHA256"
tar -xJf "$runtime/downloads/$archive" -C "$runtime"
for arch in arm64 x86_64; do
  bash "$root/scripts/build-ffmpeg.sh" "$runtime/ffmpeg-$FFMPEG_VERSION" "$runtime/ffmpeg-build-$arch" "$arch"
done
xcrun lipo -create "$runtime/ffmpeg-build-arm64/ffmpeg" "$runtime/ffmpeg-build-x86_64/ffmpeg" \
  -output "$runtime/bin/ffmpeg"

# Ship corresponding source and the exact build recipe, not just a source offer.
cp "$runtime/downloads/$archive" "$runtime/ThirdParty/FFmpeg/"
cp "$root/scripts/build-ffmpeg.sh" "$runtime/ThirdParty/FFmpeg/"
cp "$runtime/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" "$runtime/ThirdParty/FFmpeg/"
cp "$runtime/ffmpeg-$FFMPEG_VERSION/LICENSE.md" "$runtime/ThirdParty/FFmpeg/"
for arch in arm64 x86_64; do
  cp "$runtime/ffmpeg-build-$arch/config.h" "$runtime/ThirdParty/FFmpeg/config-$arch.h"
done
cat > "$runtime/ThirdParty/FFmpeg/NOTICE.txt" <<EOF
FFmpeg $FFMPEG_VERSION — https://ffmpeg.org/
Copyright the FFmpeg developers. Licensed under LGPL 2.1 or later.
This is a separate executable, not linked into OSTT Dictation.
Complete unmodified source and the build script are included here.
Source SHA-256: $FFMPEG_SHA256
To rebuild on macOS with Xcode command line tools:
  tar -xf $archive
  bash build-ffmpeg.sh ffmpeg-$FFMPEG_VERSION build-arm64 arm64
  bash build-ffmpeg.sh ffmpeg-$FFMPEG_VERSION build-x86_64 x86_64
  xcrun lipo -create build-arm64/ffmpeg build-x86_64/ffmpeg -output ffmpeg
This audio-only build converts dictation WAV to PCM; it is not a general-purpose
FFmpeg installation. No GPL, nonfree, or third-party codec libraries are enabled.
EOF
