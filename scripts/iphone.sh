#!/bin/bash
# Signing a build does not install it or submit it to Apple for review.
set -euo pipefail
cd "$(dirname "$0")/.."
team="${SKYPORT_TEAM:?Set SKYPORT_TEAM to your Apple Developer Team ID}"
if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Invalid Apple Developer Team ID." >&2
    exit 2
fi
bundle="${SKYPORT_IOS_BUNDLE_ID:-org.skydriveport.ios.$team}"
if [[ ! "$bundle" =~ ^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$ ]]; then
    echo "Invalid SKYPORT_IOS_BUNDLE_ID." >&2
    exit 2
fi
out="${1:-$PWD/.build/iphone}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
workspace="$(mktemp -d "${TMPDIR:-/private/tmp}/SkyPortPhone.XXXXXXXX")"
mkdir -p "$workspace/Payload"
xcodebuild -project iOS/PhoneCall.xcodeproj -scheme PhoneCall -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$workspace/Derived" \
    -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build
app="$workspace/Derived/Build/Products/Release-iphoneos/PhoneCall.app"
test -f "$app/embedded.mobileprovision"
codesign --verify --deep --strict "$app"
ditto --noextattr --norsrc "$app" "$workspace/Payload/PhoneCall.app"
codesign --verify --deep --strict "$workspace/Payload/PhoneCall.app"
ditto --norsrc --noextattr -c -k --keepParent "$workspace/Payload" "$out/SkyPort-iPhone.ipa"
echo "$out/SkyPort-iPhone.ipa"
