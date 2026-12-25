import Foundation

public struct SwitchTelemetry: Equatable, Sendable {
    public enum SwitchPath: String, Equatable, Sendable {
        case nativeHotkey = "系統熱鍵"
        case tisFast = "TIS 快速切換"
        case tisWithFocusHandoff = "TIS + 焦點刷新"
        case tisSkippedHandoff = "TIS（已保護焦點）"
        case unavailable = "切換失敗"
        case interrupted = "外部中斷"
        case cancelled = "已取消"
    }

    public enum HandoffOutcome: Equatable, Sendable {
        case notNeeded
        case nativeIndicatorSeen
        case performed
        case skipped(FocusHandoffDecision.SkipReason)
    }

    public let elapsedMilliseconds: Int
    public let path: SwitchPath
    public let handoffOutcome: HandoffOutcome
    public let sourceName: String
    public let timestamp: Date

    public init(
        elapsedMilliseconds: Int,
        path: SwitchPath,
        handoffOutcome: HandoffOutcome,
        sourceName: String,
        timestamp: Date = Date()
    ) {
        self.elapsedMilliseconds = elapsedMilliseconds
        self.path = path
        self.handoffOutcome = handoffOutcome
        self.sourceName = sourceName
        self.timestamp = timestamp
    }
}

@MainActor
public protocol InputSourceBackend: AnyObject, Sendable {
    associatedtype SourceHandle

    func currentInputSource() -> SourceHandle
    func currentASCIICapableInputSource() -> SourceHandle
    func enabledInputSource(withID id: String) -> SourceHandle?
    func fallbackNonEnglishInputSource(excluding englishID: String) -> SourceHandle?
    func sourceID(of source: SourceHandle) -> String?
    func isSelected(_ source: SourceHandle) -> Bool?
    func isASCIICapable(_ source: SourceHandle) -> Bool?
    func descriptor(for source: SourceHandle) -> InputSourceDescriptor
    func supportsPinyinWidthToggle(_ source: SourceHandle) -> Bool
    func select(_ source: SourceHandle) -> Bool
    func floatingWindowIDs(forPID pid: Int32) -> Set<UInt32>
    func frontmostApplicationPID() -> Int32?
    func focusContextSnapshot(targetPID: Int32?) -> FocusContextSnapshot
    func canUseNativeHotkeySwitch(from source: SourceHandle, to target: SourceHandle, targetPID: Int32?) -> Bool
    func postNativePreviousInputSourceHotkey() -> Bool
    func refreshFocusedInputContext(expectedTargetPID: Int32?) async throws
    func sleep(nanoseconds: UInt64) async throws
    func nowNanoseconds() -> UInt64
}

public enum InputSourceToggleResult: Equatable, Sendable {
    case switched(InputSourceDescriptor, nativeIndicatorShown: Bool)
    case interrupted(InputSourceDescriptor)
    case unavailable
    case cancelled
    case ignoredInProgress
}

@MainActor
public final class InputSourceSwitchCoordinator<Backend: InputSourceBackend> {
    public struct Configuration: Sendable {
        public let asciiPreSelectionDelayNs: UInt64
        public let cjkvPreSelectionDelayNs: UInt64
        public let confirmationPollIntervalNs: UInt64
        public let confirmationGraceDurationNs: UInt64
        public let confirmationTimeoutNs: UInt64
        public let maxReselections: Int
        public let indicatorPollIntervalNs: UInt64
        public let indicatorTimeoutNs: UInt64
        public let hotkeyTimeoutNs: UInt64
        public let systemShowsIndicator: Bool

