public enum ShiftTriggerSide: String, CaseIterable, Equatable, Sendable {
    case either
    case leftOnly
    case rightOnly

    public func matches(keyCode: UInt16) -> Bool {
        switch self {
        case .either:
            return keyCode == ShiftGestureStateMachine.leftShiftKeyCode
                || keyCode == ShiftGestureStateMachine.rightShiftKeyCode
        case .leftOnly:
            return keyCode == ShiftGestureStateMachine.leftShiftKeyCode
        case .rightOnly:
            return keyCode == ShiftGestureStateMachine.rightShiftKeyCode
        }
    }
}

/// Pure state machine for recognizing a Windows-style Shift tap (short press
/// without typing, chords, clicks, or scrolls) and Shift-Space.
public struct ShiftGestureStateMachine: Sendable {
    public static let leftShiftKeyCode: UInt16 = 56
    public static let rightShiftKeyCode: UInt16 = 60
    public static let defaultMaxTapDurationNanoseconds: UInt64 = 350_000_000

    public enum Action: Equatable, Sendable {
        case pass
        case consume
        case toggleInputSource
        case requestWidthToggle
    }

    private var pressedShiftKeys: Set<UInt16> = []
    private var shiftWasUsed = false
    private var pointerEventCountAtPress: UInt32 = 0
    private var firstPressTimestamp: UInt64?
    private var consumeNextSpaceKeyUp = false

    public init() {}

    public var hasPressedShiftKeys: Bool {
        !pressedShiftKeys.isEmpty
    }

    /// `isDown` comes from the event's flags rather than from alternating
    /// presses, so one missed event cannot invert the state and make every
    /// Shift press look like a release. `pointerEventCount` is any counter
    /// that grows with each click or scroll; a change while Shift is held
    /// means Shift-click or Shift-scroll, which is not a tap.
    public mutating func shiftFlagsChanged(
        keyCode: UInt16,
        isDown: Bool,
        hasOtherModifiers: Bool = false,
        pointerEventCount: UInt32 = 0,
        timestampNanoseconds: UInt64 = 0,
        triggerSide: ShiftTriggerSide = .either,
        maxTapDurationNanoseconds: UInt64? = nil
    ) -> Action {
        guard isDown else {
            // A release whose press was never seen is not a tap.
            guard pressedShiftKeys.remove(keyCode) != nil else { return .pass }
            if hasOtherModifiers || pointerEventCount != pointerEventCountAtPress {
                shiftWasUsed = true
            }
            if !triggerSide.matches(keyCode: keyCode) {
                shiftWasUsed = true
            }
            if let maxDuration = maxTapDurationNanoseconds,
               let start = firstPressTimestamp {
                if timestampNanoseconds < start || (timestampNanoseconds - start) > maxDuration {
                    shiftWasUsed = true
                }
            }
            guard pressedShiftKeys.isEmpty else { return .pass }

            let shouldToggle = !shiftWasUsed
            shiftWasUsed = false
            firstPressTimestamp = nil
            return shouldToggle ? .toggleInputSource : .pass
        }

        // Ignoring this key also recovers from its own missed release.
        if pressedShiftKeys.subtracting([keyCode]).isEmpty {
            shiftWasUsed = false
            pointerEventCountAtPress = pointerEventCount
            if !pressedShiftKeys.contains(keyCode) {
                firstPressTimestamp = timestampNanoseconds
            }
        }
        pressedShiftKeys.insert(keyCode)
        if hasOtherModifiers || !triggerSide.matches(keyCode: keyCode) {
            shiftWasUsed = true
        }
        return .pass
    }

    public mutating func otherModifierChanged() {
        if !pressedShiftKeys.isEmpty {
            shiftWasUsed = true
        }
    }

    public mutating func keyDown(keyCode: UInt16, isPlainShiftSpace: Bool) -> Action {
        if keyCode == 49, !pressedShiftKeys.isEmpty, isPlainShiftSpace {
            shiftWasUsed = true
            return .requestWidthToggle
        }

        if !pressedShiftKeys.isEmpty {
            shiftWasUsed = true
        }
        return .pass
    }

    public mutating func widthToggleWasHandled() {
        consumeNextSpaceKeyUp = true
    }

    public mutating func keyUp(keyCode: UInt16) -> Action {
        if keyCode == 49, consumeNextSpaceKeyUp {
            consumeNextSpaceKeyUp = false
            return .consume
        }
        return .pass
    }

    public mutating func reset() {
        pressedShiftKeys.removeAll(keepingCapacity: true)
        shiftWasUsed = false
        firstPressTimestamp = nil
        consumeNextSpaceKeyUp = false
    }
}
