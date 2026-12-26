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

    /// A one-shot, text-only check requested from the Labs page. Wait for the keyboard's
    /// normal startup to finish so the test sees the speech model's memory footprint too.
    func checkSampleIfRequested(isIdle: @escaping @MainActor () -> Bool) {
        let settings = CleanupTaggerSettings()
        guard let request = settings.sampleRequest, settings.inKeyboard, settings.isEnabled else { return }
        Task {
            while KeyboardParakeet.shared.isLoading || KeyboardCohereNano.shared.isLoading {
                guard settings.sampleRequest == request, isIdle() else { return }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard isIdle(), settings.sampleRequest == request, !isRunning else { return }
            let engine: DictationEngine = KeyboardCohereNano.wantsTakeover() ? .cohereNano : .parakeetV2
            _ = await clean(
                "um let’s meet at two thirty tomorrow", engine: engine, style: .polished,
                protectedTerms: [], sample: true
            )
            if settings.sampleRequest == request { settings.sampleRequest = nil }
        }
    }

    private func clean(
        _ text: String, engine: DictationEngine, style: DictationStyle, protectedTerms: [String], sample: Bool = false
    ) async -> String? {
        let settings = CleanupTaggerSettings()
        guard settings.inKeyboard, settings.isEnabled, !Task.isCancelled else { return nil }
        let parakeet = KeyboardParakeet.shared
        let cohere = KeyboardCohereNano.shared
        let protection = settings.keyboardGuard
        func skip(_ reason: KeyboardCleanupReport.Outcome) -> String? {
            settings.keyboardReport = .init(outcome: reason, sample: sample, freeMB: KeyboardParakeet.memory().available >> 20)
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

        let start = ContinuousClock.now
        protection.begin()
        let result = await runner.run { deadline in
            try model.clean(
                text, engine: engine, style: style, protectedTerms: protectedTerms,
                deadline: deadline, available: { KeyboardParakeet.memory().available }
            )
        } finished: { completed in
            protection.end(loaded: completed)
            restoreSpeech()
        }
        guard !Task.isCancelled else { return nil }
        let elapsed = start.duration(to: .now).components
        let ms = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
        switch result {
        case .cleaned(let cleaned):
            settings.keyboardReport = .init(outcome: .used, sample: sample, milliseconds: ms, freeMB: free >> 20)
            return cleaned
        case .fallback(let reason):
            return skip(reason)
        }
    }
}
