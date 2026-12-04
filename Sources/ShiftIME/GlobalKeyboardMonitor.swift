import AppKit
import ApplicationServices
import Carbon
import ShiftIMECore

@MainActor
final class GlobalKeyboardMonitor {
    var onStartSwitch: ((UInt64, pid_t?) -> Void)?
    var onCancelSwitch: ((UInt64) -> Void)?
    var isShiftToggleEnabled: (() -> Bool)?
    var isShiftBypassed: (() -> Bool)?
    var isWidthToggleEligible: (() -> Bool)?
    var shiftTriggerSide: (() -> ShiftTriggerSide)?
    var maxShiftTapDurationNanoseconds: (() -> UInt64?)?
    var onTapDisabled: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var router = KeyboardEventRouter<CGEvent>()

    private static let leftShiftKeyCode: UInt16 = 56
    private static let rightShiftKeyCode: UInt16 = 60
    static let syntheticMarker: Int64 = 0x5348494654494D45 // "SHIFTIME"
    private static let watchdogDelaySeconds: TimeInterval = 0.9

    var isRunning: Bool {
        eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    /// Keyboard events only: an active tap on pointer events would route
    /// every click and scroll in the system through this process.
    func start() {
        guard !isRunning else { return }
        stop()

        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            // The tap is attached to CFRunLoopGetMain(), so callbacks execute on the main thread.
            let proxyBox = UncheckedSendableBox(proxy)
            let eventBox = UncheckedSendableBox(event)
            let resultBox = MainActor.assumeIsolated {
                let monitor = Unmanaged<GlobalKeyboardMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                return UncheckedSendableBox(monitor.handle(proxy: proxyBox.value, type: type, event: eventBox.value))
            }
            return resultBox.value
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        let termination = router.reset(
            frontmostPID: Self.frontmostPID(),
            isProcessAlive: Self.isProcessAlive
        )
        if let cancelled = termination.cancelledToken {
            onCancelSwitch?(cancelled)
        }
        replay(termination.batch)
    }

    /// Releases keystrokes held while an input-source switch was confirmed,
    /// in their original order, so they reach the destination input method.
    func finishSwitch(token: UInt64) {
        let batch = router.finishSwitch(
            token: token,
            frontmostPID: Self.frontmostPID(),
            isProcessAlive: Self.isProcessAlive
        )
        replay(batch)
    }

    /// Another app came to the front: keystrokes typed from now on are for
    /// it, so the held ones are released at once to the app they came from.
    func frontmostApplicationDidChange(to pid: pid_t?) {
        guard let termination = router.handleFrontmostApplicationChange(
            to: pid,
            ownPID: NSRunningApplication.current.processIdentifier,
            frontmostPID: Self.frontmostPID(),
            isProcessAlive: Self.isProcessAlive
        ) else { return }
        if let cancelled = termination.cancelledToken {
            onCancelSwitch?(cancelled)
        }
        replay(termination.batch)
    }

    static func postSyntheticHotkey(
        keyCode: UInt16,
        flags: CGEventFlags,
        tap: CGEventTapLocation = .cgSessionEventTap,
        includeModifierEvents: Bool = false
    ) -> Bool {
        guard CGPreflightPostEventAccess() else { return false }
        let activeModifiers = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        guard !includeModifierEvents || activeModifiers.isEmpty else { return false }

        let source = CGEventSource(stateID: .combinedSessionState)
            ?? CGEventSource(stateID: .hidSystemState)
        guard let source else { return false }

        let modifierSpecs: [(flag: CGEventFlags, keyCode: UInt16)] = [
            (.maskControl, 59),
            (.maskAlternate, 58),
            (.maskShift, 56),
            (.maskCommand, 55)
        ].filter { flags.contains($0.flag) }

        var events: [CGEvent] = []
        if includeModifierEvents {
            var cumulativeFlags = CGEventFlags()
            for spec in modifierSpecs {
                cumulativeFlags.insert(spec.flag)
                guard let modDown = CGEvent(keyboardEventSource: source, virtualKey: spec.keyCode, keyDown: true) else {
                    return false
                }
                modDown.type = .flagsChanged
                modDown.flags = cumulativeFlags
                events.append(modDown)
            }
        }

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = flags
        keyUp.flags = flags
        events.append(keyDown)
        events.append(keyUp)

        if includeModifierEvents {
            var remainingFlags = flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
            for spec in modifierSpecs.reversed() {
                remainingFlags.remove(spec.flag)
                guard let modUp = CGEvent(keyboardEventSource: source, virtualKey: spec.keyCode, keyDown: false) else {
                    return false
                }
                modUp.type = .flagsChanged
                modUp.flags = remainingFlags
                events.append(modUp)
            }
        }

        for event in events {
            event.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            event.post(tap: tap)
        }
        return true
    }

    private static func frontmostPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    private static func isProcessAlive(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid) != nil
    }

