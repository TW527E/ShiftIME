/// Unifies gesture recognition, active switch transaction ownership, and
/// keystroke buffering so duplicate bare Shift taps during an active switch
/// are absorbed rather than replayed into the destination input method.
public struct KeyboardEventRouter<Event> {
    public enum EventDirective {
        case pass
        case consume
        case startSwitch(token: UInt64)
        case triggerWidthToggle
        case flushPendingShiftsAndPass([Event])
    }

    public struct TerminationResult {
        public let cancelledToken: UInt64?
        public let batch: DeferredInputBuffer<Event>.ReleaseBatch?

        public init(cancelledToken: UInt64?, batch: DeferredInputBuffer<Event>.ReleaseBatch?) {
            self.cancelledToken = cancelledToken
            self.batch = batch
        }
    }

    private var state = ShiftGestureStateMachine()
    private var buffer = DeferredInputBuffer<Event>()
    public private(set) var activeSwitchToken: UInt64?
    private var nextShiftCandidateID: UInt64 = 0
    private var activeShiftGestureID: UInt64?
    private var pendingCrossDrainShifts: [DeferredInputBuffer<Event>.HeldShift] = []

    public init() {}

    public var isSwitching: Bool {
        activeSwitchToken != nil
    }

    public mutating func handleShiftFlagsChanged(
        event: Event,
        keyCode: UInt16,
        isDown: Bool,
        hasOtherModifiers: Bool,
        pointerEventCount: UInt32,
        timestampNanoseconds: UInt64 = 0,
        triggerSide: ShiftTriggerSide = .either,
        maxTapDurationNanoseconds: UInt64? = nil,
        isSecureInput: Bool,
        isShiftToggleEnabled: Bool,
        isShiftBypassed: Bool,
        targetPID: Int32?
    ) -> EventDirective {
        let action = state.shiftFlagsChanged(
            keyCode: keyCode,
            isDown: isDown,
            hasOtherModifiers: hasOtherModifiers,
            pointerEventCount: pointerEventCount,
            timestampNanoseconds: timestampNanoseconds,
            triggerSide: triggerSide,
            maxTapDurationNanoseconds: maxTapDurationNanoseconds
        )

        if activeSwitchToken == nil {
            if !pendingCrossDrainShifts.isEmpty {
                if !isDown {
                    if action == .toggleInputSource, !isSecureInput, isShiftToggleEnabled, !isShiftBypassed {
                        pendingCrossDrainShifts.removeAll(keepingCapacity: true)
                        return .consume
                    }
                    if state.hasPressedShiftKeys,
                       let idx = pendingCrossDrainShifts.firstIndex(where: { $0.keyCode == keyCode }) {
                        pendingCrossDrainShifts.remove(at: idx)
                        return .consume
                    }
                    if !state.hasPressedShiftKeys {
                        let events = pendingCrossDrainShifts.map(\.event)
                        pendingCrossDrainShifts.removeAll(keepingCapacity: true)
                        return .flushPendingShiftsAndPass(events)
                    }
                } else if hasOtherModifiers {
                    let events = pendingCrossDrainShifts.map(\.event)
                    pendingCrossDrainShifts.removeAll(keepingCapacity: true)
                    return .flushPendingShiftsAndPass(events)
                }
            }

            if action == .toggleInputSource, !isSecureInput, isShiftToggleEnabled, !isShiftBypassed {
                guard let token = buffer.begin(targetPID: targetPID) else { return .pass }
                activeSwitchToken = token
                return .startSwitch(token: token)
            }
            return .pass
        }

        // Active switch in progress: buffer events and suppress duplicate bare Shift taps
        // (including overlapping Left+Right Shift taps).
        if isDown {
            let canSuppressBareTap = isShiftToggleEnabled
                && !isShiftBypassed
                && !isSecureInput
                && !hasOtherModifiers
                && triggerSide.matches(keyCode: keyCode)
            let candidateID: UInt64?
            if canSuppressBareTap {
                if let existingID = activeShiftGestureID {
                    candidateID = existingID
                } else {
                    nextShiftCandidateID &+= 1
                    let id = nextShiftCandidateID
                    activeShiftGestureID = id
                    candidateID = id
                }
            } else {
                buffer.markPendingShiftCandidatesAsUsed()
                activeShiftGestureID = nil
                candidateID = nil
            }
            return buffer.deferIfNeeded(
                event,
                keyCode: keyCode,
                isRelease: false,
                hasShortcutModifiers: hasOtherModifiers,
                shiftCandidateID: candidateID
            ) ? .consume : .pass
        }

        if action == .toggleInputSource, !isSecureInput, isShiftToggleEnabled, !isShiftBypassed, let gid = activeShiftGestureID {
            activeShiftGestureID = nil
            _ = buffer.cancelShiftCandidate(id: gid)
            return .consume
        }

        if !state.hasPressedShiftKeys {
            buffer.markPendingShiftCandidatesAsUsed()
            activeShiftGestureID = nil
        }

        if buffer.deferIfNeeded(
            event,
            keyCode: keyCode,
            isRelease: true,
            hasShortcutModifiers: hasOtherModifiers,
            shiftCandidateID: activeShiftGestureID
        ) {
            return .consume
        }
        return .pass
    }

