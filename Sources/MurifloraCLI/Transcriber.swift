import AVFoundation
import Speech

struct Word {
    var text: String
    var start: Double
    var end: Double
}

/// On-device speech-to-text with Apple's SpeechAnalyzer (macOS 26+). Audio never leaves the Mac.
enum Transcriber {
    static let locale = Locale(identifier: "en-US")

    /// live: also report words still being spoken (volatile results, about once a second with fastResults),
    /// replaced as the engine settles on them. fastResults also brings finished lines a few seconds sooner.
    static func makeModule(live: Bool = false) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: live ? [.volatileResults, .fastResults] : [],
                          attributeOptions: [.audioTimeRange])
    }

    /// Whether Apple's English speech model is on this Mac.
    static func modelStatus() async -> AssetInventory.Status {
        await AssetInventory.status(forModules: [makeModule()])
    }

    static func ensureModel(install: Bool) async throws {
        let status = await modelStatus()
        if status == .installed { return }
        guard install else {
            throw MurifloraError("Apple's on-device English speech model isn't installed yet (status: \(status)). "
                + "Re-run with --install-model to have macOS download it.")
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [makeModule()]) {
            print("Downloading Apple's speech model (one time)…")
            try await request.downloadAndInstall()
        }
    }

    /// Word-level transcript with times in seconds from the start of the file.
    static func transcribe(_ url: URL) async throws -> [Word] {
        let module = makeModule()
        let analyzer = SpeechAnalyzer(modules: [module])
        let file = try AVAudioFile(forReading: url)
        let collector = Task { () throws -> [Word] in
            var words: [Word] = []
            for try await result in module.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters)
                    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                    words.append(Word(text: text, start: range.start.seconds, end: range.end.seconds))
                }
            }
            return words
        }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await collector.value
    }
}
