#!/bin/bash
# Simulator-only XCUITest against the production recognizers and Metal view.
# Requires xcodegen and a disposable simulator ID.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/../.." && pwd)"
sid="$1"
[[ "$sid" =~ ^[0-9A-Fa-f-]{36}$ ]]
lab="$(mktemp -d "${TMPDIR:-/private/tmp}/SkyPortGestures.XXXXXXXX")"
echo "$lab"
cd "$lab"
cp -R "$root/Checks/Trackpad/"{App,Tests,project.yml} .
ln -s "$root" SkyPort
cp SkyPort/iOS/PhoneCall/{TrackpadInput,KeyboardShelf,NativeKeys,PairCodeView,DisplayLayout}.swift App/
{
  printf 'import SwiftUI\nimport LocalAuthentication\n'
  sed -n '/^enum Paint {/,/^}/p; /^struct CircleIcon: View {/,/^}/p; /^struct BrightButton: ButtonStyle {/,/^}/p' SkyPort/iOS/PhoneCall/CallView.swift
  sed -n '/^enum PhoneBiometry {/,/^}/p' SkyPort/iOS/PhoneCall/Access.swift
} > App/Style.swift
cat SkyPort/iOS/PhoneCall/VideoDisplay.swift SkyPort/Checks/Trackpad/Fixture.inc > App/VideoDisplay.swift
if [[ "${2:-}" == "--menus" || "${2:-}" == "--drag-ui" ]]; then
  # The integration runner has already started a local, synthetic video feed.
  printf '\n' >> Tests/KeyboardTests.swift
  cat SkyPort/Checks/Trackpad/SessionMenus.inc >> Tests/KeyboardTests.swift
  method=testMenusThroughSession
  if [[ "${2:-}" == "--drag-ui" ]]; then method=testDragThroughSession; fi
  set -- "$sid" "-only-testing:TouchTests/KeyboardTests/$method"
fi
xcodegen generate
xcodebuild test -project TouchLab.xcodeproj -scheme TouchLab \
  -destination "platform=iOS Simulator,id=$sid" -destination-timeout 60 \
  -derivedDataPath "$lab/Derived" -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 120 -jobs 3 "${@:2}"
