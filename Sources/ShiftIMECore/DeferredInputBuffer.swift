/// Buffers keystrokes held while an input-source switch is confirmed, preserving
/// order and routing them back to the application they were typed in.
public struct DeferredInputBuffer<Event> {
    public struct ReleaseBatch {
        public enum Destination: Equatable, Sendable {
            case currentApp
            case specificApp(Int32)
        }

        public let events: [Event]
        public let destination: Destination

        public init(events: [Event], destination: Destination) {
            self.events = events
            self.destination = destination
        }
    }

    public struct HeldShift {
        public let keyCode: UInt16
        public let event: Event

        public init(keyCode: UInt16, event: Event) {
            self.keyCode = keyCode
            self.event = event
        }
    }

    public struct FinishOutcome {
        public let batch: ReleaseBatch?
        public let heldShifts: [HeldShift]

        public init(batch: ReleaseBatch?, heldShifts: [HeldShift] = []) {
            self.batch = batch
            self.heldShifts = heldShifts
        }
    }

    struct Entry {
        let event: Event
        let keyCode: UInt16
        let isRelease: Bool
        var shiftCandidateID: UInt64?
    }

    private var entries: [Entry]?
    private var deferredKeyDownCounts: [UInt16: Int] = [:]
    private var targetPID: Int32?
    public private(set) var generation: UInt64 = 0

    public init() {}

    public var isDeferring: Bool {
        entries != nil
    }

    /// Starts buffering if idle, returning a generation token for timeout guards.
    /// Returns `nil` when already deferring.
    public mutating func begin(targetPID: Int32?) -> UInt64? {
        guard entries == nil else { return nil }
        entries = []
        self.targetPID = targetPID
        generation &+= 1
        return generation
    }

    /// Holds plain text keys and Shift. A shortcut passes at once while
    /// nothing is held, so it is never delayed; once text is held, the
    /// shortcut is held behind it, otherwise Cmd+A or Cmd+Return would act
    /// before the text typed just ahead of it arrives.
    public mutating func deferIfNeeded(
        _ event: Event,
        keyCode: UInt16,
        isRelease: Bool,
        hasShortcutModifiers: Bool,
        shiftCandidateID: UInt64? = nil
    ) -> Bool {
        guard entries != nil else { return false }
        if isRelease {
            guard let count = deferredKeyDownCounts[keyCode], count > 0 else { return false }
            if count == 1 {
                deferredKeyDownCounts.removeValue(forKey: keyCode)
            } else {
                deferredKeyDownCounts[keyCode] = count - 1
            }
            entries?.append(Entry(event: event, keyCode: keyCode, isRelease: true, shiftCandidateID: shiftCandidateID))
            return true
        }

        if hasShortcutModifiers, entries?.isEmpty ?? true {
            return false
        }
        deferredKeyDownCounts[keyCode, default: 0] += 1
        entries?.append(Entry(event: event, keyCode: keyCode, isRelease: false, shiftCandidateID: shiftCandidateID))
        return true
    }

    /// Marks any buffered Shift-down candidates as used (e.g. Shift+A or Shift+Click),
    /// ensuring they will never be stripped as a bare duplicate Shift tap.
    public mutating func markPendingShiftCandidatesAsUsed() {
        guard entries != nil else { return }
        for index in entries!.indices {
            entries![index].shiftCandidateID = nil
        }
    }

    /// Removes all unused duplicate Shift entries matching `id` (covering
    /// overlapping Left+Right Shift taps) and rebuilds key-down balance counts.
    @discardableResult
    public mutating func cancelShiftCandidate(id: UInt64) -> Bool {
        guard let currentEntries = entries else { return false }
        let originalCount = currentEntries.count
        let remaining = currentEntries.filter { $0.shiftCandidateID != id }
        guard remaining.count != originalCount else {
            return false
        }
        entries = remaining
        var rebuiltCounts: [UInt16: Int] = [:]
        for entry in remaining {
            if entry.isRelease {
                if let count = rebuiltCounts[entry.keyCode], count > 1 {
                    rebuiltCounts[entry.keyCode] = count - 1
                } else {
                    rebuiltCounts.removeValue(forKey: entry.keyCode)
                }
            } else {
                rebuiltCounts[entry.keyCode, default: 0] += 1
            }
        }
        deferredKeyDownCounts = rebuiltCounts
        return true
    }

