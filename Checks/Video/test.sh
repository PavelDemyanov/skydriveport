#!/bin/bash
# Real VideoToolbox encode/decode, synthetic desktop and deterministic link.
# Run swift build -c release first. Allow comparing an older source tree
# with the same drawing, bandwidth, viewport and text metric.
set -euo pipefail
umask 077
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$1"
sourceRoot="${2:-$root}"
objects="${3:-$sourceRoot/.build/release}"
mkdir -p "$out"
args=(-O)
if grep -q 'PreparedFocus' "$sourceRoot/Sources/MacHost/VideoEncoder.swift"; then args+=(-DFOCUS)
elif ! grep -q 'PreparedDetail' "$sourceRoot/Sources/MacHost/VideoEncoder.swift"; then args+=(-DLEGACY); fi
if ! grep -q 'setMeteredPreview' "$sourceRoot/Sources/HostPolicy/RemoteVideo.swift"; then args+=(-DPRIOR_PREVIEW); fi
{
  printf 'import AVFoundation\nimport CallCore\nimport VideoToolbox\n'
  sed -n '/^final class VideoDecoder:/,/^}/p' "$sourceRoot/iOS/PhoneCall/VideoDisplay.swift"
} > "$out/VideoDecoder.swift"
cat >> "$out/VideoDecoder.swift" <<'SWIFT'

extension VideoDecoder {
    func loseReferenceInFixture() {
        queue.sync { needsKey = true }
    }
}
SWIFT
cp "$sourceRoot/Sources/MacHost/VideoEncoder.swift" "$out/Encoder.swift"
cat >> "$out/Encoder.swift" <<'SWIFT'

extension VideoEncoder {
    func drainInFixture() {
        if let session { VTCompressionSessionCompleteFrames(session,untilPresentationTimeStamp:.invalid) }
    }
}
SWIFT
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx26.0 -I "$objects" "${args[@]}" \
    "$out/Encoder.swift" "$out/VideoDecoder.swift" "$here/Sample.swift" "$here/Compare.swift" \
    "$objects/CallCore.o" "$objects/HostPolicy.o" -o "$out/Compare"
