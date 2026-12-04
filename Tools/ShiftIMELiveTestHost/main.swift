import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
import Foundation
import ShiftIMECore

enum HostMode: String {
    case passive
    case legacy
    case fixed
}

@MainActor
final class LiveEventLogger {
    private let logURL = URL(fileURLWithPath: "/tmp/shiftime-live-test.jsonl")
    private(set) var markedCount = 0
    private(set) var insertedText = ""
    private(set) var lastMarkedText = ""
    private(set) var switchCount = 0
    var onUpdate: (() -> Void)?

    func reset() {
        markedCount = 0
        insertedText = ""
        lastMarkedText = ""
        switchCount = 0
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
        onUpdate?()
    }

    func recordSwitch(result: String) {
        switchCount += 1
        record(event: "switchResult", text: result)
    }

    func record(event: String, text: String) {
        if event == "setMarkedText" {
            markedCount += 1
            lastMarkedText = text
        } else if event == "insertText" {
            insertedText += text
        }

        let currentSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let tisID = Self.sourceProperty(currentSource, kTISPropertyInputSourceID) as String? ?? "unknown"
        let isSelected = Self.sourceProperty(currentSource, kTISPropertyInputSourceIsSelected) as Bool? ?? false

        let payload: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "event": event,
            "text": text,
            "tisID": tisID,
            "isSelected": isSelected,
            "markedCount": markedCount,
            "insertedText": insertedText,
            "switchCount": switchCount
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let line = String(data: data, encoding: .utf8) {
            appendLine(line + "\n")
        }
        onUpdate?()
    }

    static func currentTISID() -> String {
        let currentSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        return sourceProperty(currentSource, kTISPropertyInputSourceID) as String? ?? "unknown"
    }

    private func appendLine(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL)
        }
    }

    private static func sourceProperty<T>(_ source: TISInputSource, _ key: CFString) -> T? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue() as? T
    }
}

@MainActor
final class LiveTISBackend: InputSourceBackend {
    typealias SourceHandle = TISInputSource

    private let ignorePreExistingWindows: Bool
    private lazy var focusWindow: NSWindow = {
        let window = FocusWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.alphaValue = 0
        window.level = .statusBar
        window.isReleasedWhenClosed = false
        return window
    }()

    init(ignorePreExistingWindows: Bool) {
        self.ignorePreExistingWindows = ignorePreExistingWindows
    }

    func currentInputSource() -> TISInputSource {
        TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    }

    func currentASCIICapableInputSource() -> TISInputSource {
        TISCopyCurrentASCIICapableKeyboardInputSource().takeRetainedValue()
    }

