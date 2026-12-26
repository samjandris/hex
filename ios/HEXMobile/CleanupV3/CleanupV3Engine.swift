import Foundation
import UIKit

/// Per-dictation deadline calculation (`src/dictation/cleanup/v2/budget.rs`).
nonisolated enum CleanupV3Budget: Equatable, Sendable {
    case warm(TimeInterval)
    case loading

    static let warmFirstWindow: TimeInterval = 0.350
    static let perAdditionalWindow: TimeInterval = 0.250
    static let loadingCap: TimeInterval = 1.000
    static let wordsPerWindow = 300

    static func forText(_ text: String, loaded: Bool) -> CleanupV3Budget {
        guard loaded else { return .loading }
        let windows = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { acc, line in
                let wordCount = line.split(whereSeparator: \.isWhitespace).count
                let lineWindows = wordCount == 0 ? 0 : ((wordCount + wordsPerWindow - 1) / wordsPerWindow)
                return acc + lineWindows
            }
        let extra = Double(max(0, windows - 1)) * perAdditionalWindow
        return .warm(min(loadingCap, warmFirstWindow + extra))
    }

    var duration: TimeInterval {
        switch self {
        case .warm(let seconds): seconds
        case .loading: Self.loadingCap
        }
    }
}

/// Host-app protocol seam for Cleanup Tagger v3.1; production uses `CleanupV3Engine.shared`,
/// and unit tests inject deterministic scorers or spies.
nonisolated protocol CleanupV3Cleaning: Sendable {
    func prepare()
    func unload()
    func clean(
        _ text: String,
        engine: DictationEngine,
        style: DictationStyle,
        protectedTerms: [String]
    ) async -> String?
}