    public mutating func handleOtherModifierChanged() -> EventDirective {
        state.otherModifierChanged()
        if activeSwitchToken != nil {
            buffer.markPendingShiftCandidatesAsUsed()
            activeShiftGestureID = nil
            return .pass
        }
        if !pendingCrossDrainShifts.isEmpty {
            let events = pendingCrossDrainShifts.map(\.event)
            pendingCrossDrainShifts.removeAll(keepingCapacity: true)
            return .flushPendingShiftsAndPass(events)
        }
        return .pass
    }

    public mutating func handleKeyDown(
        event: Event,
        keyCode: UInt16,
        isPlainShiftSpace: Bool,
        hasShortcutModifiers: Bool,
        isWidthToggleEligible: Bool
    ) -> EventDirective {
        let action = state.keyDown(keyCode: keyCode, isPlainShiftSpace: isPlainShiftSpace)

        if activeSwitchToken == nil {
            if !pendingCrossDrainShifts.isEmpty {
                let events = pendingCrossDrainShifts.map(\.event)
                pendingCrossDrainShifts.removeAll(keepingCapacity: true)
                return .flushPendingShiftsAndPass(events)
            }
            if action == .requestWidthToggle, isWidthToggleEligible {
                state.widthToggleWasHandled()
                return .triggerWidthToggle
            }
            return .pass
        }

        buffer.markPendingShiftCandidatesAsUsed()
        activeShiftGestureID = nil
        if buffer.deferIfNeeded(
            event,
            keyCode: keyCode,
            isRelease: false,
            hasShortcutModifiers: hasShortcutModifiers
        ) {
            return .consume
        }
        return .pass
    }

    public mutating func handleKeyUp(
        event: Event,
        keyCode: UInt16,
        hasShortcutModifiers: Bool
    ) -> EventDirective {
        if state.keyUp(keyCode: keyCode) == .consume {
            return .consume
        }
        if activeSwitchToken != nil,
           buffer.deferIfNeeded(
               event,
               keyCode: keyCode,
               isRelease: true,
               hasShortcutModifiers: hasShortcutModifiers
           ) {
            return .consume
        }
        return .pass
    }

    public mutating func finishSwitch(
        token: UInt64,
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool
    ) -> DeferredInputBuffer<Event>.ReleaseBatch? {
        guard activeSwitchToken == token else { return nil }
        let gestureID = activeShiftGestureID
        activeSwitchToken = nil
        activeShiftGestureID = nil
        let outcome = buffer.finishIfMatching(
            generation: token,
            frontmostPID: frontmostPID,
            isProcessAlive: isProcessAlive,
            activeShiftGestureID: gestureID
        )
        pendingCrossDrainShifts = outcome.heldShifts
        return outcome.batch
    }

    public mutating func handleFrontmostApplicationChange(
        to pid: Int32?,
        ownPID: Int32,
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool
    ) -> TerminationResult? {
        guard let outcome = buffer.handleFrontmostApplicationChange(
            to: pid,
            ownPID: ownPID,
            frontmostPID: frontmostPID,
            isProcessAlive: isProcessAlive,
            activeShiftGestureID: activeShiftGestureID
        ) else {
            return nil
        }
        let cancelled = activeSwitchToken
        activeSwitchToken = nil
        activeShiftGestureID = nil
        pendingCrossDrainShifts = outcome.heldShifts
        return TerminationResult(cancelledToken: cancelled, batch: outcome.batch)
    }

    public mutating func handleTapDisabled(
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool
    ) -> TerminationResult {
        reset(frontmostPID: frontmostPID, isProcessAlive: isProcessAlive)
    }

    public mutating func reset(
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool
    ) -> TerminationResult {
        state.reset()
        let cancelled = activeSwitchToken
        activeSwitchToken = nil
        activeShiftGestureID = nil
        pendingCrossDrainShifts.removeAll(keepingCapacity: true)
        let outcome = buffer.finish(frontmostPID: frontmostPID, isProcessAlive: isProcessAlive)
        return TerminationResult(cancelledToken: cancelled, batch: outcome.batch)
    }
}

extension KeyboardEventRouter: Sendable where Event: Sendable {}
extension KeyboardEventRouter.EventDirective: Equatable where Event: Equatable {}
extension KeyboardEventRouter.EventDirective: Sendable where Event: Sendable {}
extension KeyboardEventRouter.TerminationResult: Equatable where Event: Equatable {}
extension KeyboardEventRouter.TerminationResult: Sendable where Event: Sendable {}
