#!/bin/bash
# Test guests for Muriflora: two Chrome guests join a Zoom meeting and take turns talking.
#   tools/zoom-test/guests.sh join <meeting-id>     start, join, connect audio, unmute
#   tools/zoom-test/guests.sh leave                 leave the meeting and close their Chrome windows
# Guests use throwaway Chrome profiles in $WORK, cameras off, fake mics playing text-to-speech.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${MURIFLORA_TEST_DIR:-$HOME/Library/Caches/muriflora-zoom-test}"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$WORK"
wait_s() { perl -e "select(undef,undef,undef,$1)"; }

voices() {
  [ -f "$WORK/a.wav" ] && [ -f "$WORK/b.wav" ] && return
  local A="Hi, this is test voice A. I'm talking now so Zoom should highlight my tile in green. One, two, three, four, five, six, seven, eight."
  local B="And this is test voice B. Now it's my turn, so my tile should be the one with the green edge. Nine, ten, eleven, twelve, thirteen."
  dur() { afinfo "$1" | awk '/estimated duration/ {print $3}'; }
  say -v Samantha -o "$WORK/a0.aiff" "$A"; say -v Daniel -o "$WORK/b0.aiff" "$B"
  local sa sb
  sa=$(python3 -c "print(int((30-$(dur "$WORK/a0.aiff"))*1000))"); sb=$(python3 -c "print(int((15-$(dur "$WORK/b0.aiff"))*1000))")
  # 30-second loops: A talks from 0 s, B from 15 s
  say -v Samantha -o "$WORK/a.aiff" "$A [[slnc $sa]]"; say -v Daniel -o "$WORK/b.aiff" "[[slnc 15000]] $B [[slnc $sb]]"
  for v in a b; do afconvert -f WAVE -d LEI16@48000 -c 1 "$WORK/$v.aiff" "$WORK/$v.wav"; done
}

join() {
  local id="$1"; [ -n "$id" ] || { echo "usage: $0 join <meeting-id>"; exit 1; }
  voices
  for v in a b; do
    local port=$([ $v = a ] && echo 9301 || echo 9302)
    # AudioServiceSandbox off: otherwise Chrome's audio sandbox can't read the voice file and the guest sends silence
    nohup "$CHROME" --user-data-dir="$WORK/chrome-$v" --remote-debugging-port=$port \
      --use-fake-ui-for-media-stream --use-fake-device-for-media-stream --use-file-for-fake-audio-capture="$WORK/$v.wav" \
      --disable-features=AudioServiceSandbox --autoplay-policy=no-user-gesture-required \
      --no-first-run --no-default-browser-check --window-size=900,700 \
      "https://zoom.us/wc/join/$id" > "$WORK/chrome-$v.log" 2>&1 &
  done
  wait_s 8
  for pair in "9301|Test Voice A" "9302|Test Voice B"; do
    node "$HERE/cdp.mjs" "${pair%%|*}" eval "(async () => {
      const sleep = ms => new Promise(r => setTimeout(r, ms));
      const btn = re => [...document.querySelectorAll('button')].find(x => re.test((x.innerText || x.getAttribute('aria-label') || '').trim()));
      btn(/^Stop Video\$/)?.click();
      const i = document.getElementById('input-for-name');
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(i, '${pair#*|}');
      i.dispatchEvent(new Event('input', { bubbles: true }));
      await sleep(500); btn(/^Join\$/).click(); await sleep(7000);
      btn(/^Got it\$/)?.click();
      const ja = btn(/join audio/i); if (ja) { ja.click(); await sleep(2000); btn(/computer audio/i)?.click(); await sleep(1500); }
      btn(/^Unmute/i)?.click(); await sleep(1000);
      return '${pair#*|}: ' + ([...document.querySelectorAll('button')].some(x => /mute my microphone/i.test(x.getAttribute('aria-label') || '')) ? 'in, unmuted' : 'check its window');
    })()"
  done
  echo "If Zoom shows an AI-transcription notice in a guest window, click it there (a person should accept it)."
}

leave() {
  for port in 9301 9302; do
    node "$HERE/cdp.mjs" $port eval "(async () => { const b = re => [...document.querySelectorAll('button')].find(x => re.test((x.innerText || x.getAttribute('aria-label') || '').trim()));
      b(/^Leave\$/)?.click(); await new Promise(r => setTimeout(r, 1500)); b(/^Leave Meeting\$/i)?.click(); await new Promise(r => setTimeout(r, 1500)); return 'left' })()" 2>/dev/null || true
  done
  pkill -f "user-data-dir=$WORK/chrome-" || true
  echo "guests gone"
}

case "$1" in join) join "$2" ;; leave) leave ;; *) echo "usage: $0 join <meeting-id> | leave"; exit 1 ;; esac
