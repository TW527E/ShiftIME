import ShiftIMECore
import Testing

@Suite("KeyboardEventRouter")
struct KeyboardEventRouterTests {
    private let leftShift: UInt16 = 56
    private let rightShift: UInt16 = 60
    private let space: UInt16 = 49
    private let keyA: UInt16 = 0
    private let keyN: UInt16 = 45

    @Test("Rapid double/triple Shift during active switch never replays bare Shift to Pinyin")
    func rapidMultiShiftSuppressesDuplicateBareShift() {
        var router = KeyboardEventRouter<String>()

        // 1st Shift tap starts switch; Shift-up passes to old source.
        let s1Down = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        #expect(s1Down == .pass)
        let s1Up = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = s1Up else {
            Issue.record("Expected .startSwitch, got \(s1Up)")
            return
        }
        #expect(router.isSwitching)

        // 2nd and 3rd bare Shift taps while switching are absorbed and never replayed.
        for label in ["S2", "S3"] {
            let down = router.handleShiftFlagsChanged(
                event: "\(label)-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
                pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
            )
            #expect(down == .consume)
            let up = router.handleShiftFlagsChanged(
                event: "\(label)-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
                pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
            )
            #expect(up == .consume)
        }

        // User types "n" while switch is finishing.
        #expect(router.handleKeyDown(event: "n-down", keyCode: keyN, isPlainShiftSpace: false, hasShortcutModifiers: false, isWidthToggleEligible: false) == .consume)
        #expect(router.handleKeyUp(event: "n-up", keyCode: keyN, hasShortcutModifiers: false) == .consume)

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch?.events == ["n-down", "n-up"])
        #expect(!router.isSwitching)
    }

    @Test("Cross-drain bare Shift is discarded without leaking Shift-up or Shift-down")
    func crossDrainBareShiftDiscarded() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        // S2-down arrives before drain, S2-up arrives after drain.
        #expect(router.handleShiftFlagsChanged(
            event: "S2-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch == nil)

        let s2Up = router.handleShiftFlagsChanged(
            event: "S2-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        #expect(s2Up == .consume)
        #expect(!router.isSwitching)
    }

    @Test("Cross-drain Shift followed by capital letter A flushes Shift-down before A")
    func crossDrainCapitalLetterPreservesUppercase() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        _ = router.handleShiftFlagsChanged(
            event: "S2-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch == nil)

        // Pressing 'A' after drain flushes S2-down right before 'A' passes.
        let aDown = router.handleKeyDown(event: "A-down", keyCode: keyA, isPlainShiftSpace: false, hasShortcutModifiers: false, isWidthToggleEligible: false)
        #expect(aDown == .flushPendingShiftsAndPass(["S2-down"]))
        #expect(router.handleKeyUp(event: "A-up", keyCode: keyA, hasShortcutModifiers: false) == .pass)
        #expect(router.handleShiftFlagsChanged(
            event: "S2-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .pass)
    }

    @Test("In-switch Shift+A preserves full Shift-down, A, Shift-up sequence")
    func inSwitchCapitalLetterPreserved() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        _ = router.handleShiftFlagsChanged(
            event: "S2-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        _ = router.handleKeyDown(event: "A-down", keyCode: keyA, isPlainShiftSpace: false, hasShortcutModifiers: false, isWidthToggleEligible: false)
        _ = router.handleKeyUp(event: "A-up", keyCode: keyA, hasShortcutModifiers: false)
        _ = router.handleShiftFlagsChanged(
            event: "S2-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch?.events == ["S2-down", "A-down", "A-up", "S2-up"])
    }

    @Test("Shift+Space does not jump ahead of buffered keys while switching")
    func shiftSpaceBlockedWhileSwitching() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        _ = router.handleShiftFlagsChanged(
            event: "S2-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        let spaceDown = router.handleKeyDown(event: "space-down", keyCode: space, isPlainShiftSpace: true, hasShortcutModifiers: false, isWidthToggleEligible: true)
        #expect(spaceDown == .consume)
        let spaceUp = router.handleKeyUp(event: "space-up", keyCode: space, hasShortcutModifiers: false)
        #expect(spaceUp == .consume)
        _ = router.handleShiftFlagsChanged(
            event: "S2-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch?.events == ["S2-down", "space-down", "space-up", "S2-up"])
    }

    @Test("Secure input and bypassed apps pass Shift through without switching")
    func secureAndBypassedPassThrough() {
        var router = KeyboardEventRouter<String>()
        for (secure, bypassed) in [(true, false), (false, true)] {
            _ = router.handleShiftFlagsChanged(
                event: "S-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
                pointerEventCount: 0, isSecureInput: secure, isShiftToggleEnabled: true, isShiftBypassed: bypassed, targetPID: 10
            )
            let up = router.handleShiftFlagsChanged(
                event: "S-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
                pointerEventCount: 0, isSecureInput: secure, isShiftToggleEnabled: true, isShiftBypassed: bypassed, targetPID: 10
            )
            #expect(up == .pass)
            #expect(!router.isSwitching)
        }
    }

    @Test("Overlapping Left+Right Shift during active switch does not replay L-down/L-up")
    func overlappingLeftRightShiftDoesNotReplay() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        #expect(router.handleShiftFlagsChanged(
            event: "L-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "R-down", keyCode: rightShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "L-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "R-up", keyCode: rightShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)

        #expect(router.handleKeyDown(event: "n-down", keyCode: keyN, isPlainShiftSpace: false, hasShortcutModifiers: false, isWidthToggleEligible: false) == .consume)
        #expect(router.handleKeyUp(event: "n-up", keyCode: keyN, hasShortcutModifiers: false) == .consume)

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch?.events == ["n-down", "n-up"])
    }

    @Test("Cmd+Shift-down on empty buffer passes through instead of dropping Shift-down")
    func shortcutModifierShiftOnEmptyBufferPassesThrough() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        let cmdShiftDown = router.handleShiftFlagsChanged(
            event: "Cmd+Shift-down", keyCode: leftShift, isDown: true, hasOtherModifiers: true,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        #expect(cmdShiftDown == .pass)
        let cmdShiftUp = router.handleShiftFlagsChanged(
            event: "Cmd+Shift-up", keyCode: leftShift, isDown: false, hasOtherModifiers: true,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        #expect(cmdShiftUp == .pass)
        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch == nil)
    }

    @Test("Long-held Shift (> 350ms) during switch replays down+up intact and never leaves orphaned Shift-up")
    func longHoldDuringSwitchReplaysIntact() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, timestampNanoseconds: 100_000_000,
            isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, timestampNanoseconds: 120_000_000,
            isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        // Long hold (400ms > 350ms) is NOT a tap: both down and up must replay intact.
        #expect(router.handleShiftFlagsChanged(
            event: "Long-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, timestampNanoseconds: 200_000_000, maxTapDurationNanoseconds: 350_000_000,
            isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "Long-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, timestampNanoseconds: 600_000_000, maxTapDurationNanoseconds: 350_000_000,
            isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch?.events == ["Long-down", "Long-up"])
    }

    @Test("Cross-drain overlapping L-down R-down L-up [drain] R-up does not replay or start a second switch")
    func crossDrainOverlappingLeftRightDoesNotStartSecondSwitch() {
        var router = KeyboardEventRouter<String>()
        _ = router.handleShiftFlagsChanged(
            event: "S1-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        guard case .startSwitch(let token) = router.handleShiftFlagsChanged(
            event: "S1-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) else {
            Issue.record("Expected startSwitch")
            return
        }

        #expect(router.handleShiftFlagsChanged(
            event: "L-down", keyCode: leftShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "R-down", keyCode: rightShift, isDown: true, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)
        #expect(router.handleShiftFlagsChanged(
            event: "L-up", keyCode: leftShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        ) == .consume)

        let batch = router.finishSwitch(token: token, frontmostPID: 10, isProcessAlive: { _ in true })
        #expect(batch == nil)

        // R-up after drain must be consumed cleanly and NOT start a second switch.
        let rUp = router.handleShiftFlagsChanged(
            event: "R-up", keyCode: rightShift, isDown: false, hasOtherModifiers: false,
            pointerEventCount: 0, isSecureInput: false, isShiftToggleEnabled: true, isShiftBypassed: false, targetPID: 10
        )
        #expect(rUp == .consume)
        #expect(!router.isSwitching)
    }
}
