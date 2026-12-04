// Copied from ~/Documents/code/nudge (NudgeKit/Alarm.swift).
import Combine
import Foundation

/// The user-adjustable settings for one alarm, saved in UserDefaults under `key`.
///
/// The schedule is built so an alarm nobody is around to hear fades out on its own: a short burst,
/// sparse repeats, then silence (the app shows "missed" instead).
@MainActor
public final class AlarmProfile: ObservableObject, Identifiable {
    public struct Defaults {
        public var sound: Sound
        public var volume: Double
        /// Times the sound plays back-to-back when the alarm first goes off.
        public var burstPlays: Int
        /// After the burst, one play this often. 0 = don't repeat.
        public var repeatEvery: TimeInterval
        /// Stop making sound this long after the alarm went off.
        public var silenceAfter: TimeInterval
        /// Spoken after the sound when "Say a phrase" is on. `{token}`s are filled in per alert.
        public var phrase: String

        public init(sound: Sound, volume: Double = 0.7, burstPlays: Int, repeatEvery: TimeInterval,
                    silenceAfter: TimeInterval, phrase: String) {
            self.sound = sound
            self.volume = volume
            self.burstPlays = burstPlays
            self.repeatEvery = repeatEvery
            self.silenceAfter = silenceAfter
            self.phrase = phrase
        }
    }

    public let id: String
    public let title: String
    public let detail: String
    public let defaults: Defaults
    /// The `{tokens}` this alarm's phrase can use, with sample values for Preview.
    public let tokens: KeyValuePairs<String, String>

    @Published public var sound: Sound { didSet { save("sound", sound.rawValue) } }
    @Published public var volume: Double { didSet { save("volume", volume) } }
    @Published public var muted: Bool { didSet { save("muted", muted) } }
    @Published public var burstPlays: Int { didSet { save("burstPlays", burstPlays) } }
    @Published public var repeatEvery: TimeInterval { didSet { save("repeatEvery", repeatEvery) } }
    @Published public var silenceAfter: TimeInterval { didSet { save("silenceAfter", silenceAfter) } }
    @Published public var speaks: Bool { didSet { save("speaks", speaks) } }
    @Published public var phrase: String { didSet { save("phrase", phrase) } }
    @Published public var voiceID: String { didSet { save("voice", voiceID) } }
    @Published public var voiceVolume: Double { didSet { save("voiceVolume", voiceVolume) } }
    @Published public var speaksOnRepeats: Bool { didSet { save("speaksOnRepeats", speaksOnRepeats) } }

    /// - Parameters:
    ///   - key: UserDefaults prefix, unique within the app.
    ///   - title: Section heading in Settings, e.g. "Meeting starting".
    ///   - detail: One line under the heading explaining when this alarm goes off.
    ///   - tokens: Placeholders the phrase may use, with a sample value each, e.g. `["meeting": "Weekly standup"]`.
    public init(key: String, title: String, detail: String, tokens: KeyValuePairs<String, String>, defaults: Defaults) {
        self.id = key
        self.title = title
        self.detail = detail
        self.tokens = tokens
        self.defaults = defaults
        let d = UserDefaults.standard
        func value<T>(_ field: String, _ fallback: T) -> T { d.object(forKey: "\(key).\(field)") as? T ?? fallback }
        sound = d.string(forKey: "\(key).sound").flatMap(Sound.init(rawValue:)) ?? defaults.sound
        volume = value("volume", defaults.volume)
        muted = value("muted", false)
        burstPlays = value("burstPlays", defaults.burstPlays)
        repeatEvery = value("repeatEvery", defaults.repeatEvery)
        silenceAfter = value("silenceAfter", defaults.silenceAfter)
        speaks = value("speaks", false)
        phrase = value("phrase", defaults.phrase)
        voiceID = value("voice", "")
        voiceVolume = value("voiceVolume", 0.8)
        speaksOnRepeats = value("speaksOnRepeats", false)
    }

    public func resetToDefaults() {
        sound = defaults.sound
        volume = defaults.volume
        muted = false
        burstPlays = defaults.burstPlays
        repeatEvery = defaults.repeatEvery
        silenceAfter = defaults.silenceAfter
        speaks = false
        phrase = defaults.phrase
        voiceID = ""
        voiceVolume = 0.8
        speaksOnRepeats = false
    }

