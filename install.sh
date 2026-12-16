#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
for tool in python3 ffmpeg ffprobe ffplay cmake git; do
    command -v "$tool" >/dev/null || { echo "Missing $tool. See README.md." >&2; exit 1; }
done
prefix="$HOME/.local"
app="$prefix/share/kt"
link="$prefix/bin/kt"
if [[ -e "$app" && ! -f "$app/.kt-audio" ]]; then
    echo "Cannot install over an unrelated $app" >&2
    exit 1
fi
if [[ -e "$link" || -L "$link" ]] && [[ "$(readlink "$link" || true)" != "$app/kt" ]]; then
    echo "Cannot replace an existing $link" >&2
    exit 1
fi

mkdir -p .build models
if [[ ! -d .build/whisper.cpp ]]; then
    git clone --depth 1 --branch v1.9.6 https://github.com/ggml-org/whisper.cpp.git .build/whisper.cpp
fi
[[ "$(git -C .build/whisper.cpp rev-parse HEAD)" == 96ec4d9823e9d0211944172da35f9f29134af990 ]] ||
    { echo "Unexpected whisper.cpp revision" >&2; exit 1; }

model() {
    local file="models/$1" url="$2" hash="$3"
    if [[ ! -f "$file" ]]; then
        curl -fL --retry 3 --proto '=https' --proto-redir '=https' -o "$file.part" "$url"
        echo "$hash  $file.part" | shasum -a 256 -c -
        mv "$file.part" "$file"
    fi
    echo "$hash  $file" | shasum -a 256 -c -
}
model ggml-dragonfly-q5_0.bin \
    https://huggingface.co/balasriharsha/dragonfly/resolve/d84fdaeaf6d2c63e57f87f57f9de7c2648938ce6/ggml-dragonfly-q5_0.bin \
    ba7867ccc4a8aede6b46f7278314d0c1ee776b96b5209290686bbb812bf7884f
model ggml-silero-v6.2.0.bin \
    https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin \
    2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987

cmake -S . -B .build/out -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.4
cmake --build .build/out --target kt-capture kt-asr -j 6
codesign --verify bin/kt-capture
mkdir -p "$prefix/bin" "$app/bin" "$app/models"
touch "$app/.kt-audio"
install -C -m 700 kt "$app/kt"
install -C -m 700 bin/kt-asr bin/kt-capture "$app/bin"
for filename in ggml-dragonfly-q5_0.bin ggml-silero-v6.2.0.bin; do
    if ! cmp -s "models/$filename" "$app/models/$filename"; then
        cp -c "models/$filename" "$app/models/$filename.new" || cp "models/$filename" "$app/models/$filename.new"
        mv "$app/models/$filename.new" "$app/models/$filename"
    fi
done
if [[ ! -L "$link" ]]; then ln -s "$app/kt" "$link"; fi

memo_sync_app="$HOME/Applications/KT Memo Sync.app"
# Rebuilding changes the signature, so macOS may ask for folder access again.
if [[ MemoSync.swift -nt "$memo_sync_app/Contents/MacOS/KT-Memo-Sync" ]]; then
    ./build-memos.sh
    mkdir -p "$HOME/Applications"
    ditto ".build/KT Memo Sync.app" "$memo_sync_app"
fi

echo "Installed $link"
if [[ ":$PATH:" != *":$prefix/bin:"* ]]; then
    echo "To use kt, run this once and open a new terminal:"
    echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc"
fi
