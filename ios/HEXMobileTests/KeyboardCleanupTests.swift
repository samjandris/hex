import XCTest
@testable import HEX

final class KeyboardCleanupTests: XCTestCase {
    func testCompiledEncoderPreservesMergesPrefixesAndWindows() throws {
        let original = try BpeTokenizer.fromJSON(CleanupV3Tests.tinyTokenizerJSON())
        let packed = try original.encoderTables()
        let keyboard = try BpeTokenizer.fromEncoderTables(packed)
        let words = ["hello", "hello[MASK]lo", "hello's,", "e\u{301}", "📱", "hel", "lo", "héllo", "中文"]
        for word in words {
            XCTAssertEqual(keyboard.encodeWord(word), original.encodeWord(word))
        }
        for token in CleanupV3Config.requiredPrefixTokens {
            XCTAssertEqual(try keyboard.prefixID(token), try original.prefixID(token))
        }
        XCTAssertEqual(
            keyboard.overlapping(words: words, maxTokens: 9, prefix: [2], overlap: 2),
            original.overlapping(words: words, maxTokens: 9, prefix: [2], overlap: 2)
        )
        XCTAssertThrowsError(try BpeTokenizer.fromEncoderTables(packed.prefix(12)))
        XCTAssertThrowsError(try BpeTokenizer.fromEncoderTables(Data(count: (2 << 20) + 1)))
    }

    func testSnapshotIsCompleteOrUnreadableAndRejectsDamagedTables() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("test.mlmodelc")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let model = KeyboardCleanupModel(directory: root.appendingPathComponent("snapshot"))
        let tables = try BpeTokenizer.fromJSON(CleanupV3Tests.tinyTokenizerJSON()).encoderTables()
        XCTAssertFalse(model.isReady)
        for runtime in [Data([1]), Data([2])] {
            try KeyboardCleanupPublisher.publish(compiled: source, runtime: runtime, tables: tables, to: model)
            XCTAssertTrue(model.isReady)
            XCTAssertEqual(try Data(contentsOf: model.runtime), runtime)
        }
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try KeyboardCleanupPublisher.publish(
            compiled: source, runtime: Data([3]), tables: tables, to: model
        ))
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(try Data(contentsOf: model.runtime), Data([2]))
        try Data([4]).write(to: model.tables)
        XCTAssertThrowsError(try model.load()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        try Data().write(to: model.receipt)
        XCTAssertFalse(model.isReady)
    }

    func testOptInIsSharedAndInterruptedLoadsHaveTheirOwnCircuitBreaker() throws {
        let suite = "hex-cleanup-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = CleanupTaggerSettings(defaults: defaults)
        let keyboard = CleanupTaggerSettings(suiteName: suite)
        XCTAssertFalse(keyboard.inKeyboard)
        app.inKeyboard = true
        XCTAssertTrue(keyboard.inKeyboard)
        XCTAssertTrue(DictationPipeline.Preferences.current(style: .polished, cleanupTagger: keyboard).keyboardCleanup)
        keyboard.keyboardGuard.noteLaunch()
        for _ in 0..<2 {
            keyboard.keyboardGuard.begin()
            keyboard.keyboardGuard.noteLaunch()
        }
        XCTAssertTrue(keyboard.keyboardGuard.lastLoadWasInterrupted)
        XCTAssertFalse(ParakeetLoadGuard(defaults: defaults).lastLoadWasInterrupted)
        keyboard.keyboardReport = .init(outcome: .interrupted)
        XCTAssertEqual(app.keyboardReport?.outcome, .interrupted)
        app.inKeyboard = false
        XCTAssertNil(keyboard.keyboardReport)
        XCTAssertFalse(keyboard.keyboardGuard.lastLoadWasInterrupted)
        XCTAssertTrue(app.isEnabled)
    }

    func testInsufficientHeadroomAndDeadlineDoNotLoadEvenAMissingModel() throws {
        let model = KeyboardCleanupModel(directory: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let threshold = KeyboardCleanupBudget.requiredBytes
        XCTAssertFalse(KeyboardCleanupBudget.allows(available: threshold - 1))
        XCTAssertTrue(KeyboardCleanupBudget.allows(available: threshold))
        let skipped = try model.clean(
            "hello", engine: .cohereNano, style: .polished, protectedTerms: [],
            deadline: .now.advanced(by: .seconds(1)), available: { threshold - 1 }
        )
        XCTAssertEqual(skipped, .fallback(.lowMemory))
        let expired = try model.clean(
            "hello", engine: .parakeetUltra, style: .casual, protectedTerms: [],
            deadline: .now, available: { threshold }
        )
        XCTAssertEqual(expired, .fallback(.timeout))
    }

    @MainActor
    func testOnlyEnglishNonVerbatimCleanupCanCallTheModelAndNilPreservesFormatting() async {
        for (language, style, enabled, calls) in [
            ("en-US", DictationStyle.polished, true, 1), ("en-GB", .casual, true, 1),
            ("en-US", .verbatim, true, 0), ("en-US", .notes, false, 0), ("de", .polished, true, 0)
        ] {
            let pipeline = DictationPipeline(style: style, language: language, numbersAsDigits: true, cleanupTagger: enabled)
            let basic = await pipeline.run("send that at two thirty")
            var count = 0
            let result = await pipeline.run("send that at two thirty", cleanupOverride: { _ in
                count += 1
                return nil
            })
            XCTAssertEqual(count, calls)
            XCTAssertEqual(result, basic)
        }
    }

    @MainActor
    func testTimeoutCannotStartAnotherPredictionBeforeTheFirstActuallyFinishes() async throws {
        let runner = KeyboardCleanupRunner()
        let barrier = DispatchSemaphore(value: 0)
        defer { barrier.signal() }
        var releases = 0
        let timedOut = await runner.run(budget: .milliseconds(50)) { _ in
            _ = barrier.wait(timeout: .now() + 2)
            return .cleaned("late")
        } finished: { _ in releases += 1 }
        XCTAssertEqual(timedOut, .fallback(.timeout))
        XCTAssertTrue(runner.isRunning)
        let busy = await runner.run { _ in .cleaned("overlap") } finished: { _ in XCTFail() }
        XCTAssertEqual(busy, .fallback(.busy))
        barrier.signal()
        for _ in 0..<100 where runner.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(runner.isRunning)
        XCTAssertEqual(releases, 1)
        let next = await runner.run { _ in .cleaned("next") } finished: { valid in XCTAssertTrue(valid) }
        XCTAssertEqual(next, .cleaned("next"))
        XCTAssertFalse(runner.isRunning)
    }

    @MainActor
    func testWarningStopsPredictionAndBlocksFurtherLoads() async throws {
        let runner = KeyboardCleanupRunner()
        let barrier = DispatchSemaphore(value: 0)
        defer { barrier.signal() }
        let task = Task {
            await runner.run { _ in
                _ = barrier.wait(timeout: .now() + 2)
                return .cleaned("too late")
            } finished: { _ in }
        }
        while !runner.isRunning { await Task.yield() }
        runner.memoryWarning()
        let result = await task.value
        XCTAssertEqual(result, .fallback(.lowMemory))
        barrier.signal()
        for _ in 0..<100 where runner.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(runner.coolingDown)
        let next = await runner.run { _ in .cleaned("unexpected") } finished: { _ in XCTFail() }
        XCTAssertEqual(next, .fallback(.lowMemory))
    }
}
