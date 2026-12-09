import AppKit
import MurifloraKit
import WebKit

/// The app's regression tests, run before every release (tools/regress.sh starts the app with MURIFLORA_REGRESS).
///
/// They work the app's own window the way a person does, clicking buttons and switches, and check what the app
/// then did: the recorder it started, the files it wrote, the settings it saved. The app runs beside your own copy
/// with a throwaway folder (MURIFLORA_ROOT) and its own preferences; your mic is replaced by a speech file
/// (MURIFLORA_TEST_MIC), and settings that would reach outside the app (log-in item, updates, Google Drive) aren't
/// touched.
@MainActor
enum AppRegress {
    static var on: Bool { ProcessInfo.processInfo.environment["MURIFLORA_REGRESS"] != nil }
    private static var failures: [String] = []

    private static func check(_ ok: Bool, _ name: String, _ detail: String = "") {
        print((ok ? "  ✓ " : "  ✗ ") + name + (ok || detail.isEmpty ? "" : "  — " + detail))
        fflush(stdout)
        if !ok { failures.append(name) }
    }

    /// Runs JavaScript in the page (it may `await`) and returns its result.
    private static func js(_ app: AppDelegate, _ body: String) async -> Any? {
        try? await app.web.view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }
    private static func jsBool(_ app: AppDelegate, _ body: String) async -> Bool { (await js(app, body) as? Bool) ?? false }

    private static func wait(_ timeout: Double, _ ok: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await ok() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return await ok()
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    static func run(_ app: AppDelegate) async -> Bool {
        let core = app.core
        print("App (its own window, folder and preferences; test speech in place of the mic):")

        // 1–2 the window
        check(await wait(20) { await jsBool(app, "return typeof ui !== 'undefined' && !!ui.state") }, "app: the window loads")
        check(await jsBool(app, "const b = document.querySelector('#startBtn'); return !!b && !b.disabled"),
              "app: Start recording is ready to click", "missing or disabled (are permissions granted?)")

        // 3–5 start
        _ = await js(app, "document.querySelector('#startBtn').click()")
        check(await wait(40) { core.phase == .recording && core.sessionDir != nil }, "start: Start recording starts the recorder", "phase \(core.phase.rawValue)")
        guard let dir = core.sessionDir else { return finish(app) }
        check(await wait(5) { await jsBool(app, "return !!document.querySelector('#pauseBtn') && !!document.querySelector('#stopBtn')") },
              "start: the card shows Pause and Stop")
        _ = await js(app, "window.__stop = document.querySelector('#stopBtn')")
        for i in 0..<40 { core.talking = i % 2 == 0 ? "Kelsey Fisher" : "Fred Brown"; app.web.pushState(); await pause(0.03) }
        check(await jsBool(app, "return document.querySelector('#stopBtn') === window.__stop"),
              "start: Stop stays clickable while the card updates (it isn't redrawn under the mouse)")

        // 6 the live transcript
        _ = await js(app, "document.querySelector('#now [data-open]').click()")
        check(await wait(45) { await jsBool(app, "return [...document.querySelectorAll('.lines .line:not(.event) .text, #partial .line')].some(l => l.textContent.trim().length > 3)") },
              "live: the live transcript shows words as they're said")

        // an update asked for mid-recording waits for the recording to end (it replaces the recorder's files)
        Updates.shared.install(version: "9.9.9", tag: "v9.9.9")
        check(Updates.shared.waiting == "9.9.9" && Updates.shared.installing == nil, "update: asked for while recording, it waits until the recording ends")
        Updates.shared.cancelWaiting()

        // 7–9 pause and resume
        _ = await js(app, "document.querySelector('#pauseBtn').click()")
        check(await wait(8) { let shown = await jsBool(app, "return !!document.querySelector('#resumeBtn')"); return core.paused && shown },
              "pause: Pause pauses, and the card offers Resume")
        await pause(2)
        check(await jsBool(app, "return [...document.querySelectorAll('.lines .line:not(.event) .text, #partial .line')].some(l => l.textContent.trim().length > 3)"),
              "pause: the words so far stay in the live transcript")
        _ = await js(app, "document.querySelector('#resumeBtn').click()")
        check(await wait(8) { let shown = await jsBool(app, "return !!document.querySelector('#pauseBtn')"); return !core.paused && shown },
              "resume: Resume carries on transcribing")

        // 10–11 stop
        await pause(4)
        _ = await js(app, "document.querySelector('#stopBtn').click()")
        check(await wait(10) { core.phase == .finishing || !core.isRecording }, "stop: Stop stops recording")
        let done = await wait(150) { !core.isRecording && core.phase != .finishing }
        let transcript = (try? String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)) ?? ""
        check(done && transcript.split { $0.isWhitespace }.count > 20, "stop: the transcript is written", done ? "\(transcript.count) characters" : "still \(core.phase.rawValue)")

        // 12–16 the meeting afterwards
        let id = dir.lastPathComponent
        core.reloadIndex(); app.web.pushState()
        check(await wait(10) { await jsBool(app, "return !!document.querySelector('.side [data-open=\"\(id)\"]')") }, "meetings: the new meeting is in the list")
        _ = await js(app, "go('meeting', '\(id)')")
        check(await wait(10) { await jsBool(app, "return document.querySelectorAll('.lines .line[data-id] .text').length > 0") }, "meeting: opens with its lines")
        let edited = "Regression test edit \(Int.random(in: 1000...9999))"
        _ = await js(app, """
            const t = document.querySelector('.lines .line[data-id] .text');
            t.dispatchEvent(new MouseEvent('dblclick', { bubbles: true }));
            await new Promise(r => setTimeout(r, 300));
            document.querySelector('#editBox').value = '\(edited)';
            document.querySelector('[data-save]').click();
            """)
        check(await wait(5) { Session(dir: dir).visible(.withChat).contains { $0.text == edited } }, "meeting: editing a line saves it")
        _ = await js(app, "await new Promise(r => setTimeout(r, 500)); document.querySelector('#undoBtn').click()")
        check(await wait(5) { !Session(dir: dir).visible(.withChat).contains { $0.text == edited } }, "meeting: Undo takes the edit back")
        let word = ["release", "testing", "launch", "morning", "support"].first { transcript.lowercased().contains($0) } ?? "morning"
        _ = await js(app, "go('home'); const q = document.querySelector('#q'); q.value = '\(word)'; q.dispatchEvent(new Event('input', { bubbles: true }))")
        check(await wait(5) { await jsBool(app, "return !!ui.hits && ui.hits.has('\(id)')") }, "search: finds the meeting by a word said in it", "searched “\(word)”")
        _ = await js(app, "const q = document.querySelector('#q'); q.value = ''; q.dispatchEvent(new Event('input', { bubbles: true }))")

        // 17–22 settings, clicked on the settings page
        await settings(app)
        await about(app)
        return finish(app)
    }

