#!/bin/bash
# Builds the app and zips it into dist/ for sharing with the group.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
VERSION="$(cat VERSION)"
mkdir -p dist
ZIP="dist/VoiceAssistant-${VERSION}.zip"
rm -f "$ZIP"
# ditto keeps the code signature and extended attributes intact.
ditto -c -k --keepParent build/VoiceAssistant.app "$ZIP"
echo "Packaged $ZIP ($(du -h "$ZIP" | cut -f1))"
