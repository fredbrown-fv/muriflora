#!/bin/zsh
# Muriflora's regression tests. tools/release.sh runs them before every release and stops if any fails.
#
#   tools/regress.sh            all of them (about 4 minutes)
#
# 1. selftest  checks of the parts on their own: speaker names, echo, settings, AI replies, …
# 2. recorder  the real `record` command: start, live lines, pause, resume, stop, files written, the real mic
# 3. app       the app's own window, clicked like a person would: Start, Pause, Resume, Stop, the live and finished
#              transcript, editing, Undo, search, and Settings
#
# Nothing here touches your meetings, settings or preferences: the tests use a throwaway folder and their own
# preferences, never post in Zoom's chat, and read a speech file (made with `say`) in place of your mic, so they're
# quiet. Run them with nothing else recording. Needs the permissions the app has (mic, screen, accessibility) for
# the terminal running this. Keeps the display awake while it runs (recording needs one); the Mac must be unlocked.
set -uo pipefail
cd "$(dirname "$0")/.."
fail() { print -P "%F{red}✗%f $1" >&2; exit 1 }
step() { print -P "%F{green}==>%f %B$1%b" }

# screen capture needs a display: wake it and keep it awake until the tests finish
caffeinate -du -w $$ &

# the release build: it's what ships, and the Mac's security software (Elastic Endpoint) has been killing the
# debug build of the app on sight (SIGKILL, no crash report) while leaving the release build alone
step "Building"
swift build -c release -Xswiftc -suppress-warnings 2>&1 | grep -E 'error:|Build complete' || fail "Build failed."
swift build -c release -Xswiftc -suppress-warnings 2>&1 | grep -q 'Build complete' || fail "Build failed."
bin=$(swift build -c release --show-bin-path)

tmp=$(mktemp -d -t muriflora-regress)
trap 'rm -rf "$tmp"' EXIT
failed=()

step "1/3 Self-tests"
out=$("$bin/MurifloraCLI" selftest 2>&1); print -r -- "$out" | grep -E '✗|passed|failed'
print -r -- "$out" | grep -q 'all passed' || failed+=(selftest)

step "2/3 Recorder"
"$bin/MurifloraCLI" regress || failed+=(recorder)

step "3/3 App"
say -r 170 -o "$tmp/speech.aiff" "Good morning everyone. Today we will review the release plan for the new phone features. The intake team finished testing yesterday and the results look good. Next we need to confirm the launch date with the support team. Please send any open questions before Friday."
mkdir -p "$tmp/root"
print '{"noticeMode":"off","openChatPanel":false,"aiEnabled":false}' > "$tmp/root/settings.json"
MURIFLORA_REGRESS=1 MURIFLORA_ROOT="$tmp/root" MURIFLORA_TEST_MIC="$tmp/speech.aiff" \
  MURIFLORA_CLI="$bin/MurifloraCLI" MURIFLORA_WEB="$PWD/App/web" \
  timeout 600 "$bin/MurifloraApp" 2>/dev/null || failed+=(app)
pkill -INT -f "$bin/MurifloraCLI record" 2>/dev/null   # in case the app test left its recorder running

if (( ${#failed} )); then
  print -P "\n%F{red}✗ Failed: ${(j:, :)failed}%f"
  exit 1
fi
print -P "\n%F{green}✓ All regression tests passed.%f"
