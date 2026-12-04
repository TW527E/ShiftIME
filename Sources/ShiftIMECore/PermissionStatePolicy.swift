public enum PermissionModel: Equatable, Sendable {
    /// macOS 13 through 27.2: classic Privacy & Security > Accessibility + Input Monitoring.
    case legacyMacOS13To27_2
    /// macOS 27.3+: System Settings separates Accessibility from "System & App Protection Override"
    /// ("覆蓋系統與 App 防護" / "控制整部 Mac 和所有 App") and selects requesting apps from list.
    case modernMacOS27_3Plus
}

public enum PermissionRecoveryState: Equatable, Sendable {
    case granted
    case firstTimeSetup
    /// Permissions were granted for an earlier build, but the app's signing identity
    /// (CDHash) changed after an update/rebuild, so macOS invalidated the old TCC entry.
    case staleAfterUpdate
    case revokedOrIncomplete
}

public struct PermissionSnapshot: Equatable, Sendable {
    public let accessibility: Bool
    public let postEvent: Bool
    public let inputMonitoring: Bool
    public let isEventTapRunning: Bool

    public init(
        accessibility: Bool,
        postEvent: Bool,
        inputMonitoring: Bool,
        isEventTapRunning: Bool = false
    ) {
        self.accessibility = accessibility
        self.postEvent = postEvent
        self.inputMonitoring = inputMonitoring
        self.isEventTapRunning = isEventTapRunning
    }

    public var isAccessibilityGranted: Bool {
        accessibility && postEvent
    }

    public var isFullyGranted: Bool {
        isAccessibilityGranted && inputMonitoring
    }

    public var missingDescription: String {
        var missing: [String] = []
        if !isAccessibilityGranted { missing.append("輔助使用") }
        if !inputMonitoring { missing.append("輸入監控") }
        return missing.joined(separator: "、")
    }
}

public enum PermissionStatePolicy {
    public static func model(major: Int, minor: Int) -> PermissionModel {
        if major > 27 || (major == 27 && minor >= 3) {
            return .modernMacOS27_3Plus
        }
        return .legacyMacOS13To27_2
    }

    public static func recoveryState(
        snapshot: PermissionSnapshot,
        hadGrantedBefore: Bool,
        previousCodeIdentity: String?,
        currentCodeIdentity: String?
    ) -> PermissionRecoveryState {
        if snapshot.isFullyGranted {
            return .granted
        }
        if hadGrantedBefore {
            if let previousCodeIdentity,
               let currentCodeIdentity,
               previousCodeIdentity != currentCodeIdentity {
                return .staleAfterUpdate
            }
            return .revokedOrIncomplete
        }
        return .firstTimeSetup
    }
}