    private static func openSettings(_ app: AppDelegate) async {
        _ = await js(app, "go('home'); await new Promise(r => setTimeout(r, 100)); go('settings'); await new Promise(r => setTimeout(r, 300))")
    }
    private static func click(_ app: AppDelegate, _ selector: String) async {
        _ = await js(app, "document.querySelector(\(WebUI.quote(selector))).click()")
        await pause(0.5)
    }

    private static func settings(_ app: AppDelegate) async {
        // every on/off switch that stays inside the app: click it, reopen Settings, see it changed; click it back
        let switches = ["openChatPanel", "micOffWhenZoomMuted", "assistantAccess", "archiveDeletesDrive", "a-muted", "a-speaks",
                        "x-contrast", "x-motion", "x-bigTargets", "x-spacing", "x-captions", "x-showTools", "x-announceLines", "x-announceStatus"]
        var stuck: [String] = []
        for id in switches {
            await openSettings(app)
            let sel = "#\(id)"
            guard let before = await js(app, "const i = document.querySelector('\(sel)'); return i ? i.checked : null") as? Bool else { stuck.append(id + " (missing)"); continue }
            await click(app, "label.switch:has(> \(sel))")
            await openSettings(app)
            let after = await js(app, "return document.querySelector('\(sel)').checked") as? Bool
            if after != !before { stuck.append(id) }
            await click(app, "label.switch:has(> \(sel))")
        }
        check(stuck.isEmpty, "settings: each on/off switch flips when clicked and stays flipped", "didn't: \(stuck.joined(separator: ", "))")

        await openSettings(app)
        await click(app, "label.switch:has(> #aiEnabled)")
        check(Settings.load().aiEnabled, "settings: AI clean-up can be switched on")
        await click(app, "label.switch:has(> #aiEnabled)")
        check(!Settings.load().aiEnabled, "settings: AI clean-up can be switched off again")

        // the AI choice: one that's installed and not already picked
        _ = await wait(20) { await jsBool(app, "return document.querySelectorAll('input[name=aiprov]').length > 0") }
        if let pick = await js(app, "const r = [...document.querySelectorAll('input[name=aiprov]')]; const o = r.find(i => !i.checked) || r[0]; if (!o) return null; o.click(); return o.value") as? String {
            await pause(0.5)
            check(Settings.load().aiProvider.rawValue == pick, "settings: the AI choice is saved", "picked \(pick), saved \(Settings.load().aiProvider.rawValue)")
        } else {
            print("  – settings: the AI choice (skipped: no AI assistant installed on this Mac)")
        }

        _ = await js(app, """
            const v = document.querySelector('#vocabulary');
            v.value = 'Lead Docket — our intake CRM\\nLOIS — AI assistant';
            v.dispatchEvent(new Event('change', { bubbles: true }));
            """)
        await pause(0.5)
        let terms = Settings.load().vocabulary
        check(terms.count == 2 && terms.first?.term == "Lead Docket" && terms.first?.meaning == "our intake CRM", "settings: Words to know are saved", "\(terms)")

        let silence = Settings.load().silenceStopMinutes
        _ = await js(app, "const n = document.querySelector('#silenceStopMinutes'); n.value = '45'; n.dispatchEvent(new Event('change', { bubbles: true }))")
        await pause(0.5)
        let saved = Settings.load().silenceStopMinutes
        _ = await js(app, "const n = document.querySelector('#silenceStopMinutes'); n.value = '\(silence)'; n.dispatchEvent(new Event('change', { bubbles: true }))")
        await pause(0.5)
        check(saved == 45 && Settings.load().silenceStopMinutes == silence, "settings: stop-after-no-sound minutes are saved", "saved \(saved)")

        // start mode: off → ask → off, quickly (the test app must never start recording on its own)
        await click(app, "input[name=mode][value=ask]")
        let asked = Prefs.shared.startMode == .ask
        await click(app, "input[name=mode][value=off]")
        check(asked && Prefs.shared.startMode == .off, "settings: the when-a-meeting-starts choice is saved")

        let theme = await js(app, "const t = [...document.querySelectorAll('[data-theme-pick]')].find(b => !b.classList.contains('on')); if (!t) return null; t.click(); return t.dataset.themePick") as? String
        await pause(0.5)
        check(theme != nil && Prefs.shared.theme == theme, "settings: the color scheme choice is saved", "picked \(theme ?? "none"), saved \(Prefs.shared.theme)")

        await click(app, "[data-text-step=\"0.1\"]")
        let bigger = (Prefs.shared.a11y["textSize"] as? Double) ?? 1
        await click(app, "[data-text-step=\"0\"]")
        let reset = (Prefs.shared.a11y["textSize"] as? Double) ?? 1
        check(abs(bigger - 1.1) < 0.01 && abs(reset - 1) < 0.01, "settings: text size buttons make text bigger and reset it", "bigger \(bigger), reset \(reset)")
    }

