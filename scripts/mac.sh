#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${MAC_IDENTITY:?Set MAC_IDENTITY to your Developer ID Application certificate name or hash}"
if [[ "$identity" == "-" ]]; then
    echo "A Developer ID Application identity is required." >&2
    exit 2
fi
sh Driver/PhoneMic/build.sh test
swift build -c release
bin="$(swift build -c release --show-bin-path | tail -1)"
if [ ! -x "$bin/SkyPort" ]; then bin=".build/out/Products/Release"; fi
stage="$(mktemp -d "${TMPDIR:-/private/tmp}/SkyPortBuild.XXXXXXXX")"
app="$stage/SkyPort.app"
mkdir -p "$app/Contents"/{MacOS,Helpers,Resources,PlugIns}
cp "$bin/SkyPort" "$app/Contents/MacOS/"
cp "$bin/SkyPortKeeper" "$app/Contents/Helpers/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/SkyPort.icns LICENSE "$app/Contents/Resources"
cp iOS/PhoneCall/ThirdPartyNotices.txt Vendor/swift-crypto/Sources/CCryptoBoringSSL/PrivacyInfo.xcprivacy "$app/Contents/Resources/"
ditto --noextattr --norsrc ".build/driver/PhoneMic.driver" "$app/Contents/PlugIns/SkyPortMic.driver"
# Derive the installer requirement from the actual signed driver. Keep the
# team local to the signed application, never in the tracked template.
driver="$app/Contents/PlugIns/SkyPortMic.driver"
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/Helpers/SkyPortKeeper"
codesign --force --options runtime --timestamp --sign "$identity" "$driver"
signature="$(codesign -dv --verbose=4 "$driver" 2>&1)"
team="$(printf '%s\n' "$signature" | sed -n 's/^TeamIdentifier=//p')"
if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]] || ! grep -q '^Authority=Developer ID Application:' <<<"$signature"; then
    echo "A valid Developer ID Application certificate with a Team ID is required." >&2
    exit 2
fi
installer="$app/Contents/Resources/install-mic.applescript"
sed "s/__SKYPORT_SIGNING_TEAM__/$team/g" Resources/install-mic.applescript > "$installer"
grep -Fq "$team" "$installer"
requirement="anchor apple generic and certificate leaf[subject.OU] = \"$team\""
codesign --verify --strict -R="identifier \"org.skydriveport.microphone\" and $requirement" "$driver"
codesign --force --options runtime --timestamp --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict -R="identifier \"org.skydriveport.mac\" and $requirement" "$app"
echo "$app" > .build/mac-app-path
printf 'Built %s\n' "$app"
