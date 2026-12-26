import Foundation

/// Core ML prediction is synchronous. On timeout, return the ordinary formatting immediately
/// but keep the memory reservation until prediction has actually stopped.
@MainActor
final class KeyboardCleanupRunner {
    enum Result: Equatable, Sendable {
        case cleaned(String)
        case fallback(KeyboardCleanupReport.Outcome)
    }

    private var reservation: OnceGate?
    var isRunning: Bool { reservation != nil }
    private var warnedAt: ContinuousClock.Instant?

    func memoryWarning() {
        warnedAt = .now
        reservation?.cancel()
    }

    var coolingDown: Bool {
        guard let warnedAt else { return false }
        return warnedAt.duration(to: .now) < .seconds(300)
    }

    func run(
        budget: Duration = KeyboardCleanupBudget.deadline,
        operation: @escaping @Sendable (ContinuousClock.Instant) throws -> Result,
        finished: @escaping @MainActor (Bool) -> Void
    ) async -> Result {
        guard !isRunning else { return .fallback(.busy) }
        guard !coolingDown else { return .fallback(.lowMemory) }
        let gate = OnceGate()
        reservation = gate
        let deadline = ContinuousClock.now.advanced(by: budget)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let work = Task.detached(priority: .userInitiated) {
                    let result: Result
                    do {
                        try Task.checkCancellation()
                        result = try autoreleasepool { try operation(deadline) }
                    } catch {
                        result = .fallback(.failed)
                    }
                    await self.release(result, finished: finished)
                    if gate.claim() {
                        reply.resume(returning: ContinuousClock.now < deadline ? result : .fallback(.timeout))
                    }
                }
                let timeout = Task.detached(priority: .userInitiated) {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if gate.claim() {
                        work.cancel()
                        reply.resume(returning: .fallback(.timeout))
                    }
                }
                gate.attach(work: work, timeout: timeout) {
                    reply.resume(returning: .fallback(.lowMemory))
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private func release(_ result: Result, finished: @MainActor (Bool) -> Void) {
        reservation = nil
        if case .cleaned = result { finished(true) } else { finished(false) }
    }
}
