#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=".build/KT Memo Sync.app"
mkdir -p "$app/Contents/MacOS"
cp MemoInfo.plist "$app/Contents/Info.plist"
swiftc -O -module-cache-path .build/SwiftCache MemoSync.swift -o "$app/Contents/MacOS/KT-Memo-Sync"
codesign --force --sign - "$app"
