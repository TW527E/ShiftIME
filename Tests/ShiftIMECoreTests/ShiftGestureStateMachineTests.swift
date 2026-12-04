import ShiftIMECore
import Testing

@Suite("ShiftGestureStateMachine")
struct ShiftGestureStateMachineTests {
    private let leftShift: UInt16 = 56
    private let rightShift: UInt16 = 60
    private let space: UInt16 = 49

    @Test("Unused left Shift tap toggles input source")
    func unusedShiftTapToggles() {
        var state = ShiftGestureStateMachine()
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: true) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .toggleInputSource)
    }

    @Test("Typing a letter with Shift held does not toggle")
    func typingWithShiftDoesNotToggle() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        #expect(state.keyDown(keyCode: 0, isPlainShiftSpace: false) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)
    }

    @Test("Handled Shift-Space consumes keyUp and does not toggle input source")
    func handledShiftSpace() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        #expect(state.keyDown(keyCode: space, isPlainShiftSpace: true) == .requestWidthToggle)
        state.widthToggleWasHandled()
        #expect(state.keyUp(keyCode: space) == .consume)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)
    }

    @Test("Handled right Shift-Space also consumes keyUp")
    func handledRightShiftSpace() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: true)
        #expect(state.keyDown(keyCode: space, isPlainShiftSpace: true) == .requestWidthToggle)
        state.widthToggleWasHandled()
        #expect(state.keyUp(keyCode: space) == .consume)
        #expect(state.keyUp(keyCode: space) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: rightShift, isDown: false) == .pass)
    }

    @Test("Unsupported Shift-Space passes keyUp and marks Shift used")
    func unsupportedShiftSpace() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        _ = state.keyDown(keyCode: space, isPlainShiftSpace: true)
        #expect(state.keyUp(keyCode: space) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)
    }

    @Test("Shift-click does not toggle, and earlier clicks do not block a later tap")
    func pointerEvents() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, pointerEventCount: 7)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, pointerEventCount: 8) == .pass)

        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, pointerEventCount: 8)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, pointerEventCount: 8) == .toggleInputSource)
    }

    @Test("Pointer event wrap-around still counts as Shift-click")
    func pointerWrapAround() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, pointerEventCount: UInt32.max)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, pointerEventCount: 0) == .pass)
    }

    @Test("Click before second Shift press still prevents toggle")
    func clickBeforeSecondShiftPress() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, pointerEventCount: 1)
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: true, pointerEventCount: 2)
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: false, pointerEventCount: 2)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, pointerEventCount: 2) == .pass)
    }

    @Test("Releasing both Shift keys toggles only on the last unused release")
    func bothShiftsPressed() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: true)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: rightShift, isDown: false) == .toggleInputSource)
    }

    @Test("Reset and missed-event recovery")
    func missedEventRecovery() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        state.reset()
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: true) == .pass)
        _ = state.keyDown(keyCode: 4, isPlainShiftSpace: false)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)

        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .toggleInputSource)

        state.reset()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        _ = state.keyDown(keyCode: 4, isPlainShiftSpace: false)
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .toggleInputSource)
    }

    @Test("Other modifier chords do not toggle")
    func modifierChords() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true)
        state.otherModifierChanged()
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false) == .pass)

        state.reset()
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, hasOtherModifiers: true)
        expectPass(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, hasOtherModifiers: true))
    }

    private func expectPass(_ action: ShiftGestureStateMachine.Action) {
        #expect(action == .pass)
    }

    @Test("Windows-style hold duration threshold rejects long presses (> 350ms) and accepts <= 350ms")
    func holdDurationThreshold() {
        var state = ShiftGestureStateMachine()
        let threshold: UInt64 = 350_000_000

        // Exact boundary (350ms) still toggles.
        #expect(state.shiftFlagsChanged(
            keyCode: leftShift, isDown: true, timestampNanoseconds: 1_000_000_000, maxTapDurationNanoseconds: threshold
        ) == .pass)
        #expect(state.shiftFlagsChanged(
            keyCode: leftShift, isDown: false, timestampNanoseconds: 1_350_000_000, maxTapDurationNanoseconds: threshold
        ) == .toggleInputSource)

        // 351ms long hold is rejected.
        #expect(state.shiftFlagsChanged(
            keyCode: leftShift, isDown: true, timestampNanoseconds: 2_000_000_000, maxTapDurationNanoseconds: threshold
        ) == .pass)
        #expect(state.shiftFlagsChanged(
            keyCode: leftShift, isDown: false, timestampNanoseconds: 2_351_000_000, maxTapDurationNanoseconds: threshold
        ) == .pass)
    }

    @Test("Trigger side leftOnly/rightOnly ignores opposite side and rejects overlapping opposite side")
    func triggerSideSelection() {
        var state = ShiftGestureStateMachine()
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: true, triggerSide: .leftOnly)
        #expect(state.shiftFlagsChanged(keyCode: rightShift, isDown: false, triggerSide: .leftOnly) == .pass)

        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, triggerSide: .leftOnly)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, triggerSide: .leftOnly) == .toggleInputSource)

        // Pressing right Shift while left Shift is held disqualifies leftOnly tap.
        _ = state.shiftFlagsChanged(keyCode: leftShift, isDown: true, triggerSide: .leftOnly)
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: true, triggerSide: .leftOnly)
        _ = state.shiftFlagsChanged(keyCode: rightShift, isDown: false, triggerSide: .leftOnly)
        #expect(state.shiftFlagsChanged(keyCode: leftShift, isDown: false, triggerSide: .leftOnly) == .pass)
    }
}
