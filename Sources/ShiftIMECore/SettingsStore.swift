import Foundation

public extension Notification.Name {
    static let shiftIMESettingsDidChange = Notification.Name("ShiftIME.settingsDidChange")
}

@MainActor
public final class SettingsStore {
    private enum Key {
        static let shiftToggleEnabled = "shiftToggleEnabled"
        static let pinyinWidthToggleEnabled = "pinyinWidthToggleEnabled"
        static let automaticallyBypassRemoteAppsAndGames = "automaticallyBypassRemoteAppsAndGames"
        static let shiftExcludedBundleIDs = "shiftExcludedBundleIDs"
        static let pinyinWidthExcludedBundleIDs = "pinyinWidthExcludedBundleIDs"
        static let showStatusItem = "showStatusItem"
        static let showDockIcon = "showDockIcon"
        static let showCenterHUDAsFallback = "showCenterHUDAsFallback"
        static let lastNonEnglishSourceID = "lastNonEnglishSourceID"
        static let hasLaunchedBefore = "hasLaunchedBefore"

        static let shiftTriggerSide = "shiftTriggerSide"
        static let maxShiftTapDurationMs = "maxShiftTapDurationMs"
        static let preferNativeHotkeySwitch = "nativeHotkeySwitchEnabled"
        static let allowFocusHandoffFallback = "allowFocusHandoffFallback"
        static let isMasterPaused = "isMasterPaused"
        static let hadGrantedAccessibilityBefore = "hadGrantedAccessibilityBefore"
        static let hadGrantedInputMonitoringBefore = "hadGrantedInputMonitoringBefore"
        static let lastGrantedCodeIdentity = "lastGrantedCodeIdentity"
    }

    private let defaults: UserDefaults
    private let systemShowsIndicator: Bool

    public init(
        defaults: UserDefaults = .standard,
        systemShowsIndicator: Bool = SystemInputSourceIndicator.isAvailable
    ) {
        self.defaults = defaults
        self.systemShowsIndicator = systemShowsIndicator
        // Unregistered keys read as false or empty.
        defaults.register(defaults: [
            Key.shiftToggleEnabled: true,
            Key.pinyinWidthToggleEnabled: true,
            Key.automaticallyBypassRemoteAppsAndGames: true,
            Key.showStatusItem: true,
            Key.maxShiftTapDurationMs: 350,
            Key.preferNativeHotkeySwitch: true,
            Key.allowFocusHandoffFallback: false
        ])
    }

    public var shiftToggleEnabled: Bool {
        get { defaults.bool(forKey: Key.shiftToggleEnabled) }
        set { set(newValue, forKey: Key.shiftToggleEnabled) }
    }

    public var pinyinWidthToggleEnabled: Bool {
        get { defaults.bool(forKey: Key.pinyinWidthToggleEnabled) }
        set { set(newValue, forKey: Key.pinyinWidthToggleEnabled) }
    }

    public var isMasterPaused: Bool {
        get { defaults.bool(forKey: Key.isMasterPaused) }
        set { set(newValue, forKey: Key.isMasterPaused) }
    }

    public var hasEnabledKeyboardFeature: Bool {
        !isMasterPaused && (shiftToggleEnabled || pinyinWidthToggleEnabled)
    }

    public var shiftTriggerSide: ShiftTriggerSide {
        get {
            guard let raw = defaults.string(forKey: Key.shiftTriggerSide),
                  let side = ShiftTriggerSide(rawValue: raw) else {
                return .either
            }
            return side
        }
        set { set(newValue.rawValue, forKey: Key.shiftTriggerSide) }
    }

    /// Hold threshold in milliseconds (`0` means unlimited). Default is 350 ms.
    public var maxShiftTapDurationMs: Int {
        get { defaults.integer(forKey: Key.maxShiftTapDurationMs) }
        set { set(max(0, newValue), forKey: Key.maxShiftTapDurationMs) }
    }

    public var maxShiftTapDurationNanoseconds: UInt64? {
        let ms = maxShiftTapDurationMs
        guard ms > 0 else { return nil }
        return UInt64(ms) * 1_000_000
    }

    public var preferNativeHotkeySwitch: Bool {
        get { defaults.bool(forKey: Key.preferNativeHotkeySwitch) }
        set { set(newValue, forKey: Key.preferNativeHotkeySwitch) }
    }

    public var allowFocusHandoffFallback: Bool {
        get { defaults.bool(forKey: Key.allowFocusHandoffFallback) }
        set { set(newValue, forKey: Key.allowFocusHandoffFallback) }
    }

    public var automaticallyBypassRemoteAppsAndGames: Bool {
        get { defaults.bool(forKey: Key.automaticallyBypassRemoteAppsAndGames) }
        set { set(newValue, forKey: Key.automaticallyBypassRemoteAppsAndGames) }
    }

