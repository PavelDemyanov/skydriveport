#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest=iOS/PhoneCall/Assets.xcassets/AppIcon.appiconset/AppIcon.png
rsvg-convert Resources/Mark.svg -o "$dest"
mkdir -p .build/Mark.iconset
sed 's/rx="0"/rx="224"/g' Resources/Mark.svg > .build/mac.svg
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        px=$((size*scale))
        suffix=""
        if [ "$scale" = 2 ]; then suffix="@2x"; fi
        dim=$((px*84/100))
        rsvg-convert -w "$dim" -h "$dim" --page-width "$px" --page-height "$px" --left "$(((px-dim)/2))" --top "$(((px-dim)/2))" .build/mac.svg -o ".build/Mark.iconset/icon_"$size"x"$size"$suffix.png"
    done
done
iconutil -c icns .build/Mark.iconset -o Resources/SkyPort.icns
