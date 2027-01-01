#!/bin/bash
# Arguments: v20 Release modules + objects directory, v21 equivalent, private scratch.
set -euo pipefail
umask 077
here="$(cd "$(dirname "$0")" && pwd)"
out="$3"
mkdir -p "$out"
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx26.0 -DLEGACY -I "$1" \
  "$here/Compatibility.swift" "$1/CallCore.o" -o "$out/old"
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx26.0 -I "$2" \
  "$here/Compatibility.swift" "$2/CallCore.o" -o "$out/new"
for pair in "old new" "new old"; do
  read -r host phone <<< "$pair"
  "$out/$host" write "$out"
  "$out/$phone" read "$out"
  "$out/$host" ack "$out"
  printf 'PASS %s Mac, %s phone, feature negotiation and legacy frame+ACK\n' "$host" "$phone"
done
