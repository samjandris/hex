import Foundation

/// Settings › Dictation › Clean up what I say, stored in the shared App Group.
///
/// On by default: in the app (`HEXMobile`), English dictations run through the on-device
/// schema-3 `CleanupTaggerV3.1` model and pure safety kernel; in both the app and the keyboard
/// extension (`HEXKeyboard`), Spanish, German, and Norwegian run deterministic `SpokenCleanupRules`
/// without a model. The full English model in the keyboard is a separate opt-in.
nonisolated struct CleanupTaggerSettings: Sendable {
    static let enabledKey = "experiments.cleanupTagger"
    static let cellularKey = "experiments.cleanupTagger.cellular"

    private static let keyboardKey = "experiments.cleanupTagger.inKeyboard"
    private static let reportKey = "experiments.cleanupTagger.keyboardReport"

    private static let sampleKey = "experiments.cleanupTagger.keyboardSample"

    /// A short-lived request from Labs. The keyboard uses a built-in string and discards
    /// its output. Leaving the page cancels a request that hasn't started.
    var sampleRequest: Date? {
        get {
            guard let date = resolvedDefaults?.object(forKey: Self.sampleKey) as? Date,
                  (-90...0).contains(date.timeIntervalSinceNow) else { return nil }
            return date
        }
        nonmutating set { resolvedDefaults?.set(newValue, forKey: Self.sampleKey) }
    }

    var inKeyboard: Bool {
        get { resolvedDefaults?.bool(forKey: Self.keyboardKey) ?? false }
        nonmutating set {
            resolvedDefaults?.set(newValue, forKey: Self.keyboardKey)
            sampleRequest = nil
            keyboardReport = nil
            keyboardGuard.forget()
        }
    }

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
        nonmutating set { resolvedDefaults?.set(newValue, forKey: Self.enabledKey) }
    }

    /// Whether the cleanup model may download on cellular. Off until Settings › Dictation ›
    /// Clean up what I say offers Download on cellular, and kept so a later download doesn't
    /// ask again; on Wi-Fi it downloads either way.
    var allowCellularDownload: Bool {
        get { resolvedDefaults?.object(forKey: Self.cellularKey) as? Bool ?? false }
        nonmutating set { resolvedDefaults?.set(newValue, forKey: Self.cellularKey) }
    }
}
