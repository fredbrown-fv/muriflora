import AVFoundation
import Foundation
import MurifloraKit

// MARK: - test meetings
//
// A test meeting is a folder like a recorded one (me.caf, them.caf, timeline.jsonl) plus truth.json: who really
// said what, when. `scenario` makes one from a script with macOS voices; `simulate` plays a meeting folder through
// live transcription as if it were happening; `score` compares the result with truth.json.

struct TruthLine: Codable {
    var speaker: String
    var start: Double
    var end: Double
    var text: String
}

struct Truth: Codable {
    var me: String
    var lines: [TruthLine]
}

/// A script: "voice NAME = VOICE" and "me NAME" lines, then "GAP | NAME | TEXT" lines (GAP: seconds after the last
/// line ended; negative overlaps it). "join NAME" before a line has NAME join the call just then.
struct Script {
    var me = "Sam Rivera"
    var voices: [String: String] = [:]
    var lines: [(gap: Double, who: String, text: String, joins: Bool)] = []

    init(_ text: String) {
        var joinNext: Set<String> = []
        for raw in text.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            if l.hasPrefix("voice "), let eq = l.firstIndex(of: "=") {
                voices[l.dropFirst(6)[..<eq].trimmingCharacters(in: .whitespaces)] = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            } else if l.hasPrefix("me ") {
                me = String(l.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if l.hasPrefix("join ") {
                joinNext.insert(String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            } else {
                let parts = l.split(separator: "|", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 3, let gap = Double(parts[0]) else { continue }
                lines.append((gap, parts[1], parts[2], joinNext.contains(parts[1])))
                joinNext.remove(parts[1])
            }
        }
    }
}

enum Sim {
    static let rate = 48_000.0

    static func readMono(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: src)
        if f.processingFormat.sampleRate == rate, f.processingFormat.channelCount == 1 {
            return Array(UnsafeBufferPointer(start: src.floatChannelData![0], count: Int(src.frameLength)))
        }
        let conv = AVAudioConverter(from: f.processingFormat, to: fmt)!
        let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Double(src.frameLength) * rate / f.processingFormat.sampleRate) + 4096)!
        var given = false
        _ = conv.convert(to: out, error: nil) { _, st in
            if given { st.pointee = .endOfStream; return nil }
            given = true; st.pointee = .haveData; return src
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    static func writeMono(_ samples: [Float], to url: URL) throws {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let f = try AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try f.write(from: b)
    }

    /// A few seconds of `url` from `from`, as a temporary file.
    static func clip(_ url: URL, from: Double, seconds: Double) throws -> URL {
        let all = try readMono(url)
        let a = min(all.count, Int(from * rate)), b = min(all.count, a + Int(seconds * rate))
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("mf-clip-\(getpid())-\(Int(from)).caf")
        try writeMono(Array(all[a..<b]), to: out)
        return out
    }

    /// Deterministic random numbers, so a scenario comes out the same every time.
    struct Rand { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

    /// Builds a test meeting in `dir` from a script. Your mic (me.caf) gets your lines plus a quieter, delayed,
    /// muffled copy of everyone else, as when Zoom plays through speakers instead of headphones.
    static func scenario(script: Script, dir: URL, echo: Float, seed: UInt64) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent("voices")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        var rand = Rand(s: seed)
        var t = 1.5
        var truth: [TruthLine] = []
        var clips: [(who: String, at: Int, samples: [Float])] = []
        var joinAt: [String: Double] = [:]
        for (i, l) in script.lines.enumerated() {
            let url = tmp.appendingPathComponent("\(i).aiff")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = ["-v", script.voices[l.who] ?? "Samantha", "-o", url.path, l.text]
            try p.run(); p.waitUntilExit()
            var s = try readMono(url)
            // trim say's leading and trailing silence, so start/end are when the voice is heard
            let loud = s.indices.filter { abs(s[$0]) > 0.01 }
            if let a = loud.first, let b = loud.last { s = Array(s[a...b]) }
            let start = max(0, (truth.last?.end ?? t) + l.gap)
            let end = start + Double(s.count) / rate
            if l.joins { joinAt[l.who] = start - 4 }
            truth.append(TruthLine(speaker: l.who, start: start, end: end, text: l.text))
            clips.append((l.who, Int(start * rate), s))
            t = end
        }
        let total = Int(((truth.map(\.end).max() ?? 0) + 3) * rate)
        var them = [Float](repeating: 0, count: total), me = [Float](repeating: 0, count: total)
        for c in clips {
            if c.who == script.me {
                for (k, v) in c.samples.enumerated() where c.at + k < total { me[c.at + k] += v }
            } else {
                for (k, v) in c.samples.enumerated() where c.at + k < total { them[c.at + k] += v }
            }
        }
        // the room: speakers → mic, 120 ms late, muffled, with a weaker reflection
        var lp: Float = 0
        let d1 = Int(0.12 * rate), d2 = Int(0.29 * rate)
        for k in 0..<total {
            lp = 0.55 * lp + 0.45 * them[k]
            if k + d1 < total { me[k + d1] += echo * lp }
            if k + d2 < total { me[k + d2] += echo * 0.35 * lp }
            me[k] += Float(rand.next() - 0.5) * 0.002
        }
        try writeMono(them, to: dir.appendingPathComponent("them.caf"))
        try writeMono(me, to: dir.appendingPathComponent("me.caf"))
        try? fm.removeItem(at: tmp)

        // Zoom's green edge: checked every ~0.58 s, it lands on someone 0.2–1.0 s after they start and stays a
        // moment after they stop. With two talking, it's on whoever started last.
        let everyone = [script.me] + Array(Set(truth.map(\.speaker)).subtracting([script.me])).sorted()
        let delays = truth.map { _ in 0.2 + 0.8 * rand.next() }
        var timeline = ""
        let enc = JSONEncoder()
        var p = 0.3
        while p < Double(total) / rate {
            let here = everyone.filter { (joinAt[$0] ?? 0) <= p }
            let on = truth.indices.filter { truth[$0].start + delays[$0] <= p && p <= truth[$0].end + 0.6 }
            let speaking = on.max { truth[$0].start < truth[$1].start }.map { [truth[$0].speaker] } ?? []
            let e = TimelineEntry(t: p, reading: ZoomReading(participants: here, speaking: speaking, me: script.me, source: "green edge"))
            timeline += String(data: try enc.encode(e), encoding: .utf8)! + "\n"
            p += 0.55 + 0.06 * rand.next()
        }
        try timeline.write(to: dir.appendingPathComponent("timeline.jsonl"), atomically: true, encoding: .utf8)
        try enc.encode(Truth(me: script.me, lines: truth)).write(to: dir.appendingPathComponent("truth.json"))
        print("✓ \(truth.count) lines, \(Int(Double(total) / rate)) s → \(dir.path)")
    }

    /// Plays a meeting folder's audio through live transcription, as the recorder would during the call, and writes
    /// the result to `out`/events.jsonl. Time runs on the audio, so `speed` doesn't change the outcome much.
    static func simulate(dir: URL, out: URL, segment: Int, from: Double, seconds: Double?, speed: Double) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: out)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let offset = Segments.load(dir).pieces.first { $0.n == segment }?.offset ?? 0
        let meAll = try readMono(dir.appendingPathComponent(Segments.file("me", segment)))
        let themAll = try readMono(dir.appendingPathComponent(Segments.file("them", segment)))
        let a = Int(from * rate)
        let n = min(meAll.count, themAll.count) - a
        let count = seconds.map { min(n, Int($0 * rate)) } ?? n
        let timeline = ((try? String(contentsOf: dir.appendingPathComponent("timeline.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSONDecoder().decode(TimelineEntry.self, from: Data($0.utf8)) }
        let shift = offset + from

        final class Clock: @unchecked Sendable {
            private let lock = NSLock(); private var t = 0.0
            func set(_ v: Double) { lock.lock(); t = v; lock.unlock() }
            var now: Date { lock.lock(); defer { lock.unlock() }; return Date(timeIntervalSinceReferenceDate: t) }
        }
        let clock = Clock()
        clock.set(shift)
        let log = try EventLog(url: out.appendingPathComponent("events.jsonl"))
        let lines = LiveLines(log: log, clock: { clock.now })
        let move: ([Word]) -> [Word] = { $0.map { Word(text: $0.text, start: $0.start + shift, end: $0.end + shift) } }
        let me = try await LiveTranscriber.start(track: "me", onWords: { lines.words(move($0), track: "me") },
                                                 onPartial: { lines.partial(move($0), track: "me") })
        let them = try await LiveTranscriber.start(track: "them", onWords: { lines.words(move($0), track: "them") },
                                                   onPartial: { lines.partial(move($0), track: "them") },
                                                   onFinalized: { lines.finalized(track: "them", through: $0 + shift) })
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let chunk = Int(rate / 10)
        var k = 0, ti = 0
        let t0 = Date()
        while k < count {
            let len = min(chunk, count - k)
            for (track, all) in [(me, meAll), (them, themAll)] {
                let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(len))!
                b.frameLength = AVAudioFrameCount(len)
                all.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + a + k, count: len) }
                track.feed(b)
            }
            k += len
            let now = shift + Double(k) / rate
            clock.set(now)
            lines.fed(track: "them", through: now)
            while ti < timeline.count, timeline[ti].t <= now {
                if timeline[ti].t >= shift - 5 { lines.addTimeline(timeline[ti]) }
                ti += 1
            }
            lines.flushMine()
            try? await Task.sleep(for: .milliseconds(Int(100 / speed)))
            if k % (chunk * 600) < chunk {
                print(String(format: "  %.0f of %.0f s (%.0f s)", Double(k) / rate, Double(count) / rate, Date().timeIntervalSince(t0)))
            }
        }
        // a few seconds of quiet, as after the meeting's last word, then finish
        for _ in 0..<30 {
            clock.set(clock.now.timeIntervalSinceReferenceDate + 0.1)
            lines.flushMine()
            try? await Task.sleep(for: .milliseconds(Int(100 / speed)))
        }
        _ = await me.finish(); _ = await them.finish()
        lines.flushMine(all: true)
        log.close()
    }
}

// MARK: - scoring

enum Score {
    static func norm(_ s: Substring) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
    /// The engine writes numbers as digits ("2nd", "12"): count those as the words they stand for.
    static let spelled: [String: String] = {
        let n = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                 "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        var m: [String: String] = ["1st": "first", "2nd": "second", "3rd": "third", "4th": "fourth", "5th": "fifth"]
        for (i, w) in n.enumerated() { m[String(i)] = w }
        return m
    }()
    static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: \.isWhitespace).map(norm).filter { !$0.isEmpty }.map { spelled[$0] ?? $0 }
    }

    struct Spoken { var who: String; var t: Double; var word: String }

    /// Words of each line, spread evenly over the line's time.
    static func spread(_ lines: [(who: String, start: Double, end: Double, text: String)]) -> [Spoken] {
        var out: [Spoken] = []
        for l in lines {
            let ws = tokens(l.text)
            for (i, w) in ws.enumerated() {
                out.append(Spoken(who: l.who, t: l.start + (l.end - l.start) * (Double(i) + 0.5) / Double(max(1, ws.count)), word: w))
            }
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Lines in your name whose words Zoom's track has too, at the same time: echo that got through.
    /// With the script at hand, a line you really said (much the same words, then) isn't one.
    static func echoDuplicates(_ lines: [(who: String, start: Double, end: Double, text: String)], me: String,
                               truth: [TruthLine]? = nil) -> [(mine: String, theirs: String, who: String, t: Double)] {
        var out: [(String, String, String, Double)] = []
        for m in lines where m.who == me {
            let mw = tokens(m.text)
            guard mw.count >= 2 else { continue }
            if let truth, truth.contains(where: { t in
                t.speaker == me && t.start < m.end + 3 && t.end > m.start - 3
                    && Double(mw.filter(Set(tokens(t.text)).contains).count) / Double(mw.count) >= 0.6
            }) { continue }
            for o in lines where o.who != me && o.start < m.end + 3 && o.end > m.start - 3 {
                let ow = Set(tokens(o.text))
                let shared = mw.filter(ow.contains).count
                if Double(shared) / Double(mw.count) >= 0.6 { out.append((m.text, o.text, o.who, m.start)); break }
            }
        }
        return out
    }

    static func run(dir: URL, events: URL) {
        let speech = Session.readEvents(events).filter { $0.kind == .speech }
        // the log keeps rewriting a paragraph under one id: the last write is the line
        var byID: [String: Entry] = [:]; var order: [String] = []
        for e in speech { if byID[e.id] == nil { order.append(e.id) }; byID[e.id] = e }
        let lines = order.compactMap { byID[$0] }.map { (who: $0.who ?? "?", start: $0.t, end: $0.end ?? $0.t, text: $0.text ?? "") }
            .sorted { $0.start < $1.start }
        let truth = (try? Data(contentsOf: dir.appendingPathComponent("truth.json"))).flatMap { try? JSONDecoder().decode(Truth.self, from: $0) }
        let timeline = ((try? String(contentsOf: dir.appendingPathComponent("timeline.jsonl"), encoding: .utf8)) ?? "")
            .split(separator: "\n").prefix(50).compactMap { try? JSONDecoder().decode(TimelineEntry.self, from: Data($0.utf8)) }
        let me = truth?.me ?? Merger(timeline: timeline).myName
        let dupes = echoDuplicates(lines, me: me, truth: truth?.lines)
        print("lines: \(lines.count)")
        print("echo duplicates (your name on someone else's words): \(dupes.count)")
        for d in dupes.prefix(8) { print(String(format: "  %6.1f  %@: “%@”  ←  %@", d.t, me, String(d.mine.prefix(60)), d.who)) }
        guard let truth else { return }

        // align recognized words with the script's words (edit distance), then check names on the words that match
        let got = spread(lines), want = spread(truth.lines.map { ($0.speaker, $0.start, $0.end, $0.text) })
        let n = got.count, m = want.count
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }; for j in 0...m { d[0][j] = j }
        for i in stride(from: 1, through: n, by: 1) {
            for j in stride(from: 1, through: m, by: 1) {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (got[i - 1].word == want[j - 1].word ? 0 : 1))
            }
        }
        var i = n, j = m, matched = 0, right = 0
        var wrong: [(Spoken, String)] = [], misheard: [(String, String)] = []
        while i > 0 || j > 0 {
            if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + (got[i - 1].word == want[j - 1].word ? 0 : 1) {
                if got[i - 1].word == want[j - 1].word {
                    matched += 1
                    if got[i - 1].who == want[j - 1].who { right += 1 } else { wrong.append((got[i - 1], want[j - 1].who)) }
                } else { misheard.append((want[j - 1].word, got[i - 1].word)) }
                i -= 1; j -= 1
            } else if i > 0, d[i][j] == d[i - 1][j] + 1 { i -= 1 } else { j -= 1 }
        }
        let turns = zip(truth.lines, truth.lines.dropFirst()).filter { $0.0.speaker != $0.1.speaker }.count + 1
        var outTurns = 1
        for (x, y) in zip(lines, lines.dropFirst()) where x.who != y.who { outTurns += 1 }
        print(String(format: "word error rate: %.1f%%  (%d words in the script)", 100 * Double(d[n][m]) / Double(max(1, m)), m))
        print(String(format: "right name: %.1f%% of %d recognized words", 100 * Double(right) / Double(max(1, matched)), matched))
        print("speaker turns: \(outTurns) in the transcript, \(turns) in the script")
        if !wrong.isEmpty {
            print("wrong names (said by → written as):")
            var runs: [(t: Double, words: [String], truth: String, got: String)] = []
            for (w, truthWho) in wrong.reversed() {
                if let last = runs.last, last.truth == truthWho, last.got == w.who, w.t - last.t < 3 {
                    runs[runs.count - 1].words.append(w.word); runs[runs.count - 1].t = w.t
                } else { runs.append((w.t, [w.word], truthWho, w.who)) }
            }
            for r in runs.prefix(12) { print(String(format: "  %6.1f  %@ → %@: %@", r.t, r.truth, r.got, r.words.joined(separator: " "))) }
        }
        if !misheard.isEmpty {
            print("misheard (said → written): " + misheard.reversed().prefix(20).map { "\($0.0)→\($0.1)" }.joined(separator: ", "))
        }
    }
}
