#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
python3 -u Checks/guard.py
sh Driver/PhoneMic/build.sh test
(
    cd Relay
    npm ci --omit=dev --ignore-scripts
    npm test
)
echo "SkyPort checks complete"