    private func scheduleWatchdog(for token: UInt64) {
        // Input must never stay held if a switch fails to report completion.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogDelaySeconds) { [weak self] in
            guard let self, self.router.activeSwitchToken == token else { return }
            self.onCancelSwitch?(token)
            self.finishSwitch(token: token)
        }
    }

    private func replay(_ batch: DeferredInputBuffer<CGEvent>.ReleaseBatch?) {
        guard let batch else { return }
        for event in batch.events {
            postSyntheticEvent(event, destination: batch.destination)
        }
    }

    private func postSyntheticEvent(
        _ event: CGEvent,
        destination: DeferredInputBuffer<CGEvent>.ReleaseBatch.Destination
    ) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
        switch destination {
        case .specificApp(let pid):
            event.postToPid(pid)
        case .currentApp:
            event.post(tap: .cgSessionEventTap)
        }
    }

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let termination = router.handleTapDisabled(
                frontmostPID: Self.frontmostPID(),
                isProcessAlive: Self.isProcessAlive
            )
            if let cancelled = termination.cancelledToken {
                onCancelSwitch?(cancelled)
            }
            replay(termination.batch)
            if type == .tapDisabledByTimeout, let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            } else {
                onTapDisabled?()
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let hasShortcutModifiers = !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty

        let directive: KeyboardEventRouter<CGEvent>.EventDirective
        switch type {
        case .flagsChanged where keyCode != Self.leftShiftKeyCode && keyCode != Self.rightShiftKeyCode:
            directive = router.handleOtherModifierChanged()

        case .flagsChanged:
            // Device-dependent flag bits tell which Shift key is down; events
            // from tools that omit them fall back to the combined Shift flag.
            let deviceShiftBits = event.flags.rawValue & 0x6
            let shiftBit: UInt64 = keyCode == Self.leftShiftKeyCode ? 0x2 : 0x4
            let isShiftDown = deviceShiftBits == 0
                ? event.flags.contains(.maskShift)
                : deviceShiftBits & shiftBit != 0
            let copyForBuffer = event.copy() ?? event
            directive = router.handleShiftFlagsChanged(
                event: copyForBuffer,
                keyCode: keyCode,
                isDown: isShiftDown,
                hasOtherModifiers: hasShortcutModifiers,
                pointerEventCount: Self.pointerEventCount,
                timestampNanoseconds: event.timestamp,
                triggerSide: shiftTriggerSide?() ?? .either,
                maxTapDurationNanoseconds: maxShiftTapDurationNanoseconds?(),
                isSecureInput: IsSecureEventInputEnabled(),
                isShiftToggleEnabled: isShiftToggleEnabled?() ?? true,
                isShiftBypassed: isShiftBypassed?() ?? false,
                targetPID: Self.frontmostPID()
            )

        case .keyDown:
            let relevantFlags = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            let plainShiftSpace = keyCode == 49 && relevantFlags == [.maskShift]
            let copyForBuffer = event.copy() ?? event
            let widthEligible = !IsSecureEventInputEnabled() && (isWidthToggleEligible?() ?? false)
            directive = router.handleKeyDown(
                event: copyForBuffer,
                keyCode: keyCode,
                isPlainShiftSpace: plainShiftSpace,
                hasShortcutModifiers: hasShortcutModifiers,
                isWidthToggleEligible: widthEligible
            )

        case .keyUp:
            let copyForBuffer = event.copy() ?? event
            directive = router.handleKeyUp(
                event: copyForBuffer,
                keyCode: keyCode,
                hasShortcutModifiers: hasShortcutModifiers
            )

        default:
            directive = .pass
        }

        switch directive {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .startSwitch(let token):
            let targetPID = Self.frontmostPID()
            scheduleWatchdog(for: token)
            onStartSwitch?(token, targetPID)
            return Unmanaged.passUnretained(event)
        case .triggerWidthToggle:
            _ = Self.postSyntheticHotkey(keyCode: 4, flags: [.maskAlternate, .maskShift])
            return nil
        case .flushPendingShiftsAndPass(let heldShiftEvents):
            for heldEvent in heldShiftEvents {
                heldEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
                heldEvent.tapPostEvent(proxy)
            }
            return Unmanaged.passUnretained(event)
        }
    }

    /// Clicks and scrolls in this login session, including ones posted by
    /// mouse utilities. Wrapping addition is fine: the state machine only
    /// compares for a change.
    private static var pointerEventCount: UInt32 {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        }
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