    /// Volumes to actually play at: 0 when muted.
    var effectiveVolume: Double { muted ? 0 : volume }
    var effectiveVoiceVolume: Double { muted ? 0 : voiceVolume }

    /// The phrase with `{tokens}` filled from `context`, falling back to the sample values.
    func spokenPhrase(_ context: [String: String]) -> String {
        var text = phrase
        for (token, sample) in tokens {
            text = text.replacingOccurrences(of: "{\(token)}", with: context[token] ?? sample)
        }
        return text
    }

    var sampleContext: [String: String] { Dictionary(uniqueKeysWithValues: tokens.map { ($0.key, $0.value) }) }

    private func save(_ field: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: "\(id).\(field)")
    }
}

/// Rings an `AlarmProfile` on its schedule: sound (and optionally a spoken phrase), sparse repeats,
/// then silence. Reads the profile live, so Settings changes apply to an alarm that's already ringing.
@MainActor
public final class Alarm {
    public enum Phase { case sounding, silenced }

    public let profile: AlarmProfile
    private let player = SoundPlayer()
    private let speaker = Speaker()
    private var pendingSpeech: DispatchWorkItem?
    private var ringingSince: Date?
    private var lastPlayed: Date?

    public init(profile: AlarmProfile) { self.profile = profile }

    /// Call on every tick while something is overdue, passing when it became overdue and the values
    /// for the phrase's `{tokens}`. Timing is measured from `start`, so after the Mac wakes from sleep
    /// the alarm picks up where the schedule says it should be (usually already silenced).
    @discardableResult
    public func ring(since start: Date, now: Date = Date(), context: [String: String] = [:]) -> Phase {
        guard now.timeIntervalSince(start) < profile.silenceAfter else {
            stop()
            return .silenced
        }
        if ringingSince != start {
            ringingSince = start
            lastPlayed = now
            play(times: profile.burstPlays, speak: profile.speaks, context: context)
        } else if profile.repeatEvery > 0, let last = lastPlayed, now.timeIntervalSince(last) >= profile.repeatEvery {
            lastPlayed = now
            // With no sound, the phrase *is* the alert, so it repeats too.
            play(times: 1, speak: profile.speaks && (profile.speaksOnRepeats || profile.sound == .none), context: context)
        }
        return .sounding
    }

    public func stop() {
        player.stop()
        speaker.stop()
        pendingSpeech?.cancel()
        pendingSpeech = nil
        ringingSince = nil
        lastPlayed = nil
    }

    /// Plays the alert once (sound, then phrase if enabled) without starting the schedule.
    /// With no context, the phrase uses the sample values — that's the Preview.
    public func playOnce(context: [String: String]? = nil) {
        play(times: 1, speak: profile.speaks, context: context ?? profile.sampleContext)
    }

    /// Settings previews. They ignore Mute, since you're choosing what you'd hear with it off.
    public func previewSound() {
        stopSpeaking()
        player.play(profile.sound, times: 1, volume: profile.volume)
    }

    public func previewVoice() {
        player.stop()
        stopSpeaking()
        speaker.say(profile.spokenPhrase(profile.sampleContext), voiceID: profile.voiceID, volume: profile.voiceVolume)
    }

    private func stopSpeaking() {
        pendingSpeech?.cancel()
        pendingSpeech = nil
        speaker.stop()
    }

    private func play(times: Int, speak: Bool, context: [String: String]) {
        pendingSpeech?.cancel()
        player.play(profile.sound, times: times, volume: profile.effectiveVolume)
        let voiceVolume = profile.effectiveVoiceVolume
        guard speak, voiceVolume > 0 else { return }
        let text = profile.spokenPhrase(context)
        let voice = profile.voiceID
        let work = DispatchWorkItem { [speaker] in
            MainActor.assumeIsolated { speaker.say(text, voiceID: voice, volume: voiceVolume) }
        }
        pendingSpeech = work
        // Speak once the sound has finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + profile.sound.duration * Double(times), execute: work)
    }
}
