#!/bin/zsh
# Builds Muriflora.app (Dock + menu-bar app, with the muriflora-cli recorder inside) and installs it in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --quiet -Xswiftc -suppress-warnings   # errors still show
APP=~/Applications/Muriflora.app
VERSION=${MURIFLORA_VERSION:-0.8.3-beta.2}   # override only to test updates
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "")
[ -n "$(git status --porcelain 2>/dev/null)" ] && [ -n "$COMMIT" ] && COMMIT="$COMMIT+"
# update checks use the GitHub releases of the repo this was built from (owner/name from the git remote)
REPO=$(git remote get-url origin 2>/dev/null | sed -nE 's#.*github\.com[:/]([^/]+/[^/.]+)(\.git)?$#\1#p' || true)
WORK=.build/app; mkdir -p "$WORK"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
# Sign with the local certificate when there is one: macOS then ties permissions to "this app ID + this
# certificate", so they survive rebuilds. Without it, ad-hoc signing ties them to this exact build.
IDENTITY="Muriflora Local Signing"
if security find-identity -p codesigning | grep -q "$IDENTITY"; then SIGN="$IDENTITY"; else
  SIGN="-"; echo "note: no '$IDENTITY' certificate, signing ad hoc (permissions reset on each rebuild)"; fi
# Put each program in place as a new file (copy beside it, then rename over it), never by writing over the old
# one: a recorder or app still running from the old file keeps it, instead of macOS killing it mid-meeting.
place() { cp "$1" "$2.new"; [ -n "${3:-}" ] && codesign --force --sign "$SIGN" --identifier "$3" "$2.new"; mv -f "$2.new" "$2" }
place .build/release/MurifloraApp "$APP/Contents/MacOS/Muriflora"
place .build/release/MurifloraCLI "$APP/Contents/MacOS/muriflora-cli" local.muriflora.cli
rm -rf "$APP/Contents/Resources/web"; cp -R App/web "$APP/Contents/Resources/web"

# app icon: drawn by App/icon/make-icon.swift, rebuilt when the script changes
if [ ! -f "$WORK/AppIcon.icns" ] || [ App/icon/make-icon.swift -nt "$WORK/AppIcon.icns" ]; then
  swift App/icon/make-icon.swift "$WORK/icon.png" 2>/dev/null
  rm -rf "$WORK/AppIcon.iconset"; mkdir "$WORK/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$WORK/AppIcon.iconset" -o "$WORK/AppIcon.icns"
fi
cp "$WORK/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.muriflora.app</string>
  <key>CFBundleName</key><string>Muriflora</string>
  <key>CFBundleDisplayName</key><string>Muriflora</string>
  <key>CFBundleExecutable</key><string>Muriflora</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION%%-*}</string>
  <key>MurifloraVersion</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>MurifloraCommit</key><string>$COMMIT</string>
  <key>MurifloraRepo</key><string>$REPO</string>
  <key>MurifloraSource</key><string>$(pwd -P)</string>
  <key>NSHumanReadableCopyright</key><string>Muriflora: a wallflower at your meetings.</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Muriflora records your side of the meeting on its own track, so your words are labelled as you.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Muriflora transcribes meetings on your Mac.</string>
</dict></plist>
PLIST

# Open at login + restart after a crash (not after Quit). launchd waits 30 s between restarts.
cat > "$APP/Contents/Library/LaunchAgents/local.muriflora.agent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.muriflora.agent</string>
  <key>BundleProgram</key><string>Contents/MacOS/Muriflora</string>
  <key>AssociatedBundleIdentifiers</key><array><string>local.muriflora.app</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PLIST

codesign --force --sign "$SIGN" "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated
touch "$APP"   # so Finder and the Dock pick up the new icon
echo "Built $APP"