    func enabledInputSource(withID id: String) -> TISInputSource? {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceID: id,
            kTISPropertyInputSourceIsEnabled: kCFBooleanTrue as Any,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue as Any
        ]
        let sources = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        return sources.first
    }

    func fallbackNonEnglishInputSource(excluding englishID: String) -> TISInputSource? {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
            kTISPropertyInputSourceIsEnabled: kCFBooleanTrue as Any,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue as Any
        ]
        let sources = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        return sources.first { source in
            guard sourceID(of: source) != englishID else { return false }
            return (property(source, kTISPropertyInputSourceLanguages) as [String]?)?.contains {
                $0.lowercased().hasPrefix("zh")
            } ?? false
        }
    }

    func sourceID(of source: TISInputSource) -> String? {
        property(source, kTISPropertyInputSourceID)
    }

    func isSelected(_ source: TISInputSource) -> Bool? {
        property(source, kTISPropertyInputSourceIsSelected)
    }

    func isASCIICapable(_ source: TISInputSource) -> Bool? {
        property(source, kTISPropertyInputSourceIsASCIICapable)
    }

    func descriptor(for source: TISInputSource) -> InputSourceDescriptor {
        let id = sourceID(of: source) ?? "unknown"
        return InputSourceDescriptor(
            id: id,
            name: property(source, kTISPropertyLocalizedName) ?? id,
            languages: property(source, kTISPropertyInputSourceLanguages) ?? [],
            iconURL: property(source, kTISPropertyIconImageURL)
        )
    }

    func supportsPinyinWidthToggle(_ source: TISInputSource) -> Bool {
        PinyinInputSourceClassifier.isApplePinyin(
            id: sourceID(of: source) ?? "",
            localizedName: property(source, kTISPropertyLocalizedName) ?? ""
        )
    }

    func select(_ source: TISInputSource) -> Bool {
        TISSelectInputSource(source) == noErr
    }

    func frontmostApplicationPID() -> Int32? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func nowNanoseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    func floatingWindowIDs(forPID pid: Int32) -> Set<UInt32> {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let floatingLevel = Int(CGWindowLevelForKey(.floatingWindow))
        var ids = Set<UInt32>()
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == floatingLevel,
                  let windowNumber = window[kCGWindowNumber as String] as? UInt32,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  bounds.width < 160 && bounds.height < 160 else { continue }
            ids.insert(windowNumber)
        }
        // In legacy mode, pretend any existing floating window is newly created on poll.
        if !ignorePreExistingWindows && !ids.isEmpty {
            return [UInt32.max]
        }
        return ids
    }

    func focusContextSnapshot(targetPID: Int32?) -> FocusContextSnapshot {
        let responder = NSApp.keyWindow?.firstResponder
        let textStatus: FocusedTextStatus = (responder is NSTextView || responder is NSTextField) ? .editable : .nonEditable
        return FocusContextSnapshot(
            targetPID: targetPID,
            frontmostPID: frontmostApplicationPID(),
            frontmostBundleID: Bundle.main.bundleIdentifier,
            focusedElementPID: frontmostApplicationPID(),
            focusedRole: nil,
            focusedSubrole: nil,
            ancestorRoles: [],
            textStatus: textStatus
        )
    }

    func canUseNativeHotkeySwitch(from source: TISInputSource, to target: TISInputSource, targetPID: Int32?) -> Bool {
        false
    }

    func postNativePreviousInputSourceHotkey() -> Bool {
        false
    }

    func refreshFocusedInputContext(expectedTargetPID: Int32?) async throws {
        focusWindow.setFrameOrigin(NSEvent.mouseLocation)
        focusWindow.makeKeyAndOrderFront(nil)
        defer { focusWindow.orderOut(nil) }
        try await sleep(nanoseconds: 30_000_000)
        focusWindow.orderOut(nil)
        NSApp.keyWindow?.makeKeyAndOrderFront(nil)
        try await sleep(nanoseconds: 30_000_000)
    }

    func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private func property<Value>(_ source: TISInputSource, _ key: CFString) -> Value? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Value
    }
}

@MainActor
final class LiveEngineDriver {
    private let mode: HostMode
    private let settings: SettingsStore
    private let backend: LiveTISBackend
    private let coordinator: InputSourceSwitchCoordinator<LiveTISBackend>
    private let logger: LiveEventLogger
    private var router = KeyboardEventRouter<NSEvent>()
    private var legacyState = ShiftGestureStateMachine()
    private var legacyBuffer = DeferredInputBuffer<NSEvent>()
    private var legacySwitching = false
    private var activeTask: (token: UInt64, task: Task<Void, Never>)?
    private var replayingObjectIDs = Set<ObjectIdentifier>()

