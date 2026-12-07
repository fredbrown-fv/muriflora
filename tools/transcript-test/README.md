# Transcript test bench

Checks who-said-what and word accuracy without a live call. A test meeting is a folder like a recorded one
(`me.caf`, `them.caf`, `timeline.jsonl`), plus `truth.json` (who really said what, when) when it's made up.

```bash
muriflora-cli scenario /tmp/standup                 # make a test meeting from standup.txt with macOS voices
muriflora-cli simulate /tmp/standup                 # play it through live transcription, then score it
muriflora-cli score /tmp/standup --sim sim          # score an earlier run again
```

- `scenario DIR [--script FILE] [--echo 0.3] [--seed N]`: each script line is spoken by its person's voice, back to
  back (or overlapping, with a negative gap). Your mic track gets your lines plus a quieter, delayed, muffled copy of
  everyone else, as with Zoom on speakers instead of headphones. Zoom's green edge is modelled as checked every
  ~0.58 s and landing 0.2–1.0 s after someone starts talking (as measured on a real call, 2026-12-07).
- `simulate DIR [--segment N] [--from S] [--seconds N] [--speed 4] [--out NAME]`: works on real meetings too (any
  folder in ~/Documents/Muriflora, or links to its files). Results go to `DIR/NAME/events.jsonl`. The echo check waits
  on the speech engine's own progress, so how fast you play it matters less, but `--speed 1` is closest to a real call.
- `score`: echo duplicates (your name on someone else's words), and with `truth.json` the word error rate, how many
  recognized words have the right name, and the runs of words with a wrong name.

Write your own script: `me NAME`, `voice NAME = VOICE` (any `say -v '?'` voice), `join NAME`, then
`GAP | NAME | TEXT` lines. See `standup.txt`.

For a live Zoom check with real guests, see `tools/zoom-test`.

## Your mic track and the call's sound

The mic is recorded through macOS's voice processing, which removes whatever is playing through the speakers (the
call) from `me.caf`, so the call no longer gets transcribed under your name. It also evens out your level. The recorder log
shows `mic: voice processing …`; if it can't start, recording falls back to the plain mic and says so. `record --raw-mic`
records the plain mic on purpose.

- `echo DIR [--from S] [--seconds N] [--words]`: how many words in that stretch of `me.caf` are the call. A plain mic
  without headphones is mostly call; with voice processing it should be at most a few words.
- `echo-probe [--seconds N] [--out DIR]`: during a call, records the plain mic, the voice-processed mic and Zoom side by
  side, to compare.
