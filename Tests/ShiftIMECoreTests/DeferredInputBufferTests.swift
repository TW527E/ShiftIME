import ShiftIMECore
import Testing

@Suite("DeferredInputBuffer")
struct DeferredInputBufferTests {
    private struct FakeEvent: Equatable, Sendable {
        let name: String
    }

    @Test("Idle buffer does not defer events")
    func idlePassesThrough() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        #expect(!buffer.isDeferring)
        let deferred = buffer.deferIfNeeded(FakeEvent(name: "a-down"), keyCode: 0, isRelease: false, hasShortcutModifiers: false)
        #expect(!deferred)
        let outcome = buffer.finish(frontmostPID: 100, isProcessAlive: { _ in true })
        #expect(outcome.batch == nil)
        #expect(outcome.heldShifts.isEmpty)
    }

    @Test("Nested begin returns nil without resetting active buffer")
    func nestedBeginIgnored() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        let first = buffer.begin(targetPID: 100)
        #expect(first != nil)
        let deferred = buffer.deferIfNeeded(FakeEvent(name: "a-down"), keyCode: 0, isRelease: false, hasShortcutModifiers: false)
        #expect(deferred)
        let second = buffer.begin(targetPID: 200)
        #expect(second == nil)
        let outcome = buffer.finish(frontmostPID: 100, isProcessAlive: { _ in true })
        #expect(outcome.batch?.events == [FakeEvent(name: "a-down")])
        #expect(outcome.batch?.destination == .currentApp)
    }

    @Test("Shortcut passes when empty, defers behind buffered keys, and tracks press counts for keyUp")
    func shortcutOrderingAndReleaseCounts() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        _ = buffer.begin(targetPID: 100)

        let cmdA = buffer.deferIfNeeded(FakeEvent(name: "cmd-a"), keyCode: 0, isRelease: false, hasShortcutModifiers: true)
        #expect(!cmdA)

        let shiftDown = buffer.deferIfNeeded(FakeEvent(name: "shift-down"), keyCode: 56, isRelease: false, hasShortcutModifiers: false)
        #expect(shiftDown)
        let aDown = buffer.deferIfNeeded(FakeEvent(name: "a-down"), keyCode: 0, isRelease: false, hasShortcutModifiers: false)
        #expect(aDown)
        let cmdRet = buffer.deferIfNeeded(FakeEvent(name: "cmd-ret"), keyCode: 36, isRelease: false, hasShortcutModifiers: true)
        #expect(cmdRet)
        let otherUp = buffer.deferIfNeeded(FakeEvent(name: "other-up"), keyCode: 99, isRelease: true, hasShortcutModifiers: false)
        #expect(!otherUp)
        let aUp = buffer.deferIfNeeded(FakeEvent(name: "a-up"), keyCode: 0, isRelease: true, hasShortcutModifiers: false)
        #expect(aUp)
        // A stray second keyUp for keyCode 0 must NOT be buffered once its count is 0.
        let strayUp = buffer.deferIfNeeded(FakeEvent(name: "stray-a-up"), keyCode: 0, isRelease: true, hasShortcutModifiers: false)
        #expect(!strayUp)

        let outcome = buffer.finish(frontmostPID: 100, isProcessAlive: { _ in true })
        #expect(outcome.batch?.events.map(\.name) == ["shift-down", "a-down", "cmd-ret", "a-up"])
        #expect(outcome.batch?.destination == .currentApp)
    }

    @Test("cancelShiftCandidate removes unused bare Shift-down without affecting used Shift")
    func cancelShiftCandidate() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        _ = buffer.begin(targetPID: 100)

        _ = buffer.deferIfNeeded(FakeEvent(name: "shift-1"), keyCode: 56, isRelease: false, hasShortcutModifiers: false, shiftCandidateID: 1)
        let firstCancelled = buffer.cancelShiftCandidate(id: 1)
        #expect(firstCancelled)
        let secondCancelled = buffer.cancelShiftCandidate(id: 1)
        #expect(!secondCancelled)

        _ = buffer.deferIfNeeded(FakeEvent(name: "shift-2"), keyCode: 56, isRelease: false, hasShortcutModifiers: false, shiftCandidateID: 2)
        buffer.markPendingShiftCandidatesAsUsed()
        let usedCancelled = buffer.cancelShiftCandidate(id: 2)
        #expect(!usedCancelled)

        let outcome = buffer.finish(frontmostPID: 100, isProcessAlive: { _ in true })
        #expect(outcome.batch?.events.map(\.name) == ["shift-2"])
        #expect(outcome.heldShifts.isEmpty)
    }

    @Test("Still-held undecided Shift-down at tail is extracted as heldShift on finish")
    func heldCrossDrainShiftExtraction() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        _ = buffer.begin(targetPID: 100)
        _ = buffer.deferIfNeeded(FakeEvent(name: "n-down"), keyCode: 45, isRelease: false, hasShortcutModifiers: false)
        _ = buffer.deferIfNeeded(FakeEvent(name: "shift-2"), keyCode: 56, isRelease: false, hasShortcutModifiers: false, shiftCandidateID: 7)

        let outcome = buffer.finish(frontmostPID: 100, isProcessAlive: { _ in true })
        #expect(outcome.batch?.events.map(\.name) == ["n-down"])
        #expect(outcome.heldShifts == [DeferredInputBuffer.HeldShift(keyCode: 56, event: FakeEvent(name: "shift-2"))])
    }

    @Test("Focus moved to another alive app targets original PID; dead app drops events")
    func focusMovedRouting() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        _ = buffer.begin(targetPID: 42)
        _ = buffer.deferIfNeeded(FakeEvent(name: "a-down"), keyCode: 0, isRelease: false, hasShortcutModifiers: false)

        let movedOutcome = buffer.finish(frontmostPID: 99, isProcessAlive: { $0 == 42 })
        #expect(movedOutcome.batch == DeferredInputBuffer.ReleaseBatch(events: [FakeEvent(name: "a-down")], destination: .specificApp(42)))

        _ = buffer.begin(targetPID: 42)
        _ = buffer.deferIfNeeded(FakeEvent(name: "b-down"), keyCode: 11, isRelease: false, hasShortcutModifiers: false)
        let deadOutcome = buffer.finish(frontmostPID: 99, isProcessAlive: { _ in false })
        #expect(deadOutcome.batch == nil)
    }

    @Test("Frontmost app change ignores own PID and target PID, flushes on other app")
    func frontmostAppChange() {
        var buffer = DeferredInputBuffer<FakeEvent>()
        guard let gen = buffer.begin(targetPID: 42) else {
            Issue.record("Expected generation")
            return
        }
        _ = buffer.deferIfNeeded(FakeEvent(name: "a-down"), keyCode: 0, isRelease: false, hasShortcutModifiers: false)

        let ownChange = buffer.handleFrontmostApplicationChange(to: 1, ownPID: 1, frontmostPID: 1, isProcessAlive: { _ in true })
        #expect(ownChange == nil)
        let targetChange = buffer.handleFrontmostApplicationChange(to: 42, ownPID: 1, frontmostPID: 42, isProcessAlive: { _ in true })
        #expect(targetChange == nil)
        #expect(buffer.isDeferring)

        let flushed = buffer.handleFrontmostApplicationChange(to: 99, ownPID: 1, frontmostPID: 99, isProcessAlive: { $0 == 42 })
        #expect(flushed?.batch == DeferredInputBuffer.ReleaseBatch(events: [FakeEvent(name: "a-down")], destination: .specificApp(42)))
        #expect(!buffer.isDeferring)
        let stale = buffer.finishIfMatching(generation: gen, frontmostPID: 99, isProcessAlive: { _ in true })
        #expect(stale.batch == nil)
    }
}
