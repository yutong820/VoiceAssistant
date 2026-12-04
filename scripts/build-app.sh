#!/bin/bash
# Builds VoiceAssistant.app into ./build and signs it.
# Signs with the "VoiceAssistant Dev" certificate if it exists (see create-signing-cert.sh),
# so macOS keeps the microphone/accessibility permissions across rebuilds.
# Without it, the app is ad-hoc signed and the permissions must be granted again after each build.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="VoiceAssistant"
BUNDLE_ID="local.VoiceAssistant"
VERSION="$(cat VERSION)"
IDENTITY_NAME="VoiceAssistant Dev"
APP="build/${APP_NAME}.app"

swift build -c release --arch arm64

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/arm64-apple-macosx/release/${APP_NAME}" "$APP/Contents/MacOS/${APP_NAME}"
# The group's shared prompts and replacements.
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' glossary/mri.json
cp glossary/mri.json "$APP/Contents/Resources/Glossary.json"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>VoiceAssistant turns your speech into text, entirely on this Mac.</string>
</dict>
</plist>
PLIST

if security find-identity -p codesigning | grep -q "\"${IDENTITY_NAME}\""; then
    codesign --force --sign "${IDENTITY_NAME}" "$APP"
    echo "Signed with '${IDENTITY_NAME}'."
else
    codesign --force --sign - "$APP"
    echo "Ad-hoc signed (run scripts/create-signing-cert.sh once to keep permissions across rebuilds)."
fi

echo "Built $APP"