    /// Releases buffered keystrokes, or drops them if focus moved to another app
    /// and the original target process no longer exists.
    public mutating func finish(
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool,
        activeShiftGestureID: UInt64? = nil
    ) -> FinishOutcome {
        var pending = entries ?? []
        let target = targetPID
        entries = nil
        targetPID = nil
        deferredKeyDownCounts.removeAll(keepingCapacity: true)

        var heldShifts: [HeldShift] = []
        if let gid = activeShiftGestureID {
            var unpairedByKeyCode: [UInt16: HeldShift] = [:]
            var order: [UInt16] = []
            for entry in pending where entry.shiftCandidateID == gid {
                if entry.isRelease {
                    unpairedByKeyCode.removeValue(forKey: entry.keyCode)
                } else {
                    if unpairedByKeyCode[entry.keyCode] == nil {
                        order.append(entry.keyCode)
                    }
                    unpairedByKeyCode[entry.keyCode] = HeldShift(keyCode: entry.keyCode, event: entry.event)
                }
            }
            heldShifts = order.compactMap { unpairedByKeyCode[$0] }
            pending.removeAll { $0.shiftCandidateID == gid }
        } else if let last = pending.last, !last.isRelease, last.shiftCandidateID != nil {
            pending.removeLast()
            heldShifts = [HeldShift(keyCode: last.keyCode, event: last.event)]
        }

        guard !pending.isEmpty else {
            return FinishOutcome(batch: nil, heldShifts: heldShifts)
        }

        let events = pending.map(\.event)
        let focusMoved = target != nil && target != frontmostPID
        if focusMoved, let target {
            guard isProcessAlive(target) else {
                return FinishOutcome(batch: nil, heldShifts: heldShifts)
            }
            return FinishOutcome(
                batch: ReleaseBatch(events: events, destination: .specificApp(target)),
                heldShifts: heldShifts
            )
        }
        return FinishOutcome(
            batch: ReleaseBatch(events: events, destination: .currentApp),
            heldShifts: heldShifts
        )
    }

    public mutating func finishIfMatching(
        generation expectedGeneration: UInt64,
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool,
        activeShiftGestureID: UInt64? = nil
    ) -> FinishOutcome {
        guard generation == expectedGeneration, isDeferring else {
            return FinishOutcome(batch: nil, heldShifts: [])
        }
        return finish(
            frontmostPID: frontmostPID,
            isProcessAlive: isProcessAlive,
            activeShiftGestureID: activeShiftGestureID
        )
    }

    /// Another app came to the front: keystrokes typed from now on are for
    /// it, so the held ones are released at once to the app they came from.
    /// ShiftIME briefly activates itself and then the original app to make
    /// the new source take effect; that hand-off is not a user's app change.
    public mutating func handleFrontmostApplicationChange(
        to pid: Int32?,
        ownPID: Int32,
        frontmostPID: Int32?,
        isProcessAlive: (Int32) -> Bool,
        activeShiftGestureID: UInt64? = nil
    ) -> FinishOutcome? {
        guard isDeferring, pid != ownPID, pid != targetPID else { return nil }
        generation &+= 1
        return finish(
            frontmostPID: frontmostPID,
            isProcessAlive: isProcessAlive,
            activeShiftGestureID: activeShiftGestureID
        )
    }
}

extension DeferredInputBuffer: Sendable where Event: Sendable {}
extension DeferredInputBuffer.Entry: Sendable where Event: Sendable {}
extension DeferredInputBuffer.ReleaseBatch: Equatable where Event: Equatable {}
extension DeferredInputBuffer.ReleaseBatch: Sendable where Event: Sendable {}
extension DeferredInputBuffer.HeldShift: Equatable where Event: Equatable {}
extension DeferredInputBuffer.HeldShift: Sendable where Event: Sendable {}
extension DeferredInputBuffer.FinishOutcome: Equatable where Event: Equatable {}
extension DeferredInputBuffer.FinishOutcome: Sendable where Event: Sendable {}
