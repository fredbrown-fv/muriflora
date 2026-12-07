import Foundation
import MurifloraKit

/// One line of the speaker timeline: what Zoom showed at `t` seconds into the recording.
struct TimelineEntry: Codable {
    var t: Double
    var reading: ZoomReading
}

struct Line {
    var speaker: String
    var start: Double
    var text: String
    var end: Double = 0
}

/// Puts names on words: your mic is you; Zoom's audio gets whoever Zoom marked as talking.
struct Merger {
    var timeline: [TimelineEntry]
    /// Zoom moves its active-speaker mark a little after someone starts talking (Nook measured ~1.2 s).
    var lag: Double = 1.0
    /// How long a speaker mark still counts after Zoom stops showing one.
    var hold: Double = 4

    var myName: String {
        Identity.myName(in: timeline.last?.reading.participants ?? [],
                        zoomSays: timeline.lazy.compactMap { $0.reading.me }.first)
    }

    func speaker(at t: Double) -> String {
        let probe = t + lag
        // the latest reading at or before the probe time that marks someone talking, within `hold`
        if let i = timeline.lastIndex(where: { $0.t <= probe }) {
            for entry in timeline[...i].reversed() {
                if probe - entry.t > hold { break }
                if let who = entry.reading.speaking.first(where: { $0 != myName }) { return who }
            }
            // Zoom marks no one with only two people in the call: then "them" is the one other person.
            let others = timeline[i].reading.participants.filter { $0 != myName }
            if others.count == 1 { return others[0] }
        }
        return "Unknown speaker"
    }

    /// Who said each of Zoom's words. Words are grouped into phrases (split at sentence ends and pauses), and each
    /// phrase goes to whoever Zoom marked for most of it. People rarely hand over mid-phrase, and Zoom's mark moves
    /// up to a second or so late: naming word by word cut sentences in two at the wrong word.
    func speakers(_ words: [Word]) -> [String] {
        guard !words.isEmpty else { return [] }
        var phrases: [Range<Int>] = []
        var start = 0
        for i in 1..<max(1, words.count) {
            let prev = words[i - 1].text.trimmingCharacters(in: .whitespaces)
            let gap = words[i].start - words[i - 1].end
            let longPhrase = words[i].start - words[start].start > 5
            if gap >= 0.3 || prev.last.map({ ".?!".contains($0) }) == true || (longPhrase && prev.last == ",") {
                phrases.append(start..<i); start = i
            }
        }
        phrases.append(start..<words.count)
        var out: [String] = []
        for r in phrases {
            var votes: [String: Double] = [:]
            for w in words[r] { votes[speaker(at: (w.start + w.end) / 2), default: 0] += max(0.1, w.end - w.start) }
            let known = votes.filter { $0.key != "Unknown speaker" }
            let who = (known.isEmpty ? votes : known).max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }!.key
            out += Array(repeating: who, count: r.count)
        }
        return out
    }

    /// Two recognizers hearing the same sound often write it a little differently ("continue" / "continuing",
    /// "docket" / "dockets"): close enough counts.
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = Array(a), y = Array(b)
        guard min(x.count, y.count) >= 4 else { return false }
        let common = zip(x, y).prefix { $0 == $1 }.count
        if common >= 5 || Double(common) >= 0.8 * Double(min(x.count, y.count)) { return true }
        guard abs(x.count - y.count) <= 1 else { return false }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[y.count] <= 1
    }

    /// Without headphones your mic also hears everyone else. Zoom never plays your own voice back to you, so a
    /// mic word that Zoom's audio has too, at the same moment, is the room echo of someone else: drop it.
    static func dropEcho(me: [Word], them: [Word]) -> [Word] {
        let mask = echoMask(me: me, them: them)
        return me.indices.filter { !mask[$0] }.map { me[$0] }
    }

    /// Which mic words are echo (see dropEcho).
    static func echoMask(me: [Word], them: [Word]) -> [Bool] {
        guard !them.isEmpty else { return me.map { _ in false } }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let theirs = them.map { (n: norm($0.text), start: $0.start) }.filter { !$0.n.isEmpty }
        let echo = me.map { w -> Bool in
            let n = norm(w.text)
            guard !n.isEmpty else { return false }
            // the mic hears it a moment after Zoom's audio has it (measured: within ±0.3 s)
            return theirs.contains { w.start - $0.start > -0.7 && w.start - $0.start < 1.5 && similar(n, $0.n) }
        }
        var drop = echo
        // A short burst that is mostly echo is echo throughout: the words the mic heard differently go with it.
        // Your own short replies ("Okay. Got it.") have no echo in them, or come between someone else's words.
        var i = 0
        while i < me.count {
            var j = i
            while j + 1 < me.count, me[j + 1].start - me[j].end < 0.8 { j += 1 }
            let n = j - i + 1, echoed = (i...j).filter { echo[$0] }.count
            if n <= 8, Double(echoed) / Double(n) >= 0.5 { for k in i...j { drop[k] = true } }
            i = j + 1
        }
        // A scrap of one or two words the two recognizers heard differently ("cues" / "keys"), sitting inside echo,
        // is echo too.
        i = 0
        while i < me.count {
            guard !drop[i] else { i += 1; continue }
            var j = i
            while j + 1 < me.count, !drop[j + 1], me[j + 1].start - me[j].end < 0.8 { j += 1 }
            if j - i + 1 <= 2 {
                let near = me.indices.filter { ($0 < i || $0 > j) && abs(me[$0].start - me[i].start) <= 2 }
                if !near.isEmpty, Double(near.filter { drop[$0] }.count) / Double(near.count) >= 0.8 {
                    for k in i...j { drop[k] = true }
                }
            }
            i = j + 1
        }
        return drop
    }

    func merge(me: [Word], them: [Word]) -> [Line] {
        let me = Merger.dropEcho(me: me, them: them)
        let mine = myName
        let tagged = me.map { (word: $0, speaker: mine) } + Array(zip(them, speakers(them))).map { (word: $0.0, speaker: $0.1) }
        var lines: [Line] = []
        var lastEnd = -Double.infinity
        for (word, who) in tagged.sorted(by: { $0.word.start < $1.word.start }) {
            if var last = lines.last, last.speaker == who,
               Paragraphs.continues(text: last.text.trimmingCharacters(in: .whitespaces), from: last.start, to: lastEnd,
                                    start: word.start, end: word.end) {
                last.text += word.text
                last.end = word.end
                lines[lines.count - 1] = last
            } else {
                lines.append(Line(speaker: who, start: word.start, text: word.text, end: word.end))
            }
            lastEnd = word.end
        }
        return lines.map { Line(speaker: $0.speaker, start: $0.start,
                                text: $0.text.trimmingCharacters(in: .whitespaces), end: $0.end) }
    }

    static func markdown(_ lines: [Line], title: String) -> String {
        var out = "# \(title)\n\n"
        for line in lines {
            let s = Int(line.start)
            let stamp = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            out += "**[\(stamp)] \(line.speaker):** \(line.text)\n\n"
        }
        return out
    }
}
