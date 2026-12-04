// Copied from ~/Documents/code/nudge (NudgeKit/Sounds.swift).
import AVFoundation

/// The built-in alert sounds. All are synthesized in code, so there are no audio files to ship.
public enum Sound: String, CaseIterable, Identifiable {
    case none
    case microwave, risingChirp, question, elevatorDing, doorbell, ticks
    case flightAttendant, cabinCall, sonar
    case alienZap, laser, coin, powerUp

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .none: "None (phrase only, or flash only)"
        case .microwave: "Microwave"
        case .risingChirp: "Rising chirp"
        case .question: "Question (low–high)"
        case .elevatorDing: "Elevator ding"
        case .doorbell: "Doorbell"
        case .ticks: "Soft ticks"
        case .flightAttendant: "Flight attendant bing"
        case .cabinCall: "Cabin chime (bing–bong)"
        case .sonar: "Sonar ping"
        case .alienZap: "Alien zap"
        case .laser: "Laser pew-pew"
        case .coin: "Arcade coin"
        case .powerUp: "Power-up"
        }
    }

    var pattern: [Tone] {
        switch self {
        case .none:
            []
        case .microwave:
            [Tone(2_000, 0.22), .rest(0.12), Tone(2_000, 0.22), .rest(0.12), Tone(2_000, 0.22), .rest(1.2)]
        case .risingChirp:
            [Tone(1_600, 0.09), .rest(0.04), Tone(2_600, 0.16), .rest(0.18),
             Tone(1_600, 0.09), .rest(0.04), Tone(2_600, 0.16), .rest(1.2)]
        case .question:
            [Tone(587, 0.14, .soft), .rest(0.05), Tone(880, 0.24, .soft), .rest(0.8)]
        case .elevatorDing:
            [Tone(1_175, 1.4, .bell), .rest(0.4)]
        case .doorbell:
            [Tone(659, 0.7, .bell), Tone(523, 1.2, .bell), .rest(0.4)]
        case .ticks:
            [Tone(1_500, 0.04, .soft), .rest(0.1), Tone(1_500, 0.04, .soft), .rest(0.1),
             Tone(1_500, 0.04, .soft), .rest(1.0)]
        case .flightAttendant:
            [Tone(1_245, 1.8, .chime), .rest(0.3)]
        case .cabinCall:
            [Tone(1_245, 0.9, .chime), Tone(988, 1.6, .chime), .rest(0.3)]
        case .sonar:
            [Tone(1_050, 1.2, .chime), Tone(1_050, 0.8, .chime, gain: 0.25), .rest(0.6)]
        case .alienZap:
            [Tone(1_900, 0.38, .square, to: 180, wobble: 38), .rest(0.08),
             Tone(1_900, 0.38, .square, to: 180, wobble: 38), .rest(0.9)]
        case .laser:
            [Tone(2_400, 0.13, .soft, to: 380), .rest(0.06), Tone(2_400, 0.13, .soft, to: 380), .rest(0.06),
             Tone(2_400, 0.13, .soft, to: 380), .rest(0.9)]
        case .coin:
            [Tone(988, 0.08, .square), Tone(1_319, 0.5, .square, decays: true), .rest(0.7)]
        case .powerUp:
            [Tone(523, 0.07, .square), Tone(659, 0.07, .square), Tone(784, 0.07, .square),
             Tone(1_047, 0.07, .square), Tone(1_319, 0.07, .square), Tone(1_568, 0.35, .square, decays: true), .rest(0.7)]
        }
    }

    /// How long one play of the sound lasts.
    var duration: TimeInterval { pattern.reduce(0) { $0 + $1.duration } }
}

struct Tone {
    enum Voice {
        /// Fundamental + 3rd harmonic: the buzzy piezo-speaker sound of an appliance.
        case buzzer
        /// Plain sine: a softer electronic beep.
        case soft
        /// Struck bell: quick attack, long exponential decay, a few overtones.
        case bell
        /// Airplane-cabin chime: nearly pure, gentle decay.
        case chime
        /// 8-bit square wave, for arcade sounds.
        case square
    }