        public init(
            asciiPreSelectionDelayNs: UInt64 = 15_000_000,
            cjkvPreSelectionDelayNs: UInt64 = 35_000_000,
            confirmationPollIntervalNs: UInt64 = 10_000_000,
            confirmationGraceDurationNs: UInt64 = 40_000_000,
            confirmationTimeoutNs: UInt64 = 220_000_000,
            maxReselections: Int = 2,
            indicatorPollIntervalNs: UInt64 = 10_000_000,
            indicatorTimeoutNs: UInt64 = 90_000_000,
            hotkeyTimeoutNs: UInt64 = 120_000_000,
            systemShowsIndicator: Bool = SystemInputSourceIndicator.isAvailable
        ) {
            self.asciiPreSelectionDelayNs = asciiPreSelectionDelayNs
            self.cjkvPreSelectionDelayNs = cjkvPreSelectionDelayNs
            self.confirmationPollIntervalNs = confirmationPollIntervalNs
            self.confirmationGraceDurationNs = confirmationGraceDurationNs
            self.confirmationTimeoutNs = confirmationTimeoutNs
            self.maxReselections = maxReselections
            self.indicatorPollIntervalNs = indicatorPollIntervalNs
            self.indicatorTimeoutNs = indicatorTimeoutNs
            self.hotkeyTimeoutNs = hotkeyTimeoutNs
            self.systemShowsIndicator = systemShowsIndicator
        }
    }

    private let backend: Backend
    private let settings: SettingsStore
    private let configuration: Configuration

    public private(set) var isSwitching = false
    public private(set) var currentSourceSupportsPinyinWidthToggle = false
    public private(set) var lastTelemetry: SwitchTelemetry?
    public private(set) var observedPreviousID: String?

    private var lastObservedCurrentID: String?
    private var changeWaiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiterID: UInt64 = 0

    public init(
        backend: Backend,
        settings: SettingsStore,
        configuration: Configuration = Configuration()
    ) {
        self.backend = backend
        self.settings = settings
        self.configuration = configuration
        _ = syncWithCurrentSource()
    }

    public var currentDescriptor: InputSourceDescriptor {
        backend.descriptor(for: backend.currentInputSource())
    }

    /// Reads one snapshot for persistence, feature detection, and UI updates.
    /// During an active transaction, persistence is deferred until commit so
    /// intermediate states cannot overwrite `lastNonEnglishSourceID`.
    public func syncWithCurrentSource(persistNonEnglish: Bool = true) -> InputSourceDescriptor {
        let current = backend.currentInputSource()
        let currentID = backend.sourceID(of: current)
        if let currentID, currentID != lastObservedCurrentID {
            if let previousID = lastObservedCurrentID, !previousID.isEmpty {
                observedPreviousID = previousID
            }
            lastObservedCurrentID = currentID
        }
        if persistNonEnglish {
            rememberCurrentSourceIfNeeded(current)
        }
        currentSourceSupportsPinyinWidthToggle = backend.supportsPinyinWidthToggle(current)
        return backend.descriptor(for: current)
    }

