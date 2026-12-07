import UIKit
import XCTest
@testable import HEX

extension FullKeyboardEngineTests {
    private func lockCapsLock() {
        if engine.shift.state == .locked { return }
        tap(.shift)
        now += 0.1
        tap(.shift)
        now += 0.5
        XCTAssertEqual(engine.shift.state, .locked)
    }

    func testCapsLockClearsAcrossAllNumbersLayerReturns() {
        // 1. 123 -> ABC clears Caps Lock mid-word.
        type("hi")
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.layerSwitch(.letters))
        XCTAssertEqual(engine.shift.state, .off, "123 -> ABC turns Caps Lock off")

        // 2. 123 -> digit -> Space auto-return clears Caps Lock.
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.character("1"))
        tap(.space)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 -> digit -> Space turns Caps Lock off")

        // 3. 123 -> apostrophe auto-return clears Caps Lock.
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.character("'"))
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 -> apostrophe turns Caps Lock off")

        // 4. 123 -> Return auto-return clears Caps Lock.
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.returnKey)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 -> Return turns Caps Lock off in .none mode")

        // 5. Hold 123 -> slide to digit -> release clears Caps Lock.
        lockCapsLock()
        down(1, .layerSwitch(.numbers))
        let seven = point(.character("7"))
        engine.touchMoved(id: 1, to: seven)
        engine.touchEnded(id: 1, at: seven)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 slide to digit turns Caps Lock off")

        // 6. Two-thumb 123 chord clears Caps Lock.
        lockCapsLock()
        let numbersKey = point(.layerSwitch(.numbers))
        engine.touchBegan(id: 10, at: numbersKey)
        tap(.character("8"))
        engine.touchEnded(id: 10, at: numbersKey)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "two-thumb 123 chord turns Caps Lock off")

        // 7. Sentence-start return from 123 restores auto-caps (.on), not Caps Lock (.locked).
        while target.hasText { target.deleteBackward() }
        target.autocapitalizationType = .sentences
        engine.configureForField()
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.layerSwitch(.letters))
        XCTAssertEqual(engine.shift.state, .on, "empty field restores one-shot auto-caps, not Caps Lock")
        XCTAssertFalse(engine.shift.isUserShift)
        tap(.character("a"))
        tap(.character("b"))
        XCTAssertEqual(target.text, "Ab")

        // 8. 123 -> Return in .sentences mode clears Caps Lock and restores auto-caps (.on).
        lockCapsLock()
        tap(.layerSwitch(.numbers))
        tap(.returnKey)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .on, "123 -> Return restores auto-caps, not Caps Lock")
        XCTAssertFalse(engine.shift.isUserShift)
        tap(.character("c"))
        tap(.character("d"))
        XCTAssertEqual(target.text, "Ab\nCd")
    }

    func testManualShiftClearsAcrossNumbersAutoReturnAndSlide() {
        type("hi")

        // 1. Manual Shift -> 123 -> digit -> Space clears manual Shift.
        tap(.shift)
        XCTAssertEqual(engine.shift.state, .on)
        tap(.layerSwitch(.numbers))
        tap(.character("2"))
        tap(.space)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 -> digit -> Space clears manual Shift")

        // 2. Manual Shift -> 123 -> apostrophe clears manual Shift.
        tap(.shift)
        tap(.layerSwitch(.numbers))
        tap(.character("'"))
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 -> apostrophe clears manual Shift")

        // 3. Manual Shift -> hold 123 -> slide to digit -> release clears manual Shift.
        tap(.shift)
        down(1, .layerSwitch(.numbers))
        let nine = point(.character("9"))
        engine.touchMoved(id: 1, to: nine)
        engine.touchEnded(id: 1, at: nine)
        XCTAssertEqual(engine.layout.layer, .letters)
        XCTAssertEqual(engine.shift.state, .off, "123 slide to digit clears manual Shift")
    }

    func testDoubleTapShiftFromAutoCapsAndSlowManualShiftLocksCapsLock() {
        target.autocapitalizationType = .sentences
        engine.configureForField()
        XCTAssertEqual(engine.shift.state, .on, "auto-caps at start of field")

        // Double-tap directly from auto-caps enters Caps Lock in two taps.
        tap(.shift)
        now += 0.15
        tap(.shift)
        XCTAssertEqual(engine.shift.state, .locked)
        type("hi")
        XCTAssertEqual(target.text, "HI")

        // Unlock, then test slow manual Shift followed by a quick double-tap.
        tap(.shift)
        now += 0.5
        XCTAssertEqual(engine.shift.state, .off)
        tap(.shift)
        XCTAssertEqual(engine.shift.state, .on)
        now += 0.6
        tap(.shift)
        now += 0.15
        tap(.shift)
        XCTAssertEqual(engine.shift.state, .locked)
        type("ok")
        XCTAssertEqual(target.text, "HIOK")
    }

    func testManualShiftClearsOnSpaceDeleteReturnSuggestionAndCursorMoveWhileCapsLockStays() {
        type("hello")

        // Space clears manual Shift, preserves Caps Lock.
        tap(.shift)
        XCTAssertEqual(engine.shift.state, .on)
        tap(.space)
        XCTAssertEqual(engine.shift.state, .off, "space clears manual one-shot Shift")

        lockCapsLock()
        tap(.space)
        XCTAssertEqual(engine.shift.state, .locked, "space preserves Caps Lock")
        tap(.shift)

        // Delete clears manual Shift, preserves Caps Lock.
        type("world")
        tap(.shift)
        tap(.delete)
        XCTAssertEqual(engine.shift.state, .off, "delete clears manual one-shot Shift")

        lockCapsLock()
        tap(.delete)
        XCTAssertEqual(engine.shift.state, .locked, "delete preserves Caps Lock")
        tap(.shift)

        // Return clears manual Shift in .none mode, preserves Caps Lock.
        tap(.shift)
        tap(.returnKey)
        XCTAssertEqual(engine.shift.state, .off, "return clears manual one-shot Shift")

        lockCapsLock()
        tap(.returnKey)
        XCTAssertEqual(engine.shift.state, .locked, "return preserves Caps Lock")
        tap(.shift)

        // Suggestion tap clears manual Shift, preserves Caps Lock.
        type("hel")
        tap(.shift)
        engine.acceptSuggestion(suggestion("hello"))
        XCTAssertEqual(engine.shift.state, .off, "suggestion pick clears manual one-shot Shift")

        type("wor")
        lockCapsLock()
        engine.acceptSuggestion(suggestion("world"))
        XCTAssertEqual(engine.shift.state, .locked, "suggestion pick preserves Caps Lock")
        tap(.shift)

        // External cursor move clears manual Shift, preserves Caps Lock.
        tap(.shift)
        target.adjustTextPosition(byCharacterOffset: -3)
        engine.textDidChange()
        XCTAssertEqual(engine.shift.state, .off, "cursor move clears manual one-shot Shift")

        lockCapsLock()
        target.adjustTextPosition(byCharacterOffset: -2)
        engine.textDidChange()
        XCTAssertEqual(engine.shift.state, .locked, "cursor move preserves Caps Lock")
        tap(.shift)

        // Spacebar trackpad cursor move clears manual Shift, preserves Caps Lock.
        tap(.shift)
        engine.trackpadMovedCursor(by: 1)
        XCTAssertEqual(engine.shift.state, .off, "trackpad cursor move clears manual one-shot Shift")

        lockCapsLock()
        engine.trackpadMovedCursor(by: 1)
        XCTAssertEqual(engine.shift.state, .locked, "trackpad cursor move preserves Caps Lock")
    }

    func testDeletingBackToSentenceStartStillRestoresAutoCapsAfterClearingManualShift() {
        target.autocapitalizationType = .sentences
        engine.configureForField()
        type("a")
        XCTAssertEqual(engine.shift.state, .off)
        tap(.shift)
        XCTAssertTrue(engine.shift.isUserShift)
        tap(.delete)
        XCTAssertEqual(target.text, "")
        XCTAssertEqual(engine.shift.state, .on, "empty field restores auto-caps")
        XCTAssertFalse(engine.shift.isUserShift, "restored shift is auto-caps, not manual Shift")
    }

    func testEmojiPanelCloseClearsCapsLockAndManualShift() {
        let field = FixtureTextTarget(text: "hello")
        field.autocapitalizationType = UITextAutocapitalizationType.none
        let view = FullKeyboardView(model: KeyboardViewModel(), target: field)
        view.emojiOverride = true
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 290)
        view.prepareForField()

        let shiftKey = view.engine.layout.key(.shift)!
        let shiftPt = CGPoint(x: shiftKey.frame.midX, y: shiftKey.frame.midY)
        view.engine.touchBegan(id: 1, at: shiftPt)
        view.engine.touchEnded(id: 1, at: shiftPt)
        view.engine.touchBegan(id: 2, at: shiftPt)
        view.engine.touchEnded(id: 2, at: shiftPt)
        XCTAssertEqual(view.engine.shift.state, .locked)

        view.openEmojiPanel()
        XCTAssertTrue(view.isShowingEmoji)
        view.closeEmojiPanel()
        XCTAssertEqual(view.engine.shift.state, .off, "returning from Emoji panel clears Caps Lock")

        view.engine.touchBegan(id: 3, at: shiftPt)
        view.engine.touchEnded(id: 3, at: shiftPt)
        XCTAssertEqual(view.engine.shift.state, .on)
        view.openEmojiPanel()
        view.closeEmojiPanel()
        XCTAssertEqual(view.engine.shift.state, .off, "returning from Emoji panel clears manual Shift")
    }

    func testCancelledShiftTouchReleasesHeldShift() {
        down(1, .shift)
        XCTAssertTrue(engine.shift.isHeld)
        engine.touchCancelled(id: 1)
        XCTAssertFalse(engine.shift.isHeld, "cancelled shift touch must not leave shift stuck held")
        tap(.character("a"))
        tap(.character("b"))
        XCTAssertEqual(target.text, "Ab", "one-shot state lifts after the first character rather than staying stuck held")
    }

    func testLanguageSwitchClearsCapsLock() {
        type("hi")
        lockCapsLock()
        engine.language = .spanish
        XCTAssertEqual(engine.shift.state, .off, "switching keyboard language clears Caps Lock")
    }
}
