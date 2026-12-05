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

    /// Without headphones your mic also hears everyone else. Zoom never plays your own voice back to you, so a
    /// mic word that Zoom's audio has too, at the same moment, is the room echo of someone else: drop it.
    static func dropEcho(me: [Word], them: [Word]) -> [Word] {
        guard !them.isEmpty else { return me }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var byText: [String: [Double]] = [:]
        for w in them { let n = norm(w.text); if !n.isEmpty { byText[n, default: []].append(w.start) } }
        let echo = me.map { w -> Bool in
            let n = norm(w.text)
            guard !n.isEmpty, let starts = byText[n] else { return false }
            // the mic hears it a moment after Zoom's audio has it (measured: within ±0.3 s)
            return starts.contains { w.start - $0 > -0.7 && w.start - $0 < 1.5 }
        }
        // A scrap of one or two words the two recognizers heard differently ("cues" / "keys"), sitting inside echo,
        // is echo too. Your own short replies ("Okay. Got it.") are longer runs, or have no echo around them.
        var drop = echo
        var i = 0
        while i < me.count {
            guard !echo[i] else { i += 1; continue }
            var j = i
            while j + 1 < me.count, !echo[j + 1], me[j + 1].start - me[j].end < 0.8 { j += 1 }
            if j - i + 1 <= 2 {
                let near = me.indices.filter { ($0 < i || $0 > j) && abs(me[$0].start - me[i].start) <= 2 }
                if !near.isEmpty, Double(near.filter { echo[$0] }.count) / Double(near.count) >= 0.8 {
                    for k in i...j { drop[k] = true }
                }
            }
            i = j + 1
        }
        return me.indices.filter { !drop[$0] }.map { me[$0] }
    }

    func merge(me: [Word], them: [Word]) -> [Line] {
        let me = Merger.dropEcho(me: me, them: them)
        let mine = myName
        let tagged = me.map { (word: $0, speaker: mine) }
            + them.map { (word: $0, speaker: speaker(at: ($0.start + $0.end) / 2)) }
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
