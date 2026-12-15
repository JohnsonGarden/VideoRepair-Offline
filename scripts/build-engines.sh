#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]]
ROOT="$PWD"
FF=f46e514491172d15bd74b4abb1814cd2f05a763e
UT=80844ce6412488331c51c1a831cb6ca0ee073dde
mkdir -p .build/upstream Engines
check() {
    [[ "$(git -C "$1" rev-parse HEAD)" == "$2" ]]
    [[ -z "$(git -C "$1" status --porcelain --untracked-files=no)" ]]
}
fetch() {
    local url="$1" rev="$2" target="$3"
    if [[ ! -d "$target/.git" ]]; then
        git init -q "$target"
        git -C "$target" fetch --depth 1 "$url" "$rev"
        git -C "$target" checkout --detach FETCH_HEAD
    fi
    check "$target" "$rev"
}
case "$1" in
fetch)
    fetch https://github.com/FFmpeg/FFmpeg.git "$FF" .build/upstream/ffmpeg
    fetch https://github.com/anthwlock/untrunc.git "$UT" .build/upstream/untrunc
    exit 0 ;;
build) ;;
*) echo "Usage: $0 fetch|build"; exit 2 ;;
esac
check .build/upstream/ffmpeg "$FF"
check .build/upstream/untrunc "$UT"
mkdir -p .build/ffmpeg-build .build/prefix
prefix="$ROOT/.build/prefix"
export MACOSX_DEPLOYMENT_TARGET=13.0
jobs=$(sysctl -n hw.logicalcpu)
cd .build/ffmpeg-build
../upstream/ffmpeg/configure --prefix="$prefix" \
    --disable-everything --disable-network --disable-protocols --enable-protocol=file,pipe \
    --disable-autodetect --disable-shared --enable-static --disable-doc --disable-debug \
    --enable-gpl --disable-videotoolbox --disable-audiotoolbox \
    --enable-demuxer=mov,h264 --enable-muxer=mp4,null,h264 \
    --enable-decoder=h264,hevc,mpeg4,aac,ac3,eac3,alac,mp3,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,prores,mjpeg,opus,vp9,av1,wrapped_avframe \
    --enable-encoder=mpeg4,aac,wrapped_avframe,pcm_s16le \
    --enable-parser=h264,hevc,mpeg4video,aac,ac3,mpegaudio,opus,vp9,av1 \
    --enable-bsfs --enable-filters --enable-indev=lavfi
make -j"$jobs"
make install
cd "$ROOT"
cp "$prefix/bin/ffmpeg" "$prefix/bin/ffprobe" Engines/
# Keep pinned upstream checkout pristine; patch a separate build copy.
[[ ! -e .build/untrunc-build ]]
mkdir -p .build/untrunc-build
cp -R .build/upstream/untrunc/src .build/untrunc-build/
python3 scripts/harden-untrunc.py .build/untrunc-build/src/common.cpp
cd .build/untrunc-build
# Compile the CLI directly; do not invoke the upstream auto-download Makefile.
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
read -r -a libs <<< "$(pkg-config --static --libs libavformat libavcodec libavutil)"
clang++ -O2 -std=c++17 -D_FILE_OFFSET_BITS=64 "-DUNTR_VERSION=\"$UT\"" \
    -I"$prefix/include" src/*.cpp src/avc1/*.cpp src/hvc1/*.cpp \
    "${libs[@]}" -o "$ROOT/Engines/untrunc"
cd "$ROOT"
(cd Engines; shasum -a 256 ffmpeg ffprobe untrunc > SHA256SUMS)
mkdir -p .build/notices
cp .build/upstream/untrunc/COPYING .build/notices/Untrunc-COPYING.txt
cp .build/upstream/ffmpeg/COPYING.GPLv2 .build/notices/FFmpeg-COPYING.GPLv2.txt
cp .build/upstream/ffmpeg/LICENSE.md .build/notices/FFmpeg-LICENSE.md
printf 'FFmpeg %s\nUntrunc %s\n' "$FF" "$UT" > .build/notices/ENGINE-REVISIONS.txt
cp .build/ffmpeg-build/ffbuild/config.log .build/notices/FFmpeg-config.log
