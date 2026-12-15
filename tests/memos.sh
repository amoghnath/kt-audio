#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed 's/let home = fm.homeDirectoryForCurrentUser/let home = URL(fileURLWithPath:CommandLine.arguments[1])/' MemoSync.swift > "$work/check.swift"
swiftc -module-cache-path .build/SwiftCache "$work/check.swift" -o "$work/check"
src="$work/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings"
mkdir -p "$src"
cd "$src"
/usr/bin/sqlite3 CloudRecordings.db "create table ZCLOUDRECORDING (ZDATE real, ZDURATION real, ZPATH text, ZENCRYPTEDTITLE text, ZEVICTIONDATE real);
insert into ZCLOUDRECORDING values (701000000,8,'1.m4a','Intro KT',NULL),(801000000,8,'2.m4a','Other',NULL),(800000000,8,'3.m4a','Old KT',704000000);"
for i in 1 2 3; do echo "$i" > "$i.m4a"; touch -t 202401010101 "$i.m4a"; done
"$work/check" "$work" --test
"$work/check" "$work" --test
cmp 1.m4a "$work/Music/KT"/*/audio.m4a
"$work/check" "$work" --test --all
test "$(find "$work/Music/KT" -name audio.m4a | wc -l)" -eq 2
