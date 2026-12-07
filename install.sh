#!/bin/zsh
# Installs (or updates) Muriflora:
#   curl -fsSL https://raw.githubusercontent.com/fredbrown-fv/muriflora/main/install.sh | zsh
#
# What it does, in order:
#   1. checks for macOS 26+ and Apple's command-line developer tools (Swift 6.2+, git)
#   2. clones the code to ~/Library/Application Support/Muriflora/source (or updates it there)
#   3. makes a local code-signing certificate once, so macOS remembers the app's permissions
#   4. builds Muriflora and installs it in ~/Applications, then opens it
# Nothing needs sudo. The app then asks for its permissions and offers to connect itself to Claude.
set -euo pipefail

REPO_URL="https://github.com/fredbrown-fv/muriflora.git"
SRC="${MURIFLORA_SRC:-$HOME/Library/Application Support/Muriflora/source}"

step() { print -P "%F{green}==>%f %B$1%b" }
fail() { print -P "%F{red}✗%f $1" >&2; exit 1 }

# 1. requirements
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 26 )) || fail "Muriflora needs macOS 26 or later (this Mac has $(sw_vers -productVersion))."

if ! xcrun --find swift >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  step "Installing Apple's command-line developer tools"
  xcode-select --install 2>/dev/null || true
  fail "Finish the install in the window that just opened, then run this command again."
fi
swiftv=$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+)\.([0-9]+).*/\1 \2/p' | head -1)
read -r smaj smin <<< "${swiftv:-0 0}"
if (( smaj < 6 || (smaj == 6 && smin < 2) )); then
  fail "Muriflora needs Swift 6.2 or later (found ${smaj}.${smin}). Update Xcode or run: softwareupdate --list"
fi
[[ -d /Applications/zoom.us.app ]] || print -P "%F{yellow}!%f Zoom isn't in /Applications. Muriflora works with the Zoom desktop app: install it from zoom.us/download."

# 2. code
if [[ -d "$SRC/.git" ]]; then
  step "Updating the code in $SRC"
  # (an early release may have left the copy ahead of main: then start it again from main)
  git -C "$SRC" fetch --quiet --tags --force origin
  git -C "$SRC" pull --ff-only --quiet 2>/dev/null || git -C "$SRC" checkout --quiet --force -B main origin/main
else
  step "Downloading Muriflora to $SRC"
  mkdir -p "${SRC:h}"
  git clone --quiet "$REPO_URL" "$SRC"
fi
cd "$SRC"

# 3. signing certificate (once)
step "Checking the local signing certificate"
tools/make-cert.sh

# 4. build, install, open
step "Building Muriflora (this takes a few minutes the first time)"
osascript -e 'tell application id "local.muriflora.app" to quit' >/dev/null 2>&1 || true
tools/make-app.sh
open "$HOME/Applications/Muriflora.app"

step "Done. Muriflora is open."
cat <<'EOF'

Next, in the Muriflora window:
  • Click Allow for each permission (Accessibility, Screen & System Audio Recording, Microphone),
    and switch Muriflora on in System Settings when it opens.
  • Click Connect on "Let Claude read your meetings" if you use Claude Code or Claude Desktop.
Muriflora tells you when there's a new version; click Install in About (or turn on
Settings → Keep Muriflora up to date automatically).
EOF
