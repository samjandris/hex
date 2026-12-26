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
        return await pipeline.run(
            transcript.text, translationSource: transcript.language.locale.language,
            cleanupOverride: preferences.keyboardCleanup ? { text in
                await self.clean(
                    text, engine: transcript.engine, style: preferences.style,
                    protectedTerms: preferences.recognitionHints
                )
            } : nil
        )
    }

    private func clean(
        _ text: String, engine: DictationEngine, style: DictationStyle, protectedTerms: [String]
    ) async -> String? {
        let settings = CleanupTaggerSettings()
        guard settings.inKeyboard, settings.isEnabled, !Task.isCancelled else { return nil }
        let parakeet = KeyboardParakeet.shared
        let cohere = KeyboardCohereNano.shared
        let protection = settings.keyboardGuard
        func skip(_ reason: KeyboardCleanupReport.Outcome) -> String? {
            settings.keyboardReport = .init(outcome: reason, engine: engine)
            return nil
        }
        guard !isRunning, !parakeet.isBusy, !cohere.isBusy else { return skip(.busy) }
        if !notedLaunch {
            protection.noteLaunch()
            notedLaunch = true
        }
        guard !protection.lastLoadWasInterrupted else { return skip(.interrupted) }
        guard !runner.coolingDown else { return skip(.lowMemory) }
        guard let model = KeyboardCleanupModel.current, model.isReady else { return skip(.unavailable) }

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
            return skip(.lowMemory)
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
        guard !Task.isCancelled else { return nil }
        switch result {
        case .cleaned(let cleaned):
            settings.keyboardReport = .init(outcome: .used, engine: engine)
            return cleaned
        case .fallback(let reason):
            return skip(reason)
        }
    }
}