    public var shiftExcludedBundleIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.shiftExcludedBundleIDs) ?? []) }
        set { set(newValue.sorted(), forKey: Key.shiftExcludedBundleIDs) }
    }

    public var pinyinWidthExcludedBundleIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.pinyinWidthExcludedBundleIDs) ?? []) }
        set { set(newValue.sorted(), forKey: Key.pinyinWidthExcludedBundleIDs) }
    }

    public var excludedApplicationBundleIDs: Set<String> {
        shiftExcludedBundleIDs.union(pinyinWidthExcludedBundleIDs)
    }

    public func isShiftBypassed(for bundleIdentifier: String) -> Bool {
        shiftExcludedBundleIDs.contains(bundleIdentifier)
    }

    public func isPinyinWidthBypassed(for bundleIdentifier: String) -> Bool {
        pinyinWidthExcludedBundleIDs.contains(bundleIdentifier)
    }

    public func setShiftBypassed(_ bypassed: Bool, bundleIdentifier: String) {
        var updated = shiftExcludedBundleIDs
        if bypassed {
            updated.insert(bundleIdentifier)
        } else {
            updated.remove(bundleIdentifier)
        }
        shiftExcludedBundleIDs = updated
    }

    public func setPinyinWidthBypassed(_ bypassed: Bool, bundleIdentifier: String) {
        var updated = pinyinWidthExcludedBundleIDs
        if bypassed {
            updated.insert(bundleIdentifier)
        } else {
            updated.remove(bundleIdentifier)
        }
        pinyinWidthExcludedBundleIDs = updated
    }

    /// Adds or removes an app for both shortcuts at once, posting at most one notification.
    public func setBypassed(_ bypassed: Bool, bundleIdentifier: String) {
        var shiftIDs = shiftExcludedBundleIDs
        var widthIDs = pinyinWidthExcludedBundleIDs
        if bypassed {
            shiftIDs.insert(bundleIdentifier)
            widthIDs.insert(bundleIdentifier)
        } else {
            shiftIDs.remove(bundleIdentifier)
            widthIDs.remove(bundleIdentifier)
        }

        var changed = false
        let sortedShift = shiftIDs.sorted()
        if defaults.object(forKey: Key.shiftExcludedBundleIDs) as? [String] != sortedShift {
            defaults.set(sortedShift, forKey: Key.shiftExcludedBundleIDs)
            changed = true
        }
        let sortedWidth = widthIDs.sorted()
        if defaults.object(forKey: Key.pinyinWidthExcludedBundleIDs) as? [String] != sortedWidth {
            defaults.set(sortedWidth, forKey: Key.pinyinWidthExcludedBundleIDs)
            changed = true
        }
        if changed {
            NotificationCenter.default.post(name: .shiftIMESettingsDidChange, object: self)
        }
    }

    public var showStatusItem: Bool {
        get { defaults.bool(forKey: Key.showStatusItem) }
        set { set(newValue, forKey: Key.showStatusItem) }
    }

    public var showDockIcon: Bool {
        get { defaults.bool(forKey: Key.showDockIcon) }
        set { set(newValue, forKey: Key.showDockIcon) }
    }

    /// On by default only where macOS shows no indicator of its own.
    public var showCenterHUDAsFallback: Bool {
        get {
            guard defaults.object(forKey: Key.showCenterHUDAsFallback) != nil else { return !systemShowsIndicator }
            return defaults.bool(forKey: Key.showCenterHUDAsFallback)
        }
        set { set(newValue, forKey: Key.showCenterHUDAsFallback) }
    }

    public var lastNonEnglishSourceID: String? {
        get { defaults.string(forKey: Key.lastNonEnglishSourceID) }
        set { defaults.set(newValue, forKey: Key.lastNonEnglishSourceID) }
    }

    public var hadGrantedPermissionsBefore: Bool {
        defaults.bool(forKey: Key.hadGrantedAccessibilityBefore)
            && defaults.bool(forKey: Key.hadGrantedInputMonitoringBefore)
    }

    public var lastGrantedCodeIdentity: String? {
        defaults.string(forKey: Key.lastGrantedCodeIdentity)
    }

    public func recordGrantedPermissions(codeIdentity: String?) {
        defaults.set(true, forKey: Key.hadGrantedAccessibilityBefore)
        defaults.set(true, forKey: Key.hadGrantedInputMonitoringBefore)
        if let codeIdentity {
            defaults.set(codeIdentity, forKey: Key.lastGrantedCodeIdentity)
        }
    }

    /// Returns true once, on the first successful application launch.
    public func consumeFirstLaunch() -> Bool {
        guard !defaults.bool(forKey: Key.hasLaunchedBefore) else { return false }
        defaults.set(true, forKey: Key.hasLaunchedBefore)
        return true
    }

    private func set<Value: Equatable>(_ value: Value, forKey key: String) {
        guard defaults.object(forKey: key) as? Value != value else { return }
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .shiftIMESettingsDidChange, object: self)
    }
}
