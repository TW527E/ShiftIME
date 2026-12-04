import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
import ShiftIMECore

@MainActor
final class TISInputSourceBackend: InputSourceBackend {
    typealias SourceHandle = TISInputSource

    private static let terminalOrIDEBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "com.microsoft.vscode",
        "com.todesktop.230313mzl4w4u92" // Cursor
    ]

    private static let knownNonEditableRoles: Set<String> = [
        kAXButtonRole,
        kAXCheckBoxRole,
        kAXRadioButtonRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXSliderRole,
        kAXTabGroupRole,
        kAXToolbarRole,
        kAXOutlineRole,
        kAXTableRole,
        kAXListRole,
        kAXBrowserRole,
        kAXImageRole,
        kAXDisclosureTriangleRole,
        kAXIncrementorRole,
        "AXSegmentedControl"
    ]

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

    /// macOS 14+ shows its input source indicator as a small floating window
    /// owned by the focused app, about 50 ms after a switch. Tracking window
    /// IDs lets the coordinator ignore pre-existing floating panels.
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
        return ids
    }

    func focusContextSnapshot(targetPID: Int32?) -> FocusContextSnapshot {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmostApp?.processIdentifier
        let frontmostBundleID = frontmostApp?.bundleIdentifier

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.04)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return FocusContextSnapshot(
                targetPID: targetPID,
                frontmostPID: frontmostPID,
                frontmostBundleID: frontmostBundleID,
                focusedElementPID: nil,
                focusedRole: nil,
                focusedSubrole: nil,
                ancestorRoles: [],
                textStatus: .unknown
            )
        }

        let focusedElement = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, 0.04)

        var elementPID: pid_t = 0
        let hasPID = AXUIElementGetPid(focusedElement, &elementPID) == .success

        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(focusedElement, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String)
            : nil

        var subroleRef: CFTypeRef?
        let subrole = (AXUIElementCopyAttributeValue(focusedElement, kAXSubroleAttribute as CFString, &subroleRef) == .success)
            ? (subroleRef as? String)
            : nil

        var rangeRef: CFTypeRef?
        let textStatus: FocusedTextStatus
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success {
            textStatus = .editable
        } else if let role, Self.knownNonEditableRoles.contains(role) {
            textStatus = .nonEditable
        } else {
            textStatus = .unknown
        }

        // Bounded ancestor role walk (max depth 6) to detect Popovers, Menus, and Sheets.
        var ancestorRoles: [String] = []
        var cursor: AXUIElement = focusedElement
        for _ in 0..<6 {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(cursor, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            let parent = parentRef as! AXUIElement
            AXUIElementSetMessagingTimeout(parent, 0.02)
            var parentRoleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &parentRoleRef) == .success,
               let parentRole = parentRoleRef as? String {
                ancestorRoles.append(parentRole)
            }
            cursor = parent
        }

        return FocusContextSnapshot(
            targetPID: targetPID,
            frontmostPID: frontmostPID,
            frontmostBundleID: frontmostBundleID,
            focusedElementPID: hasPID ? elementPID : nil,
            focusedRole: role,
            focusedSubrole: subrole,
            ancestorRoles: ancestorRoles,
            textStatus: textStatus
        )
    }

    func canUseNativeHotkeySwitch(from source: TISInputSource, to target: TISInputSource, targetPID: Int32?) -> Bool {
        guard !IsSecureEventInputEnabled(),
              CGPreflightPostEventAccess(),
              SymbolicHotkeyReader.readPreviousInputSourceHotkey() != nil else {
            return false
        }
        if let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased(),
           Self.terminalOrIDEBundleIDs.contains(bundleID) {
            return false
        }
        if let targetPID,
           let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           targetPID != frontPID {
            return false
        }
        return true
    }

    func postNativePreviousInputSourceHotkey() -> Bool {
        guard let spec = SymbolicHotkeyReader.readPreviousInputSourceHotkey() else {
            return false
        }
        return GlobalKeyboardMonitor.postSyntheticHotkey(
            keyCode: spec.keyCode,
            flags: CGEventFlags(rawValue: spec.modifierFlagsRaw),
            tap: .cghidEventTap,
            includeModifierEvents: true
        )
    }

    /// Event-driven focus hand-off waking on `didActivateApplicationNotification`,
    /// capped at 80 ms per leg (opt-in legacy compatibility only).
    func refreshFocusedInputContext(expectedTargetPID: Int32?) async throws {
        guard let previous = NSWorkspace.shared.frontmostApplication,
              previous != NSRunningApplication.current else { return }
        if let expectedTargetPID, previous.processIdentifier != expectedTargetPID {
            return
        }
        focusWindow.setFrameOrigin(NSEvent.mouseLocation)
        focusWindow.makeKeyAndOrderFront(nil)
        await waitForActivation(ofPID: NSRunningApplication.current.processIdentifier, maxWaitNs: 80_000_000) {
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        defer {
            focusWindow.orderOut(nil)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == NSRunningApplication.current.processIdentifier {
                if #available(macOS 14.0, *) {
                    NSApp.yieldActivation(to: previous)
                }
                previous.activate(options: [])
            }
        }
        try Task.checkCancellation()
        focusWindow.orderOut(nil)

        // Only hand focus back if the user did not switch to a third app mid-handoff.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == NSRunningApplication.current.processIdentifier {
            await waitForActivation(ofPID: previous.processIdentifier, maxWaitNs: 80_000_000) {
                if #available(macOS 14.0, *) {
                    NSApp.yieldActivation(to: previous)
                }
                previous.activate(options: [])
            }
        }
    }

    func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private func waitForActivation(ofPID targetPID: Int32, maxWaitNs: UInt64, trigger: () -> Void) async {
        var resumed = false
        var observer: NSObjectProtocol?
        let center = NSWorkspace.shared.notificationCenter

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finish: @MainActor () -> Void = {
                guard !resumed else { return }
                resumed = true
                if let observer {
                    center.removeObserver(observer)
                }
                continuation.resume()
            }

            observer = center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = app?.processIdentifier
                MainActor.assumeIsolated {
                    if pid == targetPID {
                        finish()
                    }
                }
            }

            trigger()

            if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                finish()
                return
            }

            Task { @MainActor in
                try? await Task.sleep(nanoseconds: maxWaitNs)
                finish()
            }
        }
    }

    /// TIS properties are CF objects; CFBoolean bridges to Bool and CFURL to URL.
    private func property<Value>(_ source: TISInputSource, _ key: CFString) -> Value? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Value
    }
}

