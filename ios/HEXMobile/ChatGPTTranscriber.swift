import Foundation

actor ChatGPTTranscriber: LocalTranscribing {
    nonisolated let engine = DictationEngine.chatGPT
    let languageIdentifier = LanguageSettings().wantedDictationLanguage() ?? Locale.current.identifier
    var languageName: String { Locale.current.localizedString(forIdentifier: languageIdentifier) ?? languageIdentifier }

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {}

    func transcribe(_ audioURL: URL) async throws -> String {
        try await ChatGPTDictation.transcribe(audioURL)
    }
}
