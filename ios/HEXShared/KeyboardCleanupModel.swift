import CryptoKit
import Foundation

/// A read-only snapshot in the App Group. Only the app writes this folder, after verifying
/// and compiling the download. A new model, OS version or encoder format needs a fresh copy.
nonisolated struct KeyboardCleanupModel: Sendable {
    static let archiveSHA256 = "7fe0c6d2d0330ad0ed7ceaf82c518cef4c04b12b28dfd12490a7dca9cdc1f603"
    static var current: Self? {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup
        ) else { return nil }
        return Self(directory: group.appendingPathComponent("Library/Application Support/KeyboardCleanup"))
    }

    let directory: URL
    var compiled: URL { directory.appendingPathComponent("CleanupTaggerV3.mlmodelc", isDirectory: true) }
    var runtime: URL { directory.appendingPathComponent("runtime.json") }
    var tables: URL { directory.appendingPathComponent("encoder.plist") }
    var receipt: URL { directory.appendingPathComponent(".ready") }

    struct Receipt: Codable {
        let model: String
        let system: String
        let format: Int
        let runtimeHash: Data
        let tablesHash: Data

        init(runtime: Data, tables: Data) {
            model = KeyboardCleanupModel.archiveSHA256
            system = ProcessInfo.processInfo.operatingSystemVersionString
            format = 1
            runtimeHash = Data(SHA256.hash(data: runtime))
            tablesHash = Data(SHA256.hash(data: tables))
        }
    }

    private var verifiedReceipt: Receipt? {
        guard let data = try? Data(contentsOf: receipt),
              let record = try? JSONDecoder().decode(Receipt.self, from: data),
              record.model == Self.archiveSHA256, record.format == 1,
              record.system == ProcessInfo.processInfo.operatingSystemVersionString,
              [compiled, runtime, tables].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
        else { return nil }
        return record
    }

    var isReady: Bool { verifiedReceipt != nil }

    func clean(
        _ text: String, engine: DictationEngine, style: DictationStyle, protectedTerms: [String],
        deadline: ContinuousClock.Instant, available: () -> Int
    ) throws -> KeyboardCleanupRunner.Result {
        guard KeyboardCleanupBudget.allows(available: available()) else { return .fallback(.lowMemory) }
        guard ContinuousClock.now < deadline else { return .fallback(.timeout) }
        let inference = try load()
        try Task.checkCancellation()
        guard KeyboardCleanupBudget.allows(available: available(), minimum: 24 << 20) else { return .fallback(.lowMemory) }
        let result = try inference.clean(
            text, asr: CleanupV3Asr(engine: engine), casual: style == .casual,
            protectedTerms: protectedTerms, deadline: deadline
        )
        return .cleaned(result)
    }

    func load() throws -> CleanupV3Inference {
        guard let record = verifiedReceipt else { throw CocoaError(.fileReadNoSuchFile) }
        let config = try Data(contentsOf: runtime, options: .mappedIfSafe)
        let encoder = try Data(contentsOf: tables, options: .mappedIfSafe)
        guard config.count < 256 << 10, encoder.count <= 2 << 20,
              Data(SHA256.hash(data: config)) == record.runtimeHash,
              Data(SHA256.hash(data: encoder)) == record.tablesHash else { throw CocoaError(.fileReadCorruptFile) }
        return try CleanupV3Inference(
            compiledURL: compiled,
            config: CleanupV3Config.parse(config),
            tokenizer: BpeTokenizer.fromEncoderTables(encoder)
        )
    }
}

/// Last attempt only. No transcript, recognition hints, audio or host app identity.
nonisolated struct KeyboardCleanupReport: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case used, lowMemory, unavailable, busy, interrupted, timeout, failed, preparationFailed
    }
    let outcome: Outcome
    var sample: Bool = false
    var milliseconds: Int = 0
    var freeMB: Int = 0
}

nonisolated enum KeyboardCleanupBudget {
    // Leave room for CPU Core ML's first load, long attention windows and keyboard UI activity.
    static let requiredBytes = 56 * 1_048_576
    static let deadline: Duration = .seconds(1)

    static func allows(available: Int, minimum: Int = requiredBytes) -> Bool {
        #if targetEnvironment(simulator)
        if available == 0 { return true }
        #endif
        return available >= minimum
    }
}
