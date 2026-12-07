# Muriflora (beta)

> **Beta.** Muriflora is new and still changing. Transcripts can miss or mishear words or put a line under the wrong name, and a Zoom update can break it. Check the transcript before relying on it.

*Muriflora* is a Latin-style name for the wallflower (*murus*, wall + *flos*, flower): it sits quietly at the edge of your meetings and takes notes.

Local Zoom transcripts with real speaker names. No bot joins the call, nothing shows up in Zoom, and no audio leaves your Mac.

Needs macOS 26 or later and the Zoom desktop app. The installer gets Apple's free command-line developer tools if needed. Notes need Claude Code.

## Muriflora in your meeting

If you followed a link from a Zoom chat, someone in your meeting is using Muriflora to keep notes:

- **What it does:** it transcribes the meeting on their Mac, with names taken from Zoom, and keeps the chat. After the meeting Claude writes a summary for them.
- **No bot:** nothing joins the call and nothing is added to Zoom. Speech is turned into text on their Mac by Apple's built-in speech recognition.
- **Where it goes:** the transcript and notes are kept by the person who posted the note, like notes they'd type themselves. Audio is kept on their Mac for a few days (7 by default) and then deleted. The text is sent to Claude to write the summary, and to Google Drive if they've turned that on.
- **If you'd rather not:** say so in the meeting or message them, and they can stop it or leave you out of their notes.

