public enum FocusedTextStatus: Equatable, Sendable {
    case editable
    case nonEditable
    case unknown
}

public struct FocusContextSnapshot: Equatable, Sendable {
    public let targetPID: Int32?
    public let frontmostPID: Int32?
    public let frontmostBundleID: String?
    public let focusedElementPID: Int32?
    public let focusedRole: String?
    public let focusedSubrole: String?
    public let ancestorRoles: [String]
    public let textStatus: FocusedTextStatus

    public init(
        targetPID: Int32?,
        frontmostPID: Int32?,
        frontmostBundleID: String?,
        focusedElementPID: Int32?,
        focusedRole: String?,
        focusedSubrole: String?,
        ancestorRoles: [String],
        textStatus: FocusedTextStatus
    ) {
        self.targetPID = targetPID
        self.frontmostPID = frontmostPID
        self.frontmostBundleID = frontmostBundleID
        self.focusedElementPID = focusedElementPID
        self.focusedRole = focusedRole
        self.focusedSubrole = focusedSubrole
        self.ancestorRoles = ancestorRoles
        self.textStatus = textStatus
    }
}

public enum FocusHandoffDecision: Equatable, Sendable {
    public enum SkipReason: Equatable, Sendable {
        case nonEditableControl
        case transientOverlayApp
        case finderProtected
        case transientContainer
        case secureField
        case pidMismatch
    }

    case allow
    case skip(SkipReason)
}

/// Protects blur-sensitive macOS UI (Finder inline rename, Spotlight, Raycast,
/// Popovers, Menus, Sheets, and Secure fields) from being dismissed by FocusWindow.
public enum FocusHandoffPolicy {
    private static let finderBundleID = "com.apple.finder"

    private static let transientOverlayBundleIDs: Set<String> = [
        "com.apple.spotlight",
        "com.raycast.macos",
        "com.runningwithcrayons.alfred",
        "com.runningwithcrayons.alfred-3",
        "com.runningwithcrayons.alfred-4",
        "com.runningwithcrayons.alfred-5",
        "at.obdev.launchbar",
        "com.apple.notificationcenterui",
        "com.apple.controlcenter"
    ]

    private static let transientContainerRoles: Set<String> = [
        "AXPopover",
        "AXMenu",
        "AXMenuBar",
        "AXMenuItem",
        "AXSheet"
    ]

    public static func evaluate(_ context: FocusContextSnapshot) -> FocusHandoffDecision {
        if let targetPID = context.targetPID,
           let frontmostPID = context.frontmostPID,
           targetPID != frontmostPID {
            return .skip(.pidMismatch)
        }

        if let targetPID = context.targetPID,
           let focusedPID = context.focusedElementPID,
           focusedPID != targetPID {
            return .skip(.pidMismatch)
        }

        let normalizedBundleID = context.frontmostBundleID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if normalizedBundleID == finderBundleID {
            return .skip(.finderProtected)
        }

        if let normalizedBundleID,
           transientOverlayBundleIDs.contains(normalizedBundleID)
            || normalizedBundleID.hasPrefix("com.runningwithcrayons.alfred") {
            return .skip(.transientOverlayApp)
        }

        if context.focusedSubrole == "AXSecureTextField" || context.focusedRole == "AXSecureTextField" {
            return .skip(.secureField)
        }

        if let role = context.focusedRole, transientContainerRoles.contains(role) {
            return .skip(.transientContainer)
        }

        if context.ancestorRoles.contains(where: transientContainerRoles.contains) {
            return .skip(.transientContainer)
        }

        if context.textStatus == .nonEditable {
            return .skip(.nonEditableControl)
        }

        return .allow
    }
}
