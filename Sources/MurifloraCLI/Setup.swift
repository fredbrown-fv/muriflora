import AppKit
import AVFoundation
import CoreGraphics
import Darwin

/// Guided first-run setup: walks through each macOS permission, opens the right System Settings page,
/// and waits until it's switched on.
enum Setup {
    // MARK: - Which app macOS will ask about

    /// macOS grants permissions to the app this command runs inside (Terminal, iTerm, Claude…), not to `muriflora-cli`.
    static func hostApp() -> (name: String, path: String)? {
        var pid = getppid()
        for _ in 0..<12 where pid > 1 {
            if let path = executablePath(pid), let range = path.range(of: ".app/Contents/MacOS/") {
                let bundle = String(path[..<range.lowerBound]) + ".app"
                let name = (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
                return (name, bundle)
            }
            pid = parentPID(pid)
        }
        return nil
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }

    private static func parentPID(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 1 }
        return info.kp_eproc.e_ppid
    }

    // MARK: - Permission checks

    static var accessibility: Bool { ZoomReader.isTrusted(prompt: false) }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var microphone: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Polls `granted` once a second until it's true or `seconds` pass.
    static func wait(_ seconds: Int, until granted: () -> Bool) -> Bool {
        let spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
        for i in 0..<seconds {
            if granted() { print("\r   ✓ Granted.                          "); return true }
            print("\r   \(spinner[i % spinner.count]) Waiting for you to switch it on… (Ctrl-C to quit)", terminator: "")
            fflush(stdout)
            Thread.sleep(forTimeInterval: 1)
        }
        print("")
        return granted()
    }

    static func ask(_ question: String) -> Bool {
        print("\(question) [Y/n] ", terminator: "")
        fflush(stdout)
        guard let answer = readLine() else { print(""); return false } // no keyboard (e.g. run by a script)
        return answer.isEmpty || answer.lowercased().hasPrefix("y")
    }

    // MARK: - The walkthrough

    static func run() async {
        let app = hostApp()
        let appName = app?.name ?? "the app you're running this in"
        print("""

        Muriflora setup
        ───────────────────
        macOS grants these permissions to \(appName), the app this command is running in.
        If you switch apps later (say from Claude to Terminal), run setup again there.

        """)

        var allGood = true

        // 1. Accessibility
        print("1. Accessibility: read participant names from Zoom's window")
        if accessibility {
            print("   ✓ Already on.\n")
        } else {
            print("""
               Opening System Settings › Privacy & Security › Accessibility.
               Switch on “\(appName)”. If it isn't listed, click +, press ⌘⇧G and paste:
                 \(app?.path ?? "(the app's path)")
            """)
            _ = ZoomReader.isTrusted(prompt: true) // adds the app to the list
            openSettings("Privacy_Accessibility")
            if !wait(180, until: { accessibility }) {
                allGood = false
                print("   ✗ Still off. Run `muriflora-cli setup` again when you're ready.")
            }
            print("")
        }

        // 2. Screen & System Audio Recording
        print("2. Screen & System Audio Recording: capture Zoom's audio (no video is recorded)")
        if screenRecording {
            print("   ✓ Already on.\n")
        } else {
            print("""
               Opening System Settings › Privacy & Security › Screen & System Audio Recording.
               Switch on “\(appName)”. macOS may ask you to quit and reopen it: choose “Later”,
               then quit and reopen \(appName) when setup finishes.
            """)
            _ = CGRequestScreenCaptureAccess() // adds the app to the list
            openSettings("Privacy_ScreenCapture")
            if !wait(120, until: { screenRecording }) {
                allGood = false
                print("""
                   … Not detected yet. This one often only takes effect after \(appName) restarts:
                   quit \(appName) (⌘Q), reopen it, and run `muriflora-cli setup` again.
                """)
            }
            print("")
        }

        // 3. Microphone
        print("3. Microphone: record your side of the call")
        switch microphone {
        case .authorized:
            print("   ✓ Already on.\n")
        case .notDetermined:
            print("   macOS will ask now. Click Allow.")
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if ok { print("   ✓ Granted.\n") } else { allGood = false; print("   ✗ Not allowed.\n") }
        default:
            print("   Opening System Settings › Privacy & Security › Microphone. Switch on “\(appName)”.")
            openSettings("Privacy_Microphone")
            if !wait(120, until: { microphone == .authorized }) {
                allGood = false
                print("   ✗ Still off. Quit and reopen \(appName), then run setup again.")
            }
            print("")
        }

        // 4. Apple's speech model
        print("4. Apple's on-device English speech model (one-time download from Apple)")
        let status = await Transcriber.modelStatus()
        if status == .installed {
            print("   ✓ Installed.\n")
        } else if ask("   Download it now?") {
            do {
                try await Transcriber.ensureModel(install: true)
                print("   ✓ Installed.\n")
            } catch {
                allGood = false
                print("   ✗ \(error.localizedDescription)\n")
            }
        } else {
            allGood = false
            print("   Skipped. `muriflora-cli record --install-model` downloads it later.\n")
        }

        // 5. Claude, for notes
        print("5. Claude Code, for meeting notes")
        if let claude = Summarizer.claudePath() {
            print("   ✓ Found \(claude)\n")
        } else {
            print("   ✗ `claude` not found. Transcripts still work; notes need Claude Code installed.\n")
        }

        // 6. Who you are in Zoom
        print("6. Your name in Zoom")
        print("   Your mic is labelled “\(Identity.myName(in: []))”. Set MURIFLORA_MY_NAME if Zoom shows you differently.\n")

        print(allGood
              ? "All set. Join a Zoom meeting and run:  muriflora-cli watch   (or  muriflora-cli record)"
              : "Some steps still need attention: run `muriflora-cli setup` again after fixing them.")
    }
}

/// Who "me" is. This Zoom version doesn't tag your own tile with "(me)", so fall back to
/// MURIFLORA_MY_NAME, then your Mac account's full name when it matches someone in the call.
enum Identity {
    static func myName(in participants: [String], zoomSays: String? = nil) -> String {
        if let zoomSays { return zoomSays }
        if let env = ProcessInfo.processInfo.environment["MURIFLORA_MY_NAME"], !env.isEmpty { return env }
        let full = NSFullUserName()
        if participants.isEmpty { return full.isEmpty ? "Me" : full }
        return participants.first { $0.caseInsensitiveCompare(full) == .orderedSame } ?? (full.isEmpty ? "Me" : full)
    }
}
