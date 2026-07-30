#!/bin/bash
# Builds VoiceBridge.app, installs the whisper model, and launches it.
set -euo pipefail
cd "$(dirname "$0")"

APP="VoiceBridge"
BUNDLE="build/$APP.app"
SUPPORT="$HOME/Library/Application Support/VoiceBridge"
MODEL="ggml-small.en.bin"

echo "==> Checking prerequisites"
command -v whisper-cli >/dev/null || { echo "missing whisper-cli — run: brew install whisper-cpp"; exit 1; }
mkdir -p "$SUPPORT"
if [ ! -f "$SUPPORT/$MODEL" ]; then
  if [ -f "models/$MODEL" ]; then
    echo "    installing model into Application Support"
    cp "models/$MODEL" "$SUPPORT/$MODEL"
  else
    echo "    downloading $MODEL"
    curl -Lf --progress-bar -o "$SUPPORT/$MODEL" \
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL"
  fi
fi

echo "==> Compiling"
swift build -c release

echo "==> Rendering icon"
rm -rf build/AppIcon.iconset
swift Tools/MakeIcon.swift build/AppIcon.iconset >/dev/null

echo "==> Assembling bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp ".build/release/$APP" "$BUNDLE/Contents/MacOS/$APP"
iconutil -c icns build/AppIcon.iconset -o "$BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP</string>
  <key>CFBundleDisplayName</key><string>Voice Bridge</string>
  <key>CFBundleIdentifier</key><string>local.voicebridge</string>
  <key>CFBundleExecutable</key><string>$APP</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <!-- Both prompts are required: one to record, one to drive iTerm2. -->
  <key>NSMicrophoneUsageDescription</key>
  <string>VoiceBridge records your voice locally to transcribe it into your terminal.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>VoiceBridge types the transcribed text into your iTerm2 session.</string>
</dict>
</plist>
PLIST

echo "==> Signing (ad-hoc)"
codesign --force --sign - "$BUNDLE" >/dev/null 2>&1

echo "==> Installing to /Applications"
pkill -x "$APP" 2>/dev/null || true
sleep 1
rm -rf "/Applications/$APP.app"
cp -R "$BUNDLE" "/Applications/$APP.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "/Applications/$APP.app" 2>/dev/null || true

if [ "${NO_LAUNCH:-0}" != "1" ]; then
  echo "==> Launching"
  open "/Applications/$APP.app"
fi
cat <<'NOTE'
Done. Double-tap Control to dictate.

  Turn off the built-in Dictation shortcut first, or both will fire:
    System Settings › Keyboard › Dictation › Shortcut → Off

  No menu bar icon by design. Useful commands:
    /Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --status
    /Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --enable-login-item
    pkill -x VoiceBridge          # quit
NOTE
