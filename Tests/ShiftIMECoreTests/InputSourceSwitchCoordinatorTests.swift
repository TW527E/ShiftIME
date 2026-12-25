import Foundation
import ShiftIMECore
import Testing

@MainActor
private final class ControllableInputSourceBackend: InputSourceBackend {
    typealias SourceHandle = String

    var currentID: String
    var englishID: String = "com.apple.keylayout.ABC"
    var enabledSources: [String: InputSourceDescriptor]
    var selectedStates: [String: Bool] = [:]
    var asciiCapableStates: [String: Bool] = [:]
    var selectHandler: ((String, Int) -> Bool)?
    var currentIDSequenceOnPoll: [String] = []
    var selectedStateSequenceOnPoll: [Bool?] = []
    var floatingWindowsSequence: [Set<UInt32>] = [[]]
    var frontmostPID: Int32? = 100
    var frontmostBundleID: String? = "com.apple.TextEdit"
    var ancestorRoles: [String] = []
    var focusedRole: String? = "AXTextArea"
    var focusedSubrole: String?
    var textStatus: FocusedTextStatus = .nonEditable
    var nativeHotkeyEligible = false
    var nativeHotkeyHandler: (() -> Bool)?
    var simulatedNowNs: UInt64 = 1_000_000_000

    private(set) var selectCalls: [String] = []
    private(set) var sleepCalls: [UInt64] = []
    private(set) var refreshFocusCalls = 0
    private(set) var nativeHotkeyCalls = 0
    private var pollIndex = 0
    private var floatingPollIndex = 0

    var suspendOnSleepCallNumber: Int?
    var onSleepSuspended: (() -> Void)?
    private var sleepContinuation: CheckedContinuation<Void, Error>?

    init(
        currentID: String,
        enabledSources: [String: InputSourceDescriptor]
    ) {
        self.currentID = currentID
        self.enabledSources = enabledSources
    }

    func resumeSuspendedSleep() {
        sleepContinuation?.resume()
        sleepContinuation = nil
    }

    func currentInputSource() -> String { currentID }
    func currentASCIICapableInputSource() -> String { englishID }
    func enabledInputSource(withID id: String) -> String? {
        enabledSources[id] != nil ? id : nil
    }
    func fallbackNonEnglishInputSource(excluding englishID: String) -> String? {
        enabledSources.values.first {
            $0.id != englishID && $0.languages.contains(where: { $0.lowercased().hasPrefix("zh") })
        }?.id
    }
    func sourceID(of source: String) -> String? { source }
    func isSelected(_ source: String) -> Bool? {
        if pollIndex < selectedStateSequenceOnPoll.count {
            return selectedStateSequenceOnPoll[pollIndex]
        }
        return selectedStates[source] ?? true
    }
    func isASCIICapable(_ source: String) -> Bool? {
        asciiCapableStates[source] ?? (source == englishID)
    }
    func descriptor(for source: String) -> InputSourceDescriptor {
        enabledSources[source] ?? InputSourceDescriptor(id: source, name: source, languages: [])
    }
    func supportsPinyinWidthToggle(_ source: String) -> Bool {
        let desc = descriptor(for: source)
        return PinyinInputSourceClassifier.isApplePinyin(id: desc.id, localizedName: desc.name)
    }
    func select(_ source: String) -> Bool {
        selectCalls.append(source)
        let callNumber = selectCalls.count
        if let selectHandler {
            return selectHandler(source, callNumber)
        }
        currentID = source
        selectedStates[source] = true
        return true
    }
    func floatingWindowIDs(forPID pid: Int32) -> Set<UInt32> {
        defer { floatingPollIndex += 1 }
        if floatingPollIndex < floatingWindowsSequence.count {
            return floatingWindowsSequence[floatingPollIndex]
        }
        return floatingWindowsSequence.last ?? []
    }
    func frontmostApplicationPID() -> Int32? { frontmostPID }
    func focusContextSnapshot(targetPID: Int32?) -> FocusContextSnapshot {
        FocusContextSnapshot(
            targetPID: targetPID,
            frontmostPID: frontmostPID,
            frontmostBundleID: frontmostBundleID,
            focusedElementPID: frontmostPID,
            focusedRole: focusedRole,
            focusedSubrole: focusedSubrole,
            ancestorRoles: ancestorRoles,
            textStatus: textStatus
        )
    }
    func canUseNativeHotkeySwitch(from source: String, to target: String, targetPID: Int32?) -> Bool {
        nativeHotkeyEligible
    }
    func postNativePreviousInputSourceHotkey() -> Bool {
        nativeHotkeyCalls += 1
        return nativeHotkeyHandler?() ?? false
    }
    func refreshFocusedInputContext(expectedTargetPID: Int32?) async throws {
        try Task.checkCancellation()
        refreshFocusCalls += 1
    }
    func nowNanoseconds() -> UInt64 {
        simulatedNowNs
    }
    func sleep(nanoseconds: UInt64) async throws {
        try Task.checkCancellation()
        sleepCalls.append(nanoseconds)
        simulatedNowNs &+= nanoseconds
        let callNumber = sleepCalls.count
        if callNumber == suspendOnSleepCallNumber {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.sleepContinuation = continuation
                    self.onSleepSuspended?()
                }
            } onCancel: {
                Task { @MainActor in
                    self.sleepContinuation?.resume(throwing: CancellationError())
                    self.sleepContinuation = nil
                }
            }
        }
        if pollIndex < currentIDSequenceOnPoll.count {
            currentID = currentIDSequenceOnPoll[pollIndex]
        }
        pollIndex += 1
    }
}

