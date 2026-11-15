#!/bin/bash
# Build only the audio converter dictation needs, with no external libraries.
# This script is also shipped alongside FFmpeg's complete, unmodified source.
set -euo pipefail

source_dir=${1:?usage: build-ffmpeg.sh <source-directory> <build-directory> <arm64|x86_64>}
build_dir=${2:?missing build directory}
arch=${3:?missing architecture}
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; esac
mkdir -p "$build_dir"
source_dir=$(cd "$source_dir" && pwd)
cd "$build_dir"
if ! "$source_dir/configure" \
  --cc="$(xcrun --find clang)" --arch="$arch" --target-os=darwin --enable-cross-compile \
  --sysroot="$(xcrun --sdk macosx --show-sdk-path)" \
  --extra-cflags="-arch $arch -mmacosx-version-min=15.0" \
  --extra-ldflags="-arch $arch -mmacosx-version-min=15.0" \
  --disable-autodetect --disable-network --disable-shared --enable-static \
  --disable-gpl --disable-nonfree --disable-version3 --disable-doc --disable-debug \
  --disable-x86asm --disable-everything --disable-programs --enable-ffmpeg \
  --enable-protocol=file,pipe --enable-demuxer=wav \
  --enable-decoder=pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_f64le \
  --enable-encoder=pcm_s16le --enable-muxer=pcm_s16le,wav \
  --enable-filter=aresample,aformat,anull; then
  cat ffbuild/config.log >&2
  exit 1
fi
make -j "$(sysctl -n hw.ncpu)"
