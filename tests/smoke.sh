#!/bin/bash
# Test recording, decoding, timestamps and playback without listening or making sound.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export KT_DIR="$tmp/library" SDL_AUDIODRIVER=dummy
mkdir "$tmp/bin"
cp kt "$tmp/kt"
ln -s "$base/bin/kt-asr" "$tmp/bin/kt-asr"
ln -s "$base/models" "$tmp/models"
clang++ -std=c++17 -O2 -fobjc-arc -framework Foundation -framework AVFoundation \
    -framework AudioToolbox -framework CoreAudio tests/input.mm -o "$tmp/bin/kt-capture"
cd "$tmp"
clip="$base/.build/whisper.cpp/samples/jfk.wav"
ffmpeg -v error -i "$clip" -ar 16000 -ac 1 -f f32le input.pcm
for mode in mic system both; do
    ./kt record "$mode" "--$mode" --no-transcribe < input.pcm
    test "$(ffprobe -v error -show_entries stream=channels -of csv=p=0 library/*_"$mode"/audio.m4a)" = 1
    test ! -e library/*_"$mode"/capture.caf
done
./kt transcribe both --lang en
./kt read both | grep -i country
grep -F -- '-->' library/*_both/transcript.en.srt
./kt list
./kt play both --from 00:10 --speed 1.5
! ./kt play mic --from 10:60
! ./kt play both --from 60:00
! ./kt play mic --speed 0