    init(mode: HostMode, logger: LiveEventLogger) {
        self.mode = mode
        let suiteName = "ShiftIMELiveTestHost.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        self.settings = SettingsStore(defaults: defaults)
        self.backend = LiveTISBackend(ignorePreExistingWindows: mode == .fixed)
        self.coordinator = InputSourceSwitchCoordinator(backend: backend, settings: settings)
        self.logger = logger
        let notificationName = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.coordinator.syncWithCurrentSource()
            }
        }
    }

    func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        let objID = ObjectIdentifier(event)
        if replayingObjectIDs.remove(objID) != nil {
            return event
        }
        let ownPID = NSRunningApplication.current.processIdentifier
        switch mode {
        case .passive:
            return event
        case .fixed:
            return handleFixed(event, ownPID: ownPID)
        case .legacy:
            return handleLegacy(event, ownPID: ownPID)
        }
    }

    func injectBareShiftTap() {
        let down = NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [.shift, NSEvent.ModifierFlags(rawValue: 0x2)],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 56
        )!
        let up = NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 56
        )!
        if let passedDown = handleLocalEvent(down) {
            dispatchToWindow(passedDown)
        }
        if let passedUp = handleLocalEvent(up) {
            dispatchToWindow(passedUp)
        }
    }

    private func handleFixed(_ event: NSEvent, ownPID: Int32) -> NSEvent? {
        let keyCode = event.keyCode
        let hasShortcutModifiers = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        let isSecure = NSApp.keyWindow?.firstResponder is NSSecureTextField
            || (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true && (NSApp.keyWindow?.firstResponder as? NSTextView)?.delegate is NSSecureTextField

        let directive: KeyboardEventRouter<NSEvent>.EventDirective
        switch event.type {
        case .flagsChanged where keyCode != 56 && keyCode != 60:
            directive = router.handleOtherModifierChanged()
        case .flagsChanged:
            let deviceShiftBits = UInt64(event.modifierFlags.rawValue) & 0x6
            let shiftBit: UInt64 = keyCode == 56 ? 0x2 : 0x4
            let isDown = deviceShiftBits == 0 ? event.modifierFlags.contains(.shift) : (deviceShiftBits & shiftBit != 0)
            directive = router.handleShiftFlagsChanged(
                event: event,
                keyCode: keyCode,
                isDown: isDown,
                hasOtherModifiers: hasShortcutModifiers,
                pointerEventCount: pointerEventCount,
                isSecureInput: isSecure,
                isShiftToggleEnabled: true,
                isShiftBypassed: false,
                targetPID: ownPID
            )
        case .keyDown:
            let relevant = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let plainShiftSpace = keyCode == 49 && relevant == [.shift]
            let widthEligible = coordinator.currentSourceSupportsPinyinWidthToggle
            directive = router.handleKeyDown(
                event: event,
                keyCode: keyCode,
                isPlainShiftSpace: plainShiftSpace,
                hasShortcutModifiers: hasShortcutModifiers,
                isWidthToggleEligible: widthEligible
            )
        case .keyUp:
            directive = router.handleKeyUp(event: event, keyCode: keyCode, hasShortcutModifiers: hasShortcutModifiers)
        default:
            directive = .pass
        }

        switch directive {
        case .pass:
            return event
        case .consume:
            return nil
        case .startSwitch(let token):
            startFixedSwitch(token: token, targetPID: ownPID)
            return event
        case .triggerWidthToggle:
            logger.record(event: "widthToggle", text: "Option+Shift+H")
            return nil
        case .flushPendingShiftsAndPass(let heldEvents):
            for held in heldEvents {
                dispatchToWindow(held)
            }
            return event
        }
    }

    private func startFixedSwitch(token: UInt64, targetPID: Int32) {
        activeTask?.task.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.coordinator.toggleEnglishAndPrevious(targetPID: targetPID)
            if self.activeTask?.token == token {
                self.activeTask = nil
            }
            let batch = self.router.finishSwitch(token: token, frontmostPID: targetPID, isProcessAlive: { _ in true })
            self.replay(batch)
            self.logger.recordSwitch(result: String(describing: result))
        }
        activeTask = (token, task)
    }

    private func handleLegacy(_ event: NSEvent, ownPID: Int32) -> NSEvent? {
        let keyCode = event.keyCode
        let hasShortcutModifiers = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch event.type {
        case .flagsChanged where keyCode != 56 && keyCode != 60:
            legacyState.otherModifierChanged()
        case .flagsChanged:
            let deviceShiftBits = UInt64(event.modifierFlags.rawValue) & 0x6
            let shiftBit: UInt64 = keyCode == 56 ? 0x2 : 0x4
            let isDown = deviceShiftBits == 0 ? event.modifierFlags.contains(.shift) : (deviceShiftBits & shiftBit != 0)
            let action = legacyState.shiftFlagsChanged(
                keyCode: keyCode,
                isDown: isDown,
                hasOtherModifiers: hasShortcutModifiers,
                pointerEventCount: pointerEventCount
            )
            if action == .toggleInputSource && !legacySwitching {
                _ = legacyBuffer.begin(targetPID: ownPID)
                legacySwitching = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let result = await self.coordinator.toggleEnglishAndPrevious(targetPID: ownPID)
                    self.legacySwitching = false
                    let outcome = self.legacyBuffer.finish(frontmostPID: ownPID, isProcessAlive: { _ in true })
                    self.replay(outcome.batch)
                    self.logger.recordSwitch(result: "legacy:\(result)")
                }
            }
            if legacyBuffer.deferIfNeeded(event, keyCode: keyCode, isRelease: !isDown, hasShortcutModifiers: hasShortcutModifiers) {
                return nil
            }
        case .keyDown:
            if legacyBuffer.deferIfNeeded(event, keyCode: keyCode, isRelease: false, hasShortcutModifiers: hasShortcutModifiers) {
                return nil
            }
        case .keyUp:
            if legacyBuffer.deferIfNeeded(event, keyCode: keyCode, isRelease: true, hasShortcutModifiers: hasShortcutModifiers) {
                return nil
            }
        default:
            break
        }
        return event
    }

    private func replay(_ batch: DeferredInputBuffer<NSEvent>.ReleaseBatch?) {
        guard let batch else { return }
        for event in batch.events {
            dispatchToWindow(event)
        }
    }

    private func dispatchToWindow(_ event: NSEvent) {
        replayingObjectIDs.insert(ObjectIdentifier(event))
        NSApp.postEvent(event, atStart: false)
    }

    private var pointerEventCount: UInt32 {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        }
    }
}

