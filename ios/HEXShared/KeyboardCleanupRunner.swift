import Foundation

/// One CPU prediction at a time. Keep the reservation until Core ML actually returns,
/// including after a cancellation or memory warning.
@MainActor
final class KeyboardCleanupRunner {
    enum Result: Equatable, Sendable {
        case cleaned(String)
        case fallback(KeyboardCleanupReport.Outcome)
    }

    private var work: Task<Result, Never>?
    var isRunning: Bool { work != nil }
    private var warnedAt: ContinuousClock.Instant?

    func memoryWarning() {
        warnedAt = .now
        work?.cancel()
    }

    var coolingDown: Bool {
        guard let warnedAt else { return false }
        return warnedAt.duration(to: .now) < .seconds(300)
    }

    func run(_ operation: @escaping @Sendable () throws -> Result) async -> Result {
        guard !isRunning else { return .fallback(.busy) }
        guard !coolingDown else { return .fallback(.lowMemory) }
        let task = Task.detached(priority: .userInitiated) { () -> Result in
            do {
                try Task.checkCancellation()
                return try autoreleasepool { try operation() }
            } catch {
                return .fallback(.failed)
            }
        }
        work = task
        defer { work = nil }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return coolingDown ? .fallback(.lowMemory) : result
    }
}
