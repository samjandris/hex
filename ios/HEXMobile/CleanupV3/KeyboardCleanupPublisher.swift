import Foundation

/// Called on the host engine's serial queue, including when a pending download finishes.
/// Readers see a complete snapshot or fall back to ordinary formatting during replacement.
nonisolated enum KeyboardCleanupPublisher {
    static func sync(from source: URL) {
        let settings = CleanupTaggerSettings()
        guard let destination = KeyboardCleanupModel.current else {
            if settings.inKeyboard { settings.keyboardReport = .init(outcome: .preparationFailed) }
            return
        }
        guard settings.inKeyboard && settings.isEnabled else {
            try? FileManager.default.removeItem(at: destination.directory)
            return
        }
        guard !destination.isReady || settings.keyboardReport?.outcome == .failed else { return }
        guard CleanupV3ModelStore.isInstalled(in: source, requirePin: true) else { return }
        do {
            let tokenizer = try BpeTokenizer.fromJSON(Data(contentsOf: source.appendingPathComponent(CleanupV3ModelStore.tokenizerName)))
            try publish(
                compiled: CleanupV3ModelStore.resolveCompiledModelURL(in: source),
                runtime: Data(contentsOf: source.appendingPathComponent(CleanupV3ModelStore.runtimeName)),
                tables: tokenizer.encoderTables(),
                to: destination
            )
            settings.keyboardReport = nil
        } catch {
            settings.keyboardReport = .init(outcome: .preparationFailed)
        }
    }

    static func publish(compiled: URL, runtime: Data, tables: Data, to destination: KeyboardCleanupModel) throws {
        let fm = FileManager.default
        let parent = destination.directory.deletingLastPathComponent()
        let staging = KeyboardCleanupModel(directory: parent.appendingPathComponent(".KeyboardCleanup.preparing"))
        try? fm.removeItem(at: staging.directory)
        try CleanupV3ModelStore.prepareModelsDirectory(staging.directory)
        defer { try? fm.removeItem(at: staging.directory) }
        try fm.copyItem(at: compiled, to: staging.compiled)
        try runtime.write(to: staging.runtime)
        try tables.write(to: staging.tables)
        let receipt = KeyboardCleanupModel.Receipt(runtime: runtime, tables: tables)
        try JSONEncoder().encode(receipt).write(to: staging.receipt)
        if fm.fileExists(atPath: destination.directory.path) {
            _ = try fm.replaceItemAt(destination.directory, withItemAt: staging.directory, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: staging.directory, to: destination.directory)
        }
    }
}