    /// Wakes any in-flight confirmation wait immediately when macOS posts an
    /// input-source change notification.
    public func notifyInputSourceDidChange() {
        let waiters = changeWaiters
        changeWaiters.removeAll(keepingCapacity: true)
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    /// Delays selection until the Shift-up event has propagated to the old
    /// input method, then confirms that macOS has activated the destination.
    public func toggleEnglishAndPrevious(targetPID: Int32? = nil) async -> InputSourceToggleResult {
        guard !isSwitching else { return .ignoredInProgress }
        isSwitching = true
        defer { isSwitching = false }

        let startNs = backend.nowNanoseconds()
        let current = backend.currentInputSource()
        let english = backend.currentASCIICapableInputSource()
        let startingID = backend.sourceID(of: current) ?? ""
        let englishID = backend.sourceID(of: english) ?? ""

        let target: Backend.SourceHandle
        let switchingToEnglish: Bool
        if startingID == englishID {
            guard let previous = previousNonEnglishSource(excluding: englishID) else {
                recordTelemetry(startNs: startNs, path: .unavailable, handoff: .notNeeded, sourceName: "無可用輸入法")
                return .unavailable
            }
            target = previous
            switchingToEnglish = false
        } else {
            target = english
            switchingToEnglish = true
        }

        let expectedID = backend.sourceID(of: target) ?? ""
        let indicatorPID = targetPID ?? backend.frontmostApplicationPID()
        let preDelayNs = switchingToEnglish
            ? configuration.asciiPreSelectionDelayNs
            : configuration.cjkvPreSelectionDelayNs

        do {
            try await backend.sleep(nanoseconds: preDelayNs)
            try Task.checkCancellation()

            // Zero-focus-steal fast path: native Hotkey 60 when MRU previous source matches target.
            if settings.preferNativeHotkeySwitch,
               observedPreviousID == expectedID,
               backend.canUseNativeHotkeySwitch(from: current, to: target, targetPID: targetPID),
               let hotkeyResult = try await attemptNativeHotkeySwitch(
                   target: target,
                   startingID: startingID,
                   expectedID: expectedID,
                   startNs: startNs,
                   switchingToEnglish: switchingToEnglish
               ) {
                return hotkeyResult
            }

            let preSwitchFloatingWindows = indicatorPID.map(backend.floatingWindowIDs(forPID:)) ?? []
            return try await selectAndConfirm(
                target,
                startingID: startingID,
                expectedID: expectedID,
                targetPID: targetPID,
                indicatorPID: indicatorPID,
                preSwitchFloatingWindows: preSwitchFloatingWindows,
                startNs: startNs,
                switchingToEnglish: switchingToEnglish
            )
        } catch is CancellationError {
            recordTelemetry(startNs: startNs, path: .cancelled, handoff: .notNeeded, sourceName: currentDescriptor.name)
            return .cancelled
        } catch {
            recordTelemetry(startNs: startNs, path: .unavailable, handoff: .notNeeded, sourceName: currentDescriptor.name)
            return .unavailable
        }
    }

    private func attemptNativeHotkeySwitch(
        target: Backend.SourceHandle,
        startingID: String,
        expectedID: String,
        startNs: UInt64,
        switchingToEnglish: Bool
    ) async throws -> InputSourceToggleResult? {
        guard backend.postNativePreviousInputSourceHotkey() else {
            return nil
        }
        let deadlineNs = backend.nowNanoseconds() &+ configuration.hotkeyTimeoutNs
        while true {
            try Task.checkCancellation()
            let current = backend.currentInputSource()
            let currentID = backend.sourceID(of: current)
            let decision = InputSourceSelectionPolicy.decision(
                expectedID: expectedID,
                currentID: currentID,
                isSelected: backend.isSelected(target)
            )
            if decision == .confirmed {
                if switchingToEnglish, !startingID.isEmpty {
                    settings.lastNonEnglishSourceID = startingID
                }
                let fresh = syncWithCurrentSource(persistNonEnglish: true)
                if fresh.id == expectedID {
                    recordTelemetry(startNs: startNs, path: .nativeHotkey, handoff: .notNeeded, sourceName: fresh.name)
                    return .switched(fresh, nativeIndicatorShown: configuration.systemShowsIndicator)
                }
                recordTelemetry(startNs: startNs, path: .interrupted, handoff: .notNeeded, sourceName: fresh.name)
                return .interrupted(fresh)
            }
            if let currentID, currentID != startingID, currentID != expectedID {
                // Hotkey 60 picked a different source than expected; invalidate MRU and fall back to TIS.
                observedPreviousID = nil
                return nil
            }
            let now = backend.nowNanoseconds()
            if now >= deadlineNs {
                return nil
            }
            let step = min(configuration.confirmationPollIntervalNs, deadlineNs - now)
            try await waitForChangeOrPoll(nanoseconds: step)
        }
    }

    private func rememberCurrentSourceIfNeeded(_ current: Backend.SourceHandle) {
        let english = backend.currentASCIICapableInputSource()
        guard let currentID = backend.sourceID(of: current),
              let englishID = backend.sourceID(of: english),
              currentID != englishID else { return }
        settings.lastNonEnglishSourceID = currentID
    }

    private func previousNonEnglishSource(excluding englishID: String) -> Backend.SourceHandle? {
        if let savedID = settings.lastNonEnglishSourceID,
           savedID != englishID,
           let saved = backend.enabledInputSource(withID: savedID) {
            return saved
        }
        return backend.fallbackNonEnglishInputSource(excluding: englishID)
    }

    private func selectAndConfirm(
        _ source: Backend.SourceHandle,
        startingID: String,
        expectedID: String,
        targetPID: Int32?,
        indicatorPID: Int32?,
        preSwitchFloatingWindows: Set<UInt32>,
        startNs: UInt64,
        switchingToEnglish: Bool
    ) async throws -> InputSourceToggleResult {
        var reselectionsRemaining = configuration.maxReselections
        while true {
            try Task.checkCancellation()
            guard backend.select(source) else {
                recordTelemetry(startNs: startNs, path: .unavailable, handoff: .notNeeded, sourceName: currentDescriptor.name)
                return .unavailable
            }
            let selectStartNs = backend.nowNanoseconds()
            let graceDeadlineNs = selectStartNs &+ configuration.confirmationGraceDurationNs
            let timeoutDeadlineNs = selectStartNs &+ configuration.confirmationTimeoutNs

            while true {
                try Task.checkCancellation()
                let current = backend.currentInputSource()
                let currentID = backend.sourceID(of: current)
                let decision = InputSourceSelectionPolicy.decision(
                    expectedID: expectedID,
                    currentID: currentID,
                    isSelected: backend.isSelected(source)
                )

                // A third source became active (likely user manual switch): abort without overwriting.
                if decision == .retrySelection,
                   let currentID,
                   currentID != startingID,
                   currentID != expectedID {
                    let fresh = syncWithCurrentSource(persistNonEnglish: true)
                    recordTelemetry(startNs: startNs, path: .interrupted, handoff: .notNeeded, sourceName: fresh.name)
                    return .interrupted(fresh)
                }

                let now = backend.nowNanoseconds()
                let effectiveDecision: InputSourceSelectionPolicy.Decision
                if decision == .retrySelection,
                   currentID == startingID,
                   now < graceDeadlineNs {
                    effectiveDecision = .waitForSelection
                } else {
                    effectiveDecision = decision
                }

                switch effectiveDecision {
                case .confirmed:
                    if switchingToEnglish, !startingID.isEmpty {
                        settings.lastNonEnglishSourceID = startingID
                    }
                    return try await finalizeConfirmedSelection(
                        source: source,
                        expectedID: expectedID,
                        targetPID: targetPID,
                        indicatorPID: indicatorPID,
                        preSwitchFloatingWindows: preSwitchFloatingWindows,
                        startNs: startNs
                    )
                case .waitForSelection:
                    if now >= timeoutDeadlineNs {
                        recordTelemetry(startNs: startNs, path: .unavailable, handoff: .notNeeded, sourceName: currentDescriptor.name)
                        return .unavailable
                    }
                    let step = min(configuration.confirmationPollIntervalNs, timeoutDeadlineNs - now)
                    try await waitForChangeOrPoll(nanoseconds: step)
                case .retrySelection:
                    guard reselectionsRemaining > 0 else {
                        recordTelemetry(startNs: startNs, path: .unavailable, handoff: .notNeeded, sourceName: currentDescriptor.name)
                        return .unavailable
                    }
                    reselectionsRemaining -= 1
                    break
                }
                if effectiveDecision == .retrySelection {
                    break
                }
            }
        }
    }

    private func finalizeConfirmedSelection(
        source: Backend.SourceHandle,
        expectedID: String,
        targetPID: Int32?,
        indicatorPID: Int32?,
        preSwitchFloatingWindows: Set<UInt32>,
        startNs: UInt64
    ) async throws -> InputSourceToggleResult {
        let isCJKV = backend.isASCIICapable(source) == false
        let needsIndicatorWait = (isCJKV && settings.allowFocusHandoffFallback) || settings.showCenterHUDAsFallback

        // A Latin source takes effect at once; when focus hand-off and HUD fallback
        // are off, CJKV also completes without stealing focus or waiting 90 ms.
        guard needsIndicatorWait else {
            let fresh = syncWithCurrentSource(persistNonEnglish: true)
            if fresh.id == expectedID {
                recordTelemetry(startNs: startNs, path: .tisFast, handoff: .notNeeded, sourceName: fresh.name)
                return .switched(fresh, nativeIndicatorShown: false)
            }
            recordTelemetry(startNs: startNs, path: .interrupted, handoff: .notNeeded, sourceName: fresh.name)
            return .interrupted(fresh)
        }

        let newIndicatorShown = try await waitForNewNativeIndicator(
            indicatorPID: indicatorPID,
            preSwitchWindows: preSwitchFloatingWindows
        )

        var handoffOutcome: SwitchTelemetry.HandoffOutcome = newIndicatorShown ? .nativeIndicatorSeen : .notNeeded
        var switchPath: SwitchTelemetry.SwitchPath = .tisFast

        if isCJKV, !newIndicatorShown, settings.allowFocusHandoffFallback {
            let focusContext = backend.focusContextSnapshot(targetPID: targetPID)
            switch FocusHandoffPolicy.evaluate(focusContext) {
            case .allow:
                try await backend.refreshFocusedInputContext(expectedTargetPID: targetPID)
                handoffOutcome = .performed
                switchPath = .tisWithFocusHandoff
            case .skip(let reason):
                handoffOutcome = .skipped(reason)
                switchPath = .tisSkippedHandoff
            }
        }

        try Task.checkCancellation()
        let fresh = syncWithCurrentSource(persistNonEnglish: true)
        guard fresh.id == expectedID else {
            recordTelemetry(startNs: startNs, path: .interrupted, handoff: handoffOutcome, sourceName: fresh.name)
            return .interrupted(fresh)
        }
        recordTelemetry(startNs: startNs, path: switchPath, handoff: handoffOutcome, sourceName: fresh.name)
        return .switched(fresh, nativeIndicatorShown: newIndicatorShown)
    }

    private func waitForNewNativeIndicator(
        indicatorPID: Int32?,
        preSwitchWindows: Set<UInt32>
    ) async throws -> Bool {
        guard configuration.systemShowsIndicator, let pid = indicatorPID else { return false }
        let deadlineNs = backend.nowNanoseconds() &+ configuration.indicatorTimeoutNs
        while true {
            try Task.checkCancellation()
            let currentWindows = backend.floatingWindowIDs(forPID: pid)
            if !currentWindows.subtracting(preSwitchWindows).isEmpty {
                return true
            }
            let now = backend.nowNanoseconds()
            if now >= deadlineNs {
                return false
            }
            let step = min(configuration.indicatorPollIntervalNs, deadlineNs - now)
            try await backend.sleep(nanoseconds: step)
        }
    }

    private func waitForChangeOrPoll(nanoseconds: UInt64) async throws {
        try Task.checkCancellation()
        nextWaiterID &+= 1
        let waiterID = nextWaiterID

        let timerTask = Task { @MainActor [weak self] in
            try? await self?.backend.sleep(nanoseconds: nanoseconds)
            self?.resumeWaiter(id: waiterID)
        }
        defer { timerTask.cancel() }

        try await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                changeWaiters[waiterID] = continuation
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeWaiter(id: waiterID)
            }
        }
    }

    private func resumeWaiter(id: UInt64) {
        changeWaiters.removeValue(forKey: id)?.resume()
    }

    private func recordTelemetry(
        startNs: UInt64,
        path: SwitchTelemetry.SwitchPath,
        handoff: SwitchTelemetry.HandoffOutcome,
        sourceName: String
    ) {
        let endNs = backend.nowNanoseconds()
        let elapsedMs = endNs >= startNs ? Int((endNs - startNs) / 1_000_000) : 0
        lastTelemetry = SwitchTelemetry(
            elapsedMilliseconds: elapsedMs,
            path: path,
            handoffOutcome: handoff,
            sourceName: sourceName
        )
    }
}
