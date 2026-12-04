import Foundation

public struct ApplicationIdentity: Equatable, Sendable {
    /// The bundle ID, or the executable path for bundle-less processes such as
    /// Java games (Minecraft runs as a bare `java` binary).
    public let bundleIdentifier: String
    public let localizedName: String
    /// Classified once per activation so the event tap only reads a Bool.
    public let isRemoteOrGame: Bool

    public init(bundleIdentifier: String, localizedName: String, isRemoteOrGame: Bool) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.isRemoteOrGame = isRemoteOrGame
    }

    public init(
        bundleIdentifier: String,
        localizedName: String,
        bundlePath: String?,
        applicationCategory: String?
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.isRemoteOrGame = ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: bundleIdentifier,
            localizedName: localizedName,
            bundlePath: bundlePath,
            applicationCategory: applicationCategory
        )
    }
}

/// Recognizes remote-desktop apps and games, where ShiftIME shortcuts are
/// left untouched by default.
///
/// The policy intentionally uses stable application metadata instead of polling
/// windows or processes, keeping the event-tap callback deterministic and cheap.
public enum ApplicationBypassPolicy {
    private static let remoteBundleIDFragments = [
        "anydesk",
        "chrome-remote-desktop",
        "jumpdesktop",
        "logmein",
        "moonlight",
        "nomachine",
        "parsec",
        "realvnc",
        "remotedesktop",
        "rustdesk",
        "splashtop",
        "steamlink",
        "teamviewer",
        "todesk",
        "uuremote",
        "vncviewer"
    ]

    private static let remoteBundleIDs = Set([
        "com.microsoft.rdc.macos",
        "com.microsoft.windowsapp",
        "com.parallels.desktop.console",
        "com.valvesoftware.steam",
        "com.vmware.fusion"
    ])

    private static let remoteNameFragments = [
        "anydesk",
        "jump desktop",
        "moonlight",
        "nomachine",
        "parsec",
        "remote desktop",
        "rustdesk",
        "splashtop",
        "steam link",
        "teamviewer",
        "todesk",
        "vnc viewer",
        "windows app"
    ]

    private static let gamePathFragments = [
        "/steamapps/common/",
        "/gog games/",
        "/epic games/"
    ]

    public static func isAutomaticallyBypassed(
        bundleIdentifier: String?,
        localizedName: String?,
        bundlePath: String?,
        applicationCategory: String?
    ) -> Bool {
        let normalizedBundleID = normalize(bundleIdentifier)
        if remoteBundleIDs.contains(normalizedBundleID)
            || remoteBundleIDFragments.contains(where: normalizedBundleID.contains) {
            return true
        }

        let normalizedName = normalize(localizedName)
        if remoteNameFragments.contains(where: normalizedName.contains) {
            return true
        }

        // macOS also has per-genre categories such as
        // public.app-category.action-games and .role-playing-games.
        let category = normalize(applicationCategory)
        if category == "public.app-category.games"
            || (category.hasPrefix("public.app-category.") && category.hasSuffix("-games")) {
            return true
        }

        let normalizedPath = normalize(bundlePath)
        return gamePathFragments.contains(where: normalizedPath.contains)
    }

    public static func shouldBypass(
        application: ApplicationIdentity?,
        excludedBundleIDs: Set<String>,
        automaticallyBypassRemoteAppsAndGames: Bool
    ) -> Bool {
        guard let application else { return false }
        return excludedBundleIDs.contains(application.bundleIdentifier)
            || (automaticallyBypassRemoteAppsAndGames && application.isRemoteOrGame)
    }

    private static func normalize(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }
}
