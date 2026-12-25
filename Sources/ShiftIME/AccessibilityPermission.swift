import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Security
import ShiftIMECore

@MainActor
enum AccessibilityPermission {
    static var permissionModel: PermissionModel {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return PermissionStatePolicy.model(major: version.majorVersion, minor: version.minorVersion)
    }

    static var osVersionDescription: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    static func snapshot(isEventTapRunning: Bool = false) -> PermissionSnapshot {
        PermissionSnapshot(
            accessibility: AXIsProcessTrusted(),
            postEvent: CGPreflightPostEventAccess(),
            inputMonitoring: CGPreflightListenEventAccess(),
            isEventTapRunning: isEventTapRunning
        )
    }

    static var isGranted: Bool {
        snapshot().isFullyGranted
    }

    static func recoveryState(settings: SettingsStore, isEventTapRunning: Bool = false) -> PermissionRecoveryState {
        PermissionStatePolicy.recoveryState(
            snapshot: snapshot(isEventTapRunning: isEventTapRunning),
            hadGrantedBefore: settings.hadGrantedPermissionsBefore,
            previousCodeIdentity: settings.lastGrantedCodeIdentity,
            currentCodeIdentity: currentCodeIdentity()
        )
    }

    static func currentCodeIdentity() -> String? {
        var dynamicCode: SecCode?
        var staticCode: SecStaticCode?
        if SecCodeCopySelf(SecCSFlags(), &dynamicCode) == errSecSuccess,
           let dynamicCode,
           SecCodeCopyStaticCode(dynamicCode, SecCSFlags(), &staticCode) == errSecSuccess,
           let staticCode {
            var signingInfo: CFDictionary?
            if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess,
               let dict = signingInfo as? [String: Any],
               let cdHash = dict[kSecCodeInfoUnique as String] as? Data {
                return cdHash.map { String(format: "%02x", $0) }.joined()
            }
        }
        let bundle = Bundle.main
        let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        if let exeURL = bundle.executableURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: exeURL.path),
           let modDate = attrs[.modificationDate] as? Date {
            return "\(shortVersion)-\(build)-\(Int(modDate.timeIntervalSince1970))"
        }
        return "\(shortVersion)-\(build)"
    }

    @discardableResult
    static func requestIfNeeded() -> Bool {
        let current = snapshot()
        if !current.accessibility {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        if !current.postEvent {
            _ = CGRequestPostEventAccess()
        }
        if !current.inputMonitoring {
            _ = CGRequestListenEventAccess()
        }
        return snapshot().isFullyGranted
    }

    static func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    static func openInputMonitoringSettings() {
        openPrivacyPane("Privacy_ListenEvent")
    }

    static func openMissingSystemSettings() {
        let current = snapshot()
        if !current.isAccessibilityGranted {
            openAccessibilitySettings()
        } else {
            openInputMonitoringSettings()
        }
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func relaunchApplication() {
        if #unavailable(macOS 13) {
            // Launch Services can reopen the exiting instance on Monterey.
            guard let executable = Bundle.main.executableURL else { return }
            let replacement = Process()
            replacement.executableURL = executable
            replacement.arguments = ["--relaunch-after", String(getpid())]
            do {
                try replacement.run()
                NSApp.terminate(nil)
            } catch {
                NSAlert(error: error).runModal()
            }
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    private static func openPrivacyPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