@MainActor
final class InputSourceManager {
    var onInputSourceChanged: ((InputSourceDescriptor) -> Void)?

    private let coordinator: InputSourceSwitchCoordinator<TISInputSourceBackend>
    private var activeSwitch: (token: UInt64, task: Task<Void, Never>)?
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    init(settings: SettingsStore) {
        self.coordinator = InputSourceSwitchCoordinator(
            backend: TISInputSourceBackend(),
            settings: settings
        )
        let notificationName = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observer = DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coordinator.notifyInputSourceDidChange()
                let descriptor = self.coordinator.syncWithCurrentSource(persistNonEnglish: !self.coordinator.isSwitching)
                self.onInputSourceChanged?(descriptor)
            }
        }
    }

    deinit {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    func stop() {
        cancelActiveSwitch()
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
            self.observer = nil
        }
    }

    var isSwitching: Bool {
        coordinator.isSwitching || activeSwitch != nil
    }

    var currentSourceSupportsPinyinWidthToggle: Bool {
        coordinator.currentSourceSupportsPinyinWidthToggle
    }

    var currentDescriptor: InputSourceDescriptor {
        coordinator.currentDescriptor
    }

    var lastTelemetry: SwitchTelemetry? {
        coordinator.lastTelemetry
    }

    func startSwitch(
        token: UInt64,
        targetPID: pid_t?,
        completion: @escaping @MainActor (InputSourceToggleResult) -> Void
    ) {
        let previousTask = activeSwitch?.task
        previousTask?.cancel()
        activeSwitch = nil
        let task = Task { @MainActor [weak self] in
            if let previousTask {
                await previousTask.value
            }
            guard let self, !Task.isCancelled else { return }
            let result = await self.coordinator.toggleEnglishAndPrevious(targetPID: targetPID)
            if self.activeSwitch?.token == token {
                self.activeSwitch = nil
            }
            completion(result)
        }
        activeSwitch = (token, task)
    }

    func cancelSwitch(token: UInt64) {
        guard activeSwitch?.token == token else { return }
        activeSwitch?.task.cancel()
        activeSwitch = nil
    }

    private func cancelActiveSwitch() {
        activeSwitch?.task.cancel()
        activeSwitch = nil
    }
}

@MainActor
private final class FocusWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