## Install

Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/fredbrown-fv/muriflora/main/install.sh | zsh
```

It checks for macOS 26 and Apple's command-line developer tools (and starts their install if they're missing), downloads the code to `~/Library/Application Support/Muriflora/source`, makes a local signing certificate so macOS remembers the app's permissions, then builds Muriflora, puts it in `~/Applications` and opens it. No `sudo`. [Read the script first](install.sh) if you like; it's short.

Then, in the Muriflora window, click **Allow** for each permission and switch Muriflora on in System Settings, and click **Connect** to let Claude read your meetings.

### Or ask Claude to install it

In Claude Code (or the Code tab in the Claude app), say:

> Install Muriflora from https://github.com/fredbrown-fv/muriflora

Claude runs the installer above and tells you what to click. *For Claude and other AI assistants:* run the one-line installer, show the user its output, and stop there. Don't approve macOS permission prompts or System Settings switches yourself: the user turns on Accessibility, Screen & System Audio Recording and Microphone for Muriflora.

### Updates

Muriflora checks this repository's releases when it starts and once a day. When there's a newer one it shows **Update to …** in its menus and on the About page; click **Install** and it fetches that release, rebuilds, and reopens (a few minutes). Nothing is installed until you click, so a bad release can't reach your Mac by itself.

To have updates install themselves instead, turn on Settings → **Keep Muriflora up to date automatically**: new versions then install while nothing is being recorded. A version that fails to build is retried after a day; the log is in `~/Library/Logs/Muriflora/update.log`. Running the installer again also updates.

**Early releases.** Turn on Settings → **Get early releases** (or the same switch on the About page) to get new features as soon as they're out, before everyone else. They're less tested, so something is more likely to break; please [report it](#feedback) when it does. Switch it off to go back: Muriflora then offers **Switch to …**, the current regular release, and you're never offered early releases again unless you switch it back on. Early releases show as `0.7.0-beta.1` and so on; when that version is ready for everyone it comes out as plain `0.7.0`, which early users get too.

### From a clone

```bash
git clone https://github.com/fredbrown-fv/muriflora.git && cd muriflora
tools/make-cert.sh   # once
tools/make-app.sh    # builds and installs ~/Applications/Muriflora.app
```

The app updates the checkout it was built from.

## How it works

| Piece | How |
|---|---|
| **You** | Your microphone, recorded on its own track, is always you. |
| **Everyone else** | Zoom's audio, captured on a second track with ScreenCaptureKit. |
| **Names** | Twice a second, the tool reads Zoom's meeting window through macOS Accessibility, which gives each video tile's name, mute state and exact position. One small capture of the Zoom window then checks the pixels along each tile's edge for **Zoom's green active-speaker border**. If no tile has a green edge, one big tile among small ones is taken as the speaker. Plain pixel checks take about 50 ms, with no OCR or AI, and nothing is saved. Zoom 7.2.5 doesn't name the speaker in its accessibility tree, so the green edge is what works: tested in Speaker, Gallery, Dynamic gallery and Multi-speaker views. |
| **Text** | Apple's on-device SpeechAnalyzer transcribes both tracks live, with word-level timestamps. Each word from Zoom's track gets whoever Zoom marked as talking at that moment. Words still being spoken show in grey about once a second, and settle into the transcript a few seconds later. |
| **Chat, joins, leaves** | Zoom's chat panel is read through Accessibility, so it has to be open (the app opens it). Joins come from new names. Someone only counts as gone after 15 s unseen *and* once Zoom's participant count has dropped, so changing views doesn't look like people leaving. |
| **Notes** | After the call, the transcript goes to Claude through the Claude Code CLI (`claude -p`), using your existing Claude sign-in. Claude gets no tools, no MCP servers and no project files. It writes `summary.md` with a summary, decisions, action items, open questions and notes by topic. |

Audio and transcription stay on your Mac. Only the finished transcript text goes to Claude.

In a 1:1, the other person is simply whoever else is in the call. Participants' tiles must be visible: the Zoom window can be covered but not minimised, and a speaker on another gallery page can't be seen.

To test without other people, see [tools/zoom-test](tools/zoom-test/README.md): two Chrome guests join your meeting and take turns talking.

## Command-line setup

To use the recorder from a terminal instead of the app:

```bash
swift build -c release
```

Then run the guided setup from the app you'll use it in (Terminal, iTerm, …):

```bash
.build/release/MurifloraCLI setup
```

Setup works out which app macOS will ask about. Then, one permission at a time, it opens the right page in System Settings, tells you what to switch on, and waits until it's on:
- **Accessibility**, to read Zoom's names
- **Screen & System Audio Recording**, to capture Zoom's audio. macOS may need the app restarted before this takes effect.
- **Microphone**

It then offers to download Apple's speech model, checks for Claude Code, and shows the name your mic will be labelled with. `muriflora-cli check` shows the same status without changing anything.

Zoom 7.2.5 doesn't tag your own tile with "(me)". The tool uses your Mac account's full name when it matches someone in the call. Set `MURIFLORA_MY_NAME` if Zoom shows you under a different name.

## The app

```bash
tools/make-app.sh   # builds ~/Applications/Muriflora.app
open ~/Applications/Muriflora.app
```

Muriflora is a regular Mac app: it shows in the Dock and ⌘Tab, can be kept in the Dock, and also has a flower icon in the menu bar. Closing the window hides it; click the Dock icon to bring it back.

**When a Zoom meeting starts** (menu bar or Settings):
- *Flash and beep until I start recording* (the default): the menu-bar icon shows **Rec?** and flashes, then beeps after a delay. Click it to start, or choose **Not this meeting**. Settings change the sound, volume, delay, how often it repeats and when it gives up; you can mute sounds (flash only) or snooze.
- *Start recording automatically.*
- *Do nothing.*

**Recording stops by itself** when the Zoom meeting window closes, and the transcript and notes are written.

**Pause** (sidebar, menu-bar icon, or File → Pause Transcribing, ⌥⌘P) stops listening until you resume: nothing said meanwhile is recorded or transcribed, and chat posted meanwhile isn't kept. The transcript marks where it paused and resumed. **Stop** while the Zoom meeting is still going asks first: *Keep Transcribing*, *Pause Instead* or *Stop Anyway*.

**Telling people.** When recording starts, Muriflora can post a note in the Zoom chat: *"Transcription by Muriflora"*, with "Muriflora" linked to [a short page](https://fredbrown-fv.github.io/muriflora/) for the people in your meeting (its source is in `site/`, published from the `gh-pages` branch). Settings → Telling people:
- *Post a note unless it's already there* (the default): it looks back through the last 100 chat messages (you can change how many) for a message that mentions Muriflora, from you or anyone else, so a meeting with several people using Muriflora gets one note.
- *Always post a note.*
- *Remind me, and let me choose:* a banner asks you to **Post note in chat** or say **I'll tell them myself**. The same banner shows if a note couldn't be posted.
- *Don't post anything or remind me.* Some places require everyone in a conversation to agree to it being recorded, including California, Florida, Illinois, Maryland, Massachusetts, Montana, New Hampshire, Pennsylvania and Washington, so only choose this if no one needs to be told.

The note is posted by typing into Zoom's chat through Accessibility, so it goes to whoever Zoom's chat is set to send to (normally Everyone). Older messages are read by scrolling the chat panel up briefly. You can edit the note's text; the word Muriflora in it carries the link (if Zoom's link box can't be used, the address is written after the text). `muriflora-cli notice` posts it by hand, and `muriflora-cli notice --check` reports whether the chat already has one.

**The window** is an HTML page in a WebView (`App/web`). Drag it by its top edge. Color schemes: Day at the Beach (default), Sunset Boardwalk, Sea Glass, Wallflower Garden, Mushroom Grove, Fairy Glen and Terminal (one fixed-width font, square edges, phosphor green on near-black, or ink on paper in light mode), each with light and dark colors. Light or dark follows macOS unless you choose one in Settings or View → Appearance. The sidebar has the current recording, search (titles, names, words) with Today/Week/Month/All, and every meeting grouped by day.

Each meeting has *Transcript* (default), *Transcript + chat*, *Chat* and *Notes* tabs. Joins and leaves show as grey lines. To fix things:
- double-click a line (or ✏️) to edit it; ⌘↩ saves, Esc cancels;
- click a name to change the speaker, or rename that speaker from that line on;
- 🗑 deletes a line; ⌘Z undoes.

Fixes are saved apart from the recording, in `edits.json`, so editing during a live meeting is safe. `transcript.md` and the Google Doc are rewritten with them.

**Settings** are grouped (General, Meetings & alerts, Telling people, Appearance, Storage & Drive, AI assistants) with a search box. They also cover how long to keep audio (default 7 days) and transcripts (default 1 year; old files go to the Trash), opening Zoom's chat panel, open at login, and Google Drive.

**If the app or recorder dies mid-meeting**, it resumes the recording into the same meeting (a new audio segment; the transcript notes "Recording resumed after an interruption"). It waits 5, 20, then 60 s between tries and gives up after 3 failures, or 2 that die within a minute, and then writes the transcript from the audio it has. If the app itself crashes 3 times in 10 minutes it starts in safe mode and won't start or resume recordings by itself.

**Open at login and crash restart** use a launch agent inside the app (`local.muriflora.agent`). It restarts the app only after a crash, so Quit stays quit.

**Permissions** survive rebuilds because `make-app.sh` signs with the local certificate "Muriflora Local Signing". To reset just this app's permissions: `tccutil reset All local.muriflora.app`. The certificate is made once with `openssl` and imported into the login keychain; without it, `make-app.sh` signs ad hoc.

**Menus:** File (start/stop ⌘R/⌘., pause ⌥⌘P, find ⇧⌘F), Edit (copy and paste work in the page; ⌘Z undoes transcript fixes), View (⌘1–⌘4 switch Transcript / + Chat / Chat / Notes; appearance; color scheme; bigger and smaller text ⌘+ / ⌘−), Go (⌘[ and ⌘] for newer and older meetings, ⌘L the meeting being recorded), and Help.

**Keyboard.** ⌘P (or ⇧⌘P, or ⌘K) opens the command palette: type a few letters of a command or a meeting (title, person or day), ↑↓ to choose, ↩ to run, esc to close. Each command shows its shortcut on the right, so you can skip the palette next time. ⌘/ (Help → Keyboard Shortcuts) lists every shortcut; ones that don't apply right now are dimmed. In the sidebar search, ↓ moves into the list and ↩ opens the first match; in the list, ↑↓ move and ↩ opens. In a transcript, Tab reaches the lines: ↑↓ (or j/k) move between them, ↩ edits, S changes who said it, ⌫ deletes. In Settings, ↑↓ pick a category, → or ↩ go into it, esc goes back, ⌘F searches.

| Do | Keys |
|---|---|
| Start recording | ⌘R |
| Pause / resume | ⌥⌘P |
| Stop and write the transcript | ⌘. |
| Open the live transcript | ⌘L |
| Search meetings | ⇧⌘F |
| Find in this meeting | ⌘F |
| Newer / older meeting | ⌘[ / ⌘] |
| All meetings | ⌘0 |
| Transcript, + chat, chat, notes | ⌘1 to ⌘4 |
| Undo a transcript fix | ⌘Z |
| Settings | ⌘, |
| Command palette / all shortcuts | ⌘P / ⌘/ |
| Bigger / smaller / actual text size | ⌘+ / ⌘− / View menu |

### Accessibility

Built in for everyone: everything works from the keyboard, with a visible focus ring; VoiceOver hears a name for every button and switch, and is told when recording starts, pauses, resumes and stops; Muriflora follows **Increase Contrast** and **Reduce Motion** from macOS.

**Settings → Accessibility** (or Help → Accessibility Options…) adds:

- **Text size** 80–200% for the whole window (also ⌘+ / ⌘−).
- **More contrast**: darker text, hints and borders.
- **Easier reading**: wider letter, word and line spacing and no italics (WCAG text spacing), which can help with dyslexia and low vision; and a choice of font (Verdana or fixed-width).
- **Larger buttons and rows** (44-point targets), for tremors or hard-to-aim pointers.
- **Large live captions**: while a meeting is transcribed, the words being said right now show big at the bottom, for people who are deaf or hard of hearing.
- **Reduce motion** and **always show the edit and delete buttons** on transcript lines.
- **VoiceOver**: have new transcript lines read aloud as they're written (off by default; use headphones so Zoom doesn't hear it).

**About** (Muriflora menu, menu-bar icon, or the sidebar footer) shows the version and build, explains the name, and checks for updates. Updates come from the GitHub releases of the repo the app was built from (`make-app.sh` reads it from the git remote); with no remote, the check says so. It checks once a day and shows "Update to…" in the menus when there is one.

The icon (a wallflower in a circle) is drawn by `App/icon/make-icon.swift`.

### Google Drive

Each finished meeting becomes a Google Doc in a folder you choose: the notes first, then the transcript with chat. Edits made afterwards update the same Doc. The app uses Google's `drive.file` permission, so it can only see the files and folders it created.

You need your own OAuth client:
1. Open Google Cloud Console and enable the Drive API.
2. Set up the OAuth consent screen.
3. Create an OAuth client ID of type *Desktop app*.
4. Paste the client ID and secret into Settings, then click **Connect**.

The secret and the sign-in token are kept in your login keychain.

`index.json` in `~/Documents/Muriflora` lists every meeting, including ones whose local copy has aged out but which are still on Drive.

## Use with Claude, ChatGPT or another AI assistant (MCP)

`muriflora-cli mcp` is a read-only [MCP](https://modelcontextprotocol.io) server over stdio, for Claude or any other assistant that speaks MCP. It reads `~/Documents/Muriflora` and nothing else: it can't record, change files or reach the network. Tools:

- `list_meetings`: meetings newest first, filtered by date range or person.
- `search`: meetings containing all the given words (title, people, notes, transcript, chat), with matching lines, times and speakers.
- `get_meeting`: details, who talked how much, chat count, Drive link, and the notes.
- `get_transcript`: what was said (`transcript`, `with_chat` or `chat`), with your fixes, in pages.

**Names.** You can call it Muriflora, Flora or Muri: "check my Flora notes from standup". Settings → AI assistants → Names lets you remove Flora and Muri or add your own nicknames; Muriflora always works. The server tells the assistant these names when it connects, so a new name takes effect in your next chat or session.

**Switching it off.** Settings → AI assistants → *Let AI assistants read my meetings*. While it's off the server offers no tools and answers that it's switched off, from the assistant's next question on, so nothing needs uninstalling. To remove it completely, remove `muriflora` from the assistant's MCP settings (`claude mcp remove muriflora` for Claude Code).

**The app sets this up for you:** when Claude Code or Claude Desktop is installed but not connected, it shows *Let Claude read your meetings* with a **Connect** button. Settings → AI assistants → Connect to Claude shows each one's status (and fixes it if the app has moved). For Claude Code it runs `claude mcp add`; for Claude Desktop it adds Muriflora to `claude_desktop_config.json`, keeping everything else (the old file is saved next to it as `claude_desktop_config.before-muriflora.json`), and offers to restart Claude Desktop. Help → Connect Claude to Your Meetings… gets you back there.

By hand, Claude Code (also the Code tab in the Claude app):

```bash
claude mcp add --scope user muriflora -- ~/Applications/Muriflora.app/Contents/MacOS/muriflora-cli mcp
```

Claude Desktop: Settings → Developer → Edit Config, then under `mcpServers` add
`"muriflora": { "command": "/Users/<you>/Applications/Muriflora.app/Contents/MacOS/muriflora-cli", "args": ["mcp"] }`.

**ChatGPT.** ChatGPT's Mac app runs local MCP servers through Codex, and shares Codex's config file (`~/.codex/config.toml`) with the Codex command line, so Settings → AI assistants → Connect to ChatGPT sets up both: it runs `codex mcp add` if you have the Codex command, or else adds this to the file, keeping everything else (the old file is saved as `config.before-muriflora.toml`):

```toml
[mcp_servers.muriflora]
command = "/Users/<you>/Applications/Muriflora.app/Contents/MacOS/muriflora-cli"
args = ["mcp"]
```

By hand in ChatGPT: Settings (⌘,) → MCP servers → Add server, name `muriflora`, type STDIO, the command above with the argument `mcp`; save and restart ChatGPT. Use it in a **Codex** conversation: as of December 2026 ChatGPT's ordinary chats often don't show local MCP tools ([openai/codex#38162](https://github.com/openai/codex/issues/38162)). ChatGPT on the web or a phone can't use it (see below).

**Other assistants.** Anything that can start a local (stdio) MCP server works: name `muriflora`, command `…/Muriflora.app/Contents/MacOS/muriflora-cli`, argument `mcp`; many apps take the same `mcpServers` JSON as Claude Desktop. Settings → AI assistants shows all of these ready to copy.

**It only works on this Mac.** The server has no web address and opens no network port: an app on your Mac starts it and talks to it over a pipe, and it ends when that app closes. If something tries to serve it over a network connection (wrapping it with `socat` or `inetd`, say), it refuses to start. So assistants that run only in the cloud (ChatGPT on the web, Claude.ai in a browser) can't reach your meetings, and neither can anyone on another machine. The only listener Muriflora ever opens is for Google Drive sign-in, on 127.0.0.1 (this Mac only), for the moments while you sign in. Any app you add it to can read your meetings, so only add it to assistants you trust, and switch it off in Settings → AI assistants when you don't want them to.

## Command line

```bash
.build/release/MurifloraCLI watch                   # live: who Zoom shows as talking
.build/release/MurifloraCLI record --install-model  # record; Ctrl-C to stop → transcript.md + summary.md
.build/release/MurifloraCLI summarize ~/Documents/Muriflora/<session>  # re-write the notes
.build/release/MurifloraCLI probe --raw             # dump Zoom's accessibility tree (calibration)
.build/release/MurifloraCLI selftest                # parser + name-matching tests
```

Sessions are saved to `~/Documents/Muriflora/<date_time>/`: `me.caf`, `them.caf`, `timeline.jsonl`, `transcript.md` and `summary.md`.

Add `--no-summary` to skip the notes. Set `MURIFLORA_CLAUDE_MODEL` to choose the model; otherwise it uses Claude Code's default.

## Known limits (proof of concept)

- Only works with the Zoom desktop app, and only with Zoom set to English.
- Headphones are best. Through speakers your mic also hears everyone else. The tool drops a mic word when Zoom's audio has the same word at the same moment, because Zoom never plays your own voice back to you. A few scraps can still slip through.
- When people talk over each other, or a room of people shares one device, Zoom shows a single name.
- Zoom updates may change how its window is laid out. If names stop appearing, use `probe --raw` to see what changed.
- Only chat that comes in while the panel is open is captured (Zoom only builds the rows on screen). Threaded replies aren't captured.
- The app is signed with a certificate made on your own Mac, so each person builds it themselves; there's no download.

## Releasing (for maintainers)

Work happens on the `next` branch; `main` is what everyone gets (the installer clones it).

```bash
tools/release.sh early 0.7.0-beta.1        # pre-release from next: only people with early releases on get it
tools/release.sh regular 0.7.0             # merges next into main and releases it to everyone
```

Each takes an optional notes file as a third argument (otherwise GitHub writes notes from the commits). The script sets the version in `tools/make-app.sh`, commits, tags, pushes and publishes the GitHub release; early ones are marked pre-release, which the app's update check (and versions before 0.7, which only read the "latest" release) skip unless early releases are on. To pull an early release that's broken, delete it on GitHub or publish the next one.

## Feedback

In the app: **Help → Report a Problem or Idea…** (also in the menu-bar icon and on the About page). Write what happened and choose whether to include diagnostics: versions, permissions, settings and the last recording's status messages, never what anyone said or typed, meeting names or people. You can see exactly what's included before sending. It opens a [Google Form](https://docs.google.com/forms/d/e/1FAIpQLSdemEUfFIbUM8unOoLFEn0MBQeG9Ze-P3IFAl0avFOwX5FeUw/viewform) filled in with it; sign in to Google, check it, and submit. Only the maintainer sees responses. `Muriflora.app/Contents/MacOS/Muriflora --print-diagnostics` prints the same diagnostics.

You can also open a GitHub issue, but issues are public.

## License

Public domain ([The Unlicense](LICENSE)).