@MainActor
private final class FocusWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class InstrumentedTextView: NSTextView {
    var logger: LiveEventLogger?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = Self.extractString(string)
        logger?.record(event: "setMarkedText", text: text)
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = Self.extractString(string)
        logger?.record(event: "insertText", text: text)
        super.insertText(string, replacementRange: replacementRange)
    }

    override func unmarkText() {
        logger?.record(event: "unmarkText", text: "")
        super.unmarkText()
    }

    private static func extractString(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let attr = value as? NSAttributedString { return attr.string }
        return String(describing: value)
    }
}

@MainActor
final class LiveTestHostAppDelegate: NSObject, NSApplicationDelegate {
    private let mode: HostMode
    private let logger = LiveEventLogger()
    private lazy var engine = LiveEngineDriver(mode: mode, logger: logger)
    private var window: NSWindow!
    private var textView: InstrumentedTextView!
    private var secondaryField: NSTextField!
    private var secureField: NSSecureTextField!
    private var statusLabel: NSTextField!
    private var floatingPanel: NSPanel?

    init(mode: HostMode) {
        self.mode = mode
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildWindow()
        logger.reset()
        NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            self?.engine.handleLocalEvent(event)
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 160, y: 160, width: 660, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ShiftIME Live Test Host (\(mode.rawValue))"
        window.isReleasedWhenClosed = false

        let content = window.contentView!

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        logger.onUpdate = { [weak self] in self?.updateStatusLabel() }

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.heightAnchor.constraint(equalToConstant: 180).isActive = true
        scrollView.widthAnchor.constraint(equalToConstant: 620).isActive = true

        textView = InstrumentedTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 180))
        textView.logger = logger
        textView.font = .systemFont(ofSize: 16)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.setAccessibilityIdentifier("primaryTextView")
        scrollView.documentView = textView

        secondaryField = NSTextField(string: "")
        secondaryField.placeholderString = "Secondary TextField (same-PID focus test)"
        secondaryField.widthAnchor.constraint(equalToConstant: 620).isActive = true

        secureField = NSSecureTextField(string: "")
        secureField.placeholderString = "Secure Password Field"
        secureField.widthAnchor.constraint(equalToConstant: 620).isActive = true

        let row1 = NSStackView(views: [
            makeButton("Reset Log", action: #selector(resetLog)),
            makeButton("Select ABC", action: #selector(selectABC)),
            makeButton("Select SCIM.ITABC", action: #selector(selectSCIM)),
            makeButton("Select TCIM.Pinyin", action: #selector(selectTCIM)),
            makeButton("Toggle Floating Panel", action: #selector(toggleFloatingPanel))
        ])
        row1.orientation = .horizontal
        row1.spacing = 8

        let row2 = NSStackView(views: [
            makeButton("Run 1x Shift", action: #selector(runSingleShift)),
            makeButton("Run Rapid 2x Shift", action: #selector(runRapidDoubleShift)),
            makeButton("Run Rapid 3x Shift", action: #selector(runRapidTripleShift))
        ])
        row2.orientation = .horizontal
        row2.spacing = 8

        let stack = NSStackView(views: [
            statusLabel,
            scrollView,
            secondaryField,
            secureField,
            row1,
            row2
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20)
        ])
        updateStatusLabel()
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func updateStatusLabel() {
        let tis = LiveEventLogger.currentTISID()
        statusLabel.stringValue = "Mode=\(mode.rawValue) | marked=\(logger.markedCount) | lastMarked=\(logger.lastMarkedText) | inserted=\(logger.insertedText) | switches=\(logger.switchCount) | tis=\(tis)"
    }

    @objc private func resetLog() {
        textView.string = ""
        secondaryField.stringValue = ""
        secureField.stringValue = ""
        logger.reset()
        window.makeFirstResponder(textView)
    }

    @objc private func selectABC() { selectInputSource(id: "com.apple.keylayout.ABC") }
    @objc private func selectSCIM() { selectInputSource(id: "com.apple.inputmethod.SCIM.ITABC") }
    @objc private func selectTCIM() { selectInputSource(id: "com.apple.inputmethod.TCIM.Pinyin") }

    @objc private func runSingleShift() {
        window.makeFirstResponder(textView)
        engine.injectBareShiftTap()
    }

    @objc private func runRapidDoubleShift() {
        window.makeFirstResponder(textView)
        engine.injectBareShiftTap()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.engine.injectBareShiftTap()
        }
    }

    @objc private func runRapidTripleShift() {
        window.makeFirstResponder(textView)
        engine.injectBareShiftTap()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            self?.engine.injectBareShiftTap()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
            self?.engine.injectBareShiftTap()
        }
    }

    @objc private func toggleFloatingPanel() {
        if let panel = floatingPanel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        let panel = floatingPanel ?? NSPanel(
            contentRect: NSRect(x: window.frame.minX + 20, y: window.frame.minY + 20, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .systemYellow.withAlphaComponent(0.5)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        floatingPanel = panel
    }

    private func selectInputSource(id: String) {
        let filter: [CFString: Any] = [kTISPropertyInputSourceID: id]
        if let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
           let source = list.first {
            _ = TISSelectInputSource(source)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.updateStatusLabel()
            self?.window.makeFirstResponder(self?.textView)
        }
    }
}

let modeArg = CommandLine.arguments.first(where: { $0.hasPrefix("--mode=") })?
    .replacingOccurrences(of: "--mode=", with: "")
let hostMode = modeArg.flatMap(HostMode.init(rawValue:)) ?? .passive

let app = NSApplication.shared
let delegate = LiveTestHostAppDelegate(mode: hostMode)
app.delegate = delegate
app.run()