/// On-device schema-3 `CleanupTaggerV3.1` engine for Hex Mobile (`src/dictation/cleanup/v2/v3/`).
///
/// Host-app lifecycle. Downloads and compiles the verified package, warms one session on a
/// serial queue and unloads on memory warnings. The keyboard has a separate, read-only loader.
nonisolated final class CleanupV3Engine: CleanupV3Cleaning, @unchecked Sendable {
    static let shared = CleanupV3Engine()

    private static let warmUpLine =
        "Um, so I was going to send the notes at two thirty, actually let's meet tomorrow."

    typealias LineScorer = CleanupV3Inference.LineScorer

    private let queue = DispatchQueue(label: "anomaly.hex.cleanup-tagger-v3", qos: .userInitiated)
    private let directory: URL
    private let modelsDirectory: URL
    private let usesDefaultDirectory: Bool
    private let mayDownload: @Sendable () async -> Bool
    private let injectedScorer: LineScorer?
    private let defaultBudgetOverride: TimeInterval?
    private var loaded: CleanupV3Inference?
    private var memoryWarningObserver: NSObjectProtocol?

    init(
        directory: URL = CleanupV3ModelStore.defaultDirectory,
        modelsDirectory: URL = CleanupV3ModelStore.modelsDirectory,
        usesDefaultDirectory: Bool = CleanupV3ModelStore.usesDefaultDirectory,
        mayDownload: @escaping @Sendable () async -> Bool = CleanupV3ModelStore.defaultMayDownload,
        observeMemoryWarnings: Bool = true
    ) {
        self.directory = directory
        self.modelsDirectory = modelsDirectory
        self.usesDefaultDirectory = usesDefaultDirectory
        self.mayDownload = mayDownload
        self.injectedScorer = nil
        self.defaultBudgetOverride = nil
        if observeMemoryWarnings {
            memoryWarningObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.unload()
            }
        }
    }

    /// Deterministic test initializer that exercises multi-line splitting, atomization,
    /// Span-CRF decoding, permanent safety, and post-processing without Core ML weights on disk.
    init(scorer: @escaping LineScorer, budget: TimeInterval? = nil) {
        self.directory = CleanupV3ModelStore.defaultDirectory
        self.modelsDirectory = CleanupV3ModelStore.modelsDirectory
        self.usesDefaultDirectory = false
        self.mayDownload = { false }
        self.injectedScorer = scorer
        self.defaultBudgetOverride = budget
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    var isInstalled: Bool {
        if injectedScorer != nil { return true }
        return CleanupV3ModelStore.isInstalled(in: directory, requirePin: usesDefaultDirectory)
    }

    var isLoaded: Bool {
        queue.sync { loaded != nil }
    }

    func prepare() {
        guard injectedScorer == nil else { return }
        if CleanupV3ModelStore.isInstalled(in: directory, requirePin: usesDefaultDirectory) {
            warmInstalled()
        } else if usesDefaultDirectory {
            CleanupV3ModelStore.startInstall(
                modelsDir: modelsDirectory,
                mayDownload: mayDownload
            ) { [weak self] in
                self?.warmInstalled()
            }
        }
    }

    private func warmInstalled() {
        queue.async {
            _ = try? self.loadedOnQueue()
            if self.usesDefaultDirectory && CleanupTaggerSettings().inKeyboard {
                KeyboardCleanupPublisher.sync(from: self.directory)
            }
        }
    }

    /// Also handles a model already installed before the Labs switch was turned on.
    func syncKeyboardModel() {
        guard usesDefaultDirectory else { return }
        queue.async {
            let settings = CleanupTaggerSettings()
            if settings.inKeyboard && settings.isEnabled && !self.isInstalled {
                self.prepare()
            } else {
                KeyboardCleanupPublisher.sync(from: self.directory)
            }
        }
    }

    func unload() {
        queue.async {
            self.loaded = nil
        }
    }

    func clean(
        _ text: String,
        engine: DictationEngine = .undecided,
        style: DictationStyle = .polished,
        protectedTerms: [String] = []
    ) async -> String? {
        let budget = defaultBudgetOverride
            ?? CleanupV3Budget.forText(text, loaded: isLoaded).duration
        return await clean(
            text,
            engine: engine,
            style: style,
            protectedTerms: protectedTerms,
            within: budget
        )
    }

    func clean(
        _ text: String,
        engine: DictationEngine = .undecided,
        style: DictationStyle = .polished,
        protectedTerms: [String] = [],
        within budget: TimeInterval
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        if injectedScorer == nil && !CleanupV3ModelStore.isInstalled(in: directory, requirePin: usesDefaultDirectory) {
            prepare()
            return nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return text
        }

        let asr = CleanupV3Asr(engine: engine)
        let casual = style == .casual
        let nanos = Int64(max(1, (budget * 1_000_000_000).rounded()))
        let deadline = ContinuousClock.now.advanced(by: .nanoseconds(nanos))
        let gate = OnceGate()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                let work = Task.detached(priority: .userInitiated) { [self] in
                    let cleaned: String? = self.queue.sync {
                        guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
                        return try? self.loadedOnQueue().clean(
                            text,
                            asr: asr,
                            casual: casual,
                            protectedTerms: protectedTerms,
                            deadline: deadline
                        )
                    }
                    if gate.claim() {
                        continuation.resume(returning: cleaned)
                    }
                }
                let timeout = Task.detached(priority: .userInitiated) {
                    try? await Task.sleep(for: .nanoseconds(nanos))
                    if gate.claim() {
                        work.cancel()
                        continuation.resume(returning: nil)
                    }
                }
                gate.attach(work: work, timeout: timeout) {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private func loadedOnQueue() throws -> CleanupV3Inference {
        if let injectedScorer { return CleanupV3Inference(scorer: injectedScorer) }
        if let loaded { return loaded }

        let runtimeData = try Data(contentsOf: directory.appendingPathComponent(CleanupV3ModelStore.runtimeName))
        let config = try CleanupV3Config.parse(runtimeData)
        let tokenizerData = try Data(contentsOf: directory.appendingPathComponent(CleanupV3ModelStore.tokenizerName))
        let tokenizer = try BpeTokenizer.fromJSON(tokenizerData)

        let compiledURL = try CleanupV3ModelStore.resolveCompiledModelURL(in: directory)
        let state: CleanupV3Inference
        do {
            state = try CleanupV3Inference(compiledURL: compiledURL, config: config, tokenizer: tokenizer)
        } catch {
            if compiledURL.lastPathComponent.hasPrefix("CleanupTaggerV3.") {
                try? FileManager.default.removeItem(at: compiledURL)
            }
            throw error
        }
        try state.warm(with: CleanupV3Atoms(Self.warmUpLine).modelWords())
        loaded = state
        return state
    }
}