    let frequency: Double        // 0 = silence
    let duration: TimeInterval
    let voice: Voice
    let endFrequency: Double?    // glide to this frequency (exponentially) over the tone
    let wobble: Double           // vibrato rate in Hz, 0 = none
    let decays: Bool             // fade out over the tone instead of holding steady
    let gain: Double

    init(_ frequency: Double, _ duration: TimeInterval, _ voice: Voice = .buzzer,
         to endFrequency: Double? = nil, wobble: Double = 0, decays: Bool = false, gain: Double = 1) {
        self.frequency = frequency
        self.duration = duration
        self.voice = voice
        self.endFrequency = endFrequency
        self.wobble = wobble
        self.decays = decays
        self.gain = gain
    }

    static func rest(_ duration: TimeInterval) -> Tone { Tone(0, duration) }
}

/// Plays one `Sound` a given number of times at a given volume.
@MainActor
final class SoundPlayer {
    private var players: [Sound: AVAudioPlayer] = [:]
    private var current: AVAudioPlayer?

    /// `volume` is the 0…1 slider value; it's squared so the quiet end of the slider is usable.
    func play(_ sound: Sound, times: Int, volume: Double) {
        stop()
        guard sound != .none, volume > 0 else { return }
        if players[sound] == nil { players[sound] = try? AVAudioPlayer(data: Self.wav(for: sound.pattern)) }
        guard let player = players[sound] else { return }
        player.volume = Float(volume * volume)
        player.numberOfLoops = max(0, times - 1)
        player.currentTime = 0
        player.play()
        current = player
    }

    func stop() {
        current?.stop()
        current = nil
    }

    static func wav(for pattern: [Tone]) -> Data {
        let rate = 44_100.0
        var samples: [Int16] = []
        for tone in pattern {
            let n = Int(tone.duration * rate)
            guard tone.frequency > 0 else {
                samples += repeatElement(0, count: n)
                continue
            }
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                let progress = Double(i) / Double(n)
                var f = tone.frequency
                if let end = tone.endFrequency { f *= pow(end / tone.frequency, progress) }
                if tone.wobble > 0 { f *= 1 + 0.18 * sin(2 * .pi * tone.wobble * t) }
                phase += 2 * .pi * f / rate

                let edges = min(1, Double(i) / 200, Double(n - i) / 200)
                var value: Double
                switch tone.voice {
                case .buzzer:
                    value = (sin(phase) + 0.3 * sin(3 * phase)) / 1.3 * edges
                case .soft:
                    value = sin(phase) * min(1, Double(i) / 300, Double(n - i) / 300)
                case .bell:
                    let partials = 0.7 * sin(phase) + 0.2 * sin(2 * phase) * exp(-3 * t)
                        + 0.1 * sin(3.01 * phase) * exp(-6 * t)
                    value = partials * min(1, Double(i) / 120) * exp(-4 * t / tone.duration) * min(1, Double(n - i) / 300)
                case .chime:
                    let partials = 0.85 * sin(phase) + 0.15 * sin(2 * phase) * exp(-4 * t)
                    value = partials * min(1, Double(i) / 150) * exp(-2.6 * t / tone.duration) * min(1, Double(n - i) / 300)
                case .square:
                    value = (sin(phase) >= 0 ? 1 : -1) * 0.38 * edges
                }
                if tone.decays { value *= 1 - progress }
                samples.append(Int16(value * tone.gain * 0.5 * Double(Int16.max)))
            }
        }

        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(byteCount)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

/// Speaks alert phrases, e.g. "Weekly standup is starting".
@MainActor
final class Speaker {
    private let synthesizer = AVSpeechSynthesizer()

    /// English voices installed on this Mac, including the novelty ones (Zarvox, Bubbles, Bad News…).
    static let voices: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices()
        .filter { $0.language.hasPrefix("en") }
        .sorted { ($0.name, $0.language) < ($1.name, $1.language) }

    func say(_ text: String, voiceID: String, volume: Double) {
        stop()
        guard volume > 0, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voiceID.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: voiceID)
        utterance.volume = Float(volume * volume)   // same curve as sounds, so the quiet end is usable
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }
}