    /// The About page with made-up releases (the real list comes from GitHub): notes are formatted, every release
    /// since yours is listed, and an earlier one can be picked. Install isn't clicked: it would really reinstall.
    private static func about(_ app: AppDelegate) async {
        let r = { (v: String, early: Bool, notes: String) in "{version: '\(v)', early: \(early), url: 'https://example.com', date: '2026-12-0\(v.count % 9 + 1)T10:00:00Z', notes: \(WebUI.quote(notes))}" }
        let list = [r("0.9.1-beta.2", true, "## New\n\n- **Stops by itself** after 30 minutes"), r("0.9.1-beta.1", true, "## Fixed\n\n- **Stop** works"),
                    r("0.9.0", false, "## New\n\n- Pausing keeps the words"), r("0.8.9", false, "Older notes")]
        _ = await js(app, """
            const rs = [\(list.joined(separator: ","))];
            Object.assign(ui.state.app, { version: '0.9.0', channel: 'early', canInstall: true, installing: null,
              update: { version: '0.9.1-beta.2', url: 'https://example.com', notes: rs[0].notes }, whatsNew: rs.slice(0, 2), releases: rs });
            go('about'); renderPage(true);
            """)
        let shown = await js(app, """
            const n = document.querySelector('.about .relnotes');
            return n ? { bold: n.querySelectorAll('b').length, raw: /\\*\\*|##/.test(n.textContent), versions: n.querySelectorAll('h3').length } : null
            """) as? [String: Any]
        check((shown?["bold"] as? Int ?? 0) >= 2 && shown?["raw"] as? Bool == false && shown?["versions"] as? Int == 2,
              "about: release notes are formatted, one section per release since yours", "\(shown ?? [:])")
        let picked = await js(app, """
            const s = document.querySelector('#relPick'); if (!s) return null;
            const options = [...s.options].map(o => o.value);
            s.value = '0.8.9'; s.dispatchEvent(new Event('change', { bubbles: true }));
            await new Promise(r => setTimeout(r, 100));
            return { options, button: document.querySelector('#installRel')?.textContent, notes: document.querySelector('#versions .relnotes')?.textContent }
            """) as? [String: Any]
        let options = picked?["options"] as? [String] ?? []
        check(options.contains("0.8.9") && !options.contains("0.9.0") && picked?["button"] as? String == "Install 0.8.9"
              && (picked?["notes"] as? String ?? "").contains("Older notes"),
              "about: an earlier version can be picked, with its notes", "\(picked ?? [:])")
        app.web.pushState()   // put the real state back
    }

    private static func finish(_ app: AppDelegate) -> Bool {
        if app.core.isRecording { app.core.forceStop() }
        return failures.isEmpty
    }
}
