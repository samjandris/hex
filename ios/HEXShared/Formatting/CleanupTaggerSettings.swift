import Foundation

/// Settings › Dictation › Clean up what I say, stored in the shared App Group.
///
/// On by default in the app and keyboard. English uses the full cleanup model
/// when available. Spanish, German and Norwegian use SpokenCleanupRules.
nonisolated struct CleanupTaggerSettings: Sendable {
    static let enabledKey = "experiments.cleanupTagger"
    static let cellularKey = "experiments.cleanupTagger.cellular"

    private static let reportKey = "experiments.cleanupTagger.keyboardReport"

    var keyboardGuard: ParakeetLoadGuard {
        ParakeetLoadGuard(model: "keyboardCleanupV3", defaults: resolvedDefaults ?? .standard)
    }

    var keyboardReport: KeyboardCleanupReport? {
        get {
            guard let data = resolvedDefaults?.data(forKey: Self.reportKey) else { return nil }
            return try? JSONDecoder().decode(KeyboardCleanupReport.self, from: data)
        }
        nonmutating set {
            let data = newValue.flatMap { try? JSONEncoder().encode($0) }
            resolvedDefaults?.set(data, forKey: Self.reportKey)
        }
    }

    private let suiteName: String?
    private nonisolated(unsafe) let explicitDefaults: UserDefaults?

    init(defaults: UserDefaults? = KeyboardBridge.sharedDefaults) {
        self.suiteName = nil
        self.explicitDefaults = defaults
    }

    init(suiteName: String?) {
        self.suiteName = suiteName
        self.explicitDefaults = nil
    }

    private var resolvedDefaults: UserDefaults? {
        if let suiteName {
            return KeyboardBridge.defaults(suiteName: suiteName)
        }
        return explicitDefaults
    }

    var isEnabled: Bool {
        get { resolvedDefaults?.object(forKey: Self.enabledKey) as? Bool ?? true }
        nonmutating set {
            resolvedDefaults?.set(newValue, forKey: Self.enabledKey)
            if !newValue { keyboardGuard.forget() }
        }
    }

    /// Whether the cleanup model may download on cellular. Off until Settings › Dictation ›
    /// Clean up what I say offers Download on cellular, and kept so a later download doesn't
    /// ask again; on Wi-Fi it downloads either way.
    var allowCellularDownload: Bool {
        get { resolvedDefaults?.object(forKey: Self.cellularKey) as? Bool ?? false }
        nonmutating set { resolvedDefaults?.set(newValue, forKey: Self.cellularKey) }
    }
}