@MainActor
@Suite("InputSourceSwitchCoordinator")
struct InputSourceSwitchCoordinatorTests {
    private let english = InputSourceDescriptor(id: "com.apple.keylayout.ABC", name: "ABC", languages: ["en"])
    private let pinyin = InputSourceDescriptor(id: "com.apple.inputmethod.TCIM.Pinyin", name: "Pinyin – Traditional", languages: ["zh-Hant"])
    private let scim = InputSourceDescriptor(id: "com.apple.inputmethod.SCIM.ITABC", name: "Pinyin – Simplified", languages: ["zh-Hans"])
    private let zhuyin = InputSourceDescriptor(id: "com.apple.inputmethod.TCIM.Zhuyin", name: "Zhuyin", languages: ["zh-Hant"])

    private func makeSettings() -> (SettingsStore, () -> Void) {
        let suiteName = "ShiftIMECoordinatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (SettingsStore(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test("Chinese to English uses fast path without waiting for indicator when HUD fallback is off")
    func chineseToEnglishFastPath() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let backend = ControllableInputSourceBackend(
            currentID: pinyin.id,
            enabledSources: [english.id: english, pinyin.id: pinyin]
        )
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)
        #expect(coordinator.currentSourceSupportsPinyinWidthToggle)

        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(result == .switched(english, nativeIndicatorShown: false))
        #expect(settings.lastNonEnglishSourceID == pinyin.id)
        #expect(backend.selectCalls == [english.id])
        #expect(backend.refreshFocusCalls == 0)
        #expect(coordinator.lastTelemetry?.path == .tisFast)
    }

    @Test("Pre-existing floating window ID is ignored; only a newly created floating window counts")
    func ignoresPreExistingFloatingWindow() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.allowFocusHandoffFallback = true
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.floatingWindowsSequence = [[9001], [9001], [9001]]
        backend.textStatus = .editable
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(result == .switched(scim, nativeIndicatorShown: false))
        #expect(backend.refreshFocusCalls == 1)
        #expect(coordinator.lastTelemetry?.path == .tisWithFocusHandoff)
    }

    @Test("New floating window ID after switch counts as native indicator and skips focus refresh")
    func newFloatingWindowCountsAsNativeIndicator() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.allowFocusHandoffFallback = true
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.floatingWindowsSequence = [[9001], [9001], [9001, 9002]]
        backend.textStatus = .editable
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(result == .switched(scim, nativeIndicatorShown: true))
        #expect(backend.refreshFocusCalls == 0)
        #expect(coordinator.lastTelemetry?.handoffOutcome == .nativeIndicatorSeen)
    }

    @Test("Finder and Popover contexts skip focus refresh while still switching TIS")
    func finderAndPopoverSkipFocusHandoff() async {
        for (bundleID, ancestors, expectedReason) in [
            ("com.apple.finder", [String](), FocusHandoffDecision.SkipReason.finderProtected),
            ("com.apple.Safari", ["AXPopover"], FocusHandoffDecision.SkipReason.transientContainer)
        ] {
            let (settings, cleanup) = makeSettings()
            defer { cleanup() }
            settings.allowFocusHandoffFallback = true
            settings.lastNonEnglishSourceID = scim.id
            let backend = ControllableInputSourceBackend(
                currentID: english.id,
                enabledSources: [english.id: english, scim.id: scim]
            )
            backend.frontmostBundleID = bundleID
            backend.ancestorRoles = ancestors
            backend.textStatus = .editable
            let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

            let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
            #expect(result == .switched(scim, nativeIndicatorShown: false))
            #expect(backend.refreshFocusCalls == 0)
            #expect(coordinator.lastTelemetry?.path == .tisSkippedHandoff)
            #expect(coordinator.lastTelemetry?.handoffOutcome == .skipped(expectedReason))
        }
    }

    @Test("Multi-source MRU Hotkey 60 fast path succeeds without FocusWindow, and falls back on unexpected 3rd source")
    func nativeHotkeyFastPathAndFallback() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.lastNonEnglishSourceID = scim.id

        let backend = ControllableInputSourceBackend(
            currentID: scim.id,
            enabledSources: [english.id: english, scim.id: scim, zhuyin.id: zhuyin]
        )
        backend.nativeHotkeyEligible = true
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        // Shift #1 (cold start, observedPreviousID == nil): uses TIS fast path to ABC and records observedPreviousID = scim.
        let firstResult = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(firstResult == .switched(english, nativeIndicatorShown: false))
        #expect(backend.selectCalls == [english.id])
        #expect(backend.nativeHotkeyCalls == 0)
        #expect(coordinator.observedPreviousID == scim.id)

        // Shift #2 (ABC -> scim): observedPreviousID == scim, so Hotkey 60 runs with zero FocusWindow calls.
        backend.nativeHotkeyHandler = {
            backend.currentID = self.scim.id
            backend.selectedStates[self.scim.id] = true
            return true
        }
        let secondResult = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(secondResult == .switched(scim, nativeIndicatorShown: true))
        #expect(backend.selectCalls == [english.id])
        #expect(backend.nativeHotkeyCalls == 1)
        #expect(backend.refreshFocusCalls == 0)
        #expect(coordinator.lastTelemetry?.path == .nativeHotkey)
        #expect(coordinator.observedPreviousID == english.id)

        // Shift #3 (scim -> ABC): Hotkey 60 lands on Zhuyin instead of ABC; must invalidate MRU and fall back to TISSelectInputSource(ABC).
        backend.nativeHotkeyHandler = {
            backend.currentID = self.zhuyin.id
            backend.selectedStates[self.zhuyin.id] = true
            return true
        }
        let fallbackResult = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(fallbackResult == .switched(english, nativeIndicatorShown: false))
        #expect(backend.selectCalls == [english.id, english.id])
        #expect(backend.nativeHotkeyCalls == 2)
        // Transaction-exclusive persistence: lastNonEnglishSourceID stays scim.id, NOT polluted by zhuyin.id!
        #expect(settings.lastNonEnglishSourceID == scim.id)
    }

    @Test("Without a system indicator, a hotkey switch reports that none was shown")
    func hotkeySwitchWithoutSystemIndicator() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let backend = ControllableInputSourceBackend(
            currentID: scim.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.nativeHotkeyEligible = true
        let coordinator = InputSourceSwitchCoordinator(
            backend: backend,
            settings: settings,
            configuration: .init(systemShowsIndicator: false)
        )
        _ = await coordinator.toggleEnglishAndPrevious(targetPID: 100)

        backend.nativeHotkeyHandler = {
            backend.currentID = self.scim.id
            return true
        }
        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(coordinator.lastTelemetry?.path == .nativeHotkey)
        #expect(result == .switched(scim, nativeIndicatorShown: false))
    }

    @Test("Without a system indicator, the center HUD does not add an indicator wait", arguments: [true, false])
    func centerHUDIndicatorWait(systemShowsIndicator: Bool) async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.showCenterHUDAsFallback = true
        let backend = ControllableInputSourceBackend(
            currentID: pinyin.id,
            enabledSources: [english.id: english, pinyin.id: pinyin]
        )
        let coordinator = InputSourceSwitchCoordinator(
            backend: backend,
            settings: settings,
            configuration: .init(systemShowsIndicator: systemShowsIndicator)
        )

        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(result == .switched(english, nativeIndicatorShown: false))
        // 15 ms before selecting, plus the 90 ms wait only where an indicator can appear.
        #expect(backend.sleepCalls.reduce(0, +) == (systemShowsIndicator ? 105_000_000 : 15_000_000))
    }

    @Test("Default CJKV switch never steals window focus when allowFocusHandoffFallback is off")
    func defaultCJKVDoesNotStealFocus() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.floatingWindowsSequence = [[]]
        backend.textStatus = .editable
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        let result = await coordinator.toggleEnglishAndPrevious(targetPID: 100)
        #expect(result == .switched(scim, nativeIndicatorShown: false))
        #expect(backend.refreshFocusCalls == 0)
        #expect(coordinator.lastTelemetry?.path == .tisFast)
    }

    @Test("External switch back to ABC during indicator wait returns interrupted with fresh ABC descriptor")
    func externalSwitchBackReturnsInterrupted() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.allowFocusHandoffFallback = true
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        // Sleep 1: pre-selection, Sleep 2: indicator poll 0.
        backend.suspendOnSleepCallNumber = 2
        backend.floatingWindowsSequence = [[], []]
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        var task: Task<InputSourceToggleResult, Never>!
        await withCheckedContinuation { ready in
            backend.onSleepSuspended = { ready.resume() }
            task = Task {
                await coordinator.toggleEnglishAndPrevious(targetPID: 100)
            }
        }

        backend.currentID = english.id
        backend.resumeSuspendedSleep()
        let result = await task.value
        #expect(result == .interrupted(english))
        #expect(backend.refreshFocusCalls == 0)
    }

    @Test("Cancelling coordinator task during pre-selection aborts cleanly without calling select")
    func taskCancellationAbortsCleanly() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.suspendOnSleepCallNumber = 1
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        var task: Task<InputSourceToggleResult, Never>!
        await withCheckedContinuation { ready in
            backend.onSleepSuspended = { ready.resume() }
            task = Task {
                await coordinator.toggleEnglishAndPrevious(targetPID: 100)
            }
        }

        task.cancel()
        let result = await task.value
        #expect(result == .cancelled)
        #expect(backend.selectCalls.isEmpty)
        #expect(backend.refreshFocusCalls == 0)
    }

    @Test("Indicator appearing during 35ms pre-selection sleep is captured in baseline and ignored")
    func indicatorAppearingDuringPreSelectionIsIgnored() async {
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        settings.allowFocusHandoffFallback = true
        settings.lastNonEnglishSourceID = scim.id
        let backend = ControllableInputSourceBackend(
            currentID: english.id,
            enabledSources: [english.id: english, scim.id: scim]
        )
        backend.suspendOnSleepCallNumber = 1
        backend.floatingWindowsSequence = [[777], [777]]
        backend.textStatus = .editable
        let coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)

        var task: Task<InputSourceToggleResult, Never>!
        await withCheckedContinuation { ready in
            backend.onSleepSuspended = { ready.resume() }
            task = Task {
                await coordinator.toggleEnglishAndPrevious(targetPID: 100)
            }
        }
        backend.resumeSuspendedSleep()
        let result = await task.value
        #expect(result == .switched(scim, nativeIndicatorShown: false))
        #expect(backend.refreshFocusCalls == 1)
    }
}
