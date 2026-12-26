import Foundation

/// Runs only on final local transcripts, after the speech engine has returned its result.
/// Never starts a recording, keeps the microphone open, downloads a model or opens the app.
@MainActor
final class KeyboardCleanup {
    static let shared = KeyboardCleanup()
    private let runner = KeyboardCleanupRunner()
    private var makingRoom = false
    private var notedLaunch = false
    var isRunning: Bool { makingRoom || runner.isRunning }

    func memoryWarning() { runner.memoryWarning() }

    func process(
        _ transcript: KeyboardParakeet.Transcript,
        preferences: DictationPipeline.Preferences
    ) async -> DictationPipeline.Stages {
        let pipeline = DictationPipeline(preferences: preferences, language: transcript.language.identifier)
        // The shared pipeline decides when to invoke the English model. If it skips the
        // model, record this dictation's actual path rather than leaving a stale success.
        var outcome: KeyboardCleanupReport.Outcome = preferences.style == .verbatim
            ? .verbatim : (preferences.cleanupTagger ? .basic : .off)
        let stages = await pipeline.run(
            transcript.text, translationSource: transcript.language.locale.language,
            cleanupOverride: { text in
                let result = await self.clean(
                    text, engine: transcript.engine, style: preferences.style,
                    protectedTerms: preferences.recognitionHints
                )
                switch result {
                case .cleaned(let cleaned):
                    outcome = .used
                    return cleaned
                case .fallback(let reason):
                    outcome = reason
                    return nil
                }
            }
        )
        if !Task.isCancelled {
            CleanupTaggerSettings().keyboardReport = .init(outcome: outcome, engine: transcript.engine)
        }
        return stages
    }

    private func clean(
        _ text: String, engine: DictationEngine, style: DictationStyle, protectedTerms: [String]
    ) async -> KeyboardCleanupRunner.Result {
        let settings = CleanupTaggerSettings()
        guard settings.isEnabled, !Task.isCancelled else { return .fallback(.off) }
        let parakeet = KeyboardParakeet.shared
        let cohere = KeyboardCohereNano.shared
        let protection = settings.keyboardGuard
        guard !isRunning, !parakeet.isBusy, !cohere.isBusy else { return .fallback(.busy) }
        if !notedLaunch {
            protection.noteLaunch()
            notedLaunch = true
        }
        guard !protection.lastLoadWasInterrupted else { return .fallback(.interrupted) }
        guard !runner.coolingDown else { return .fallback(.lowMemory) }
        guard let model = KeyboardCleanupModel.current, model.isReady else { return .fallback(.unavailable) }

        // Keep the speech model resident when possible. Under pressure, release only an idle
        // model, wait for FluidAudio to finish releasing it, then measure the actual headroom.
        var free = KeyboardParakeet.memory().available
        var released = false
        if free > 0 && !KeyboardCleanupBudget.allows(available: free) {
            makingRoom = true
            let closing = parakeet.releaseForCleanup()
            released = cohere.releaseForCleanup() || closing != nil
            await closing?.value
            makingRoom = false
            free = KeyboardParakeet.memory().available
        }
        func restoreSpeech() {
            guard released, !runner.coolingDown else { return }
            if KeyboardCohereNano.wantsTakeover() { cohere.warmUp() } else { parakeet.warmUp() }
        }
        guard !runner.coolingDown, KeyboardCleanupBudget.allows(available: free), !Task.isCancelled else {
            restoreSpeech()
            return .fallback(.lowMemory)
        }

        protection.begin()
        let result = await runner.run {
            try model.clean(
                text, engine: engine, style: style, protectedTerms: protectedTerms,
                available: { KeyboardParakeet.memory().available }
            )
        }
        if case .cleaned = result { protection.end(loaded: true) } else { protection.end(loaded: false) }
        restoreSpeech()
        return result
    }
}
