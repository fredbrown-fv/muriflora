# Zoom test rig

Lets Muriflora be tested against a real Zoom meeting without other people.

- `guests.sh join <meeting-id>`: two Chrome guests, "Test Voice A" and "Test Voice B", join the meeting with their cameras off. They take turns talking (text-to-speech on a 30-second loop: A from 0 s, B from 15 s).
- `guests.sh leave`: they leave, and their Chrome windows close.
- `setview.swift`: switches the Zoom app's view through Accessibility (`swiftc -O setview.swift -o setview`, then `./setview "Speaker"`, `"Gallery"`, `"Dynamic gallery"` or `"Multi-speaker"`).
- `cdp.mjs`: drives the guest pages over Chrome's DevTools port (`node cdp.mjs 9301 eval '<js>'`).

Needs Google Chrome and Node 22 or newer. Zoom's web client may ask each guest to accept an AI-transcription notice: a person should click it. If it shows a CAPTCHA, stop.

Example run (Zoom 7.2.5, 2026-12-04): in Speaker, Gallery, Dynamic gallery and Multi-speaker views, `muriflora-cli watch` named A and B in turn from Zoom's green edge.
