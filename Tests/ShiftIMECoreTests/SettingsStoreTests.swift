import Foundation
import ShiftIMECore
import Testing

@MainActor
@Suite("SettingsStore")
struct SettingsStoreTests {
    private func makeIsolatedStore(systemShowsIndicator: Bool = true) -> (SettingsStore, () -> Void) {
        let suiteName = "ShiftIMESettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = SettingsStore(defaults: defaults, systemShowsIndicator: systemShowsIndicator)
        return (settings, { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test("Defaults and first-launch consumption")
    func defaultsAndFirstLaunch() {
        let (settings, cleanup) = makeIsolatedStore()
        defer { cleanup() }

        #expect(settings.shiftToggleEnabled)
        #expect(settings.pinyinWidthToggleEnabled)
        #expect(settings.hasEnabledKeyboardFeature)
        #expect(settings.automaticallyBypassRemoteAppsAndGames)
        #expect(settings.showStatusItem)
        #expect(!settings.showDockIcon)
        #expect(!settings.showCenterHUDAsFallback)
        #expect(settings.excludedApplicationBundleIDs.isEmpty)

        #expect(settings.consumeFirstLaunch())
        #expect(!settings.consumeFirstLaunch())
    }

    @Test("Center HUD is on by default only without a system indicator, and keeps the user's choice")
    func centerHUDDefault() {
        let (settings, cleanup) = makeIsolatedStore(systemShowsIndicator: false)
        defer { cleanup() }

        #expect(settings.showCenterHUDAsFallback)
        settings.showCenterHUDAsFallback = false
        #expect(!settings.showCenterHUDAsFallback)
    }

    @Test("setBypassed updates both lists atomically with a single notification")
    func atomicBypassNotification() {
        let (settings, cleanup) = makeIsolatedStore()
        defer { cleanup() }

        var notificationCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .shiftIMESettingsDidChange,
            object: settings,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                notificationCount += 1
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        settings.setBypassed(true, bundleIdentifier: "com.example.remote")
        #expect(notificationCount == 1)
        #expect(settings.isShiftBypassed(for: "com.example.remote"))
        #expect(settings.isPinyinWidthBypassed(for: "com.example.remote"))

        // Calling again when already bypassed posts nothing.
        settings.setBypassed(true, bundleIdentifier: "com.example.remote")
        #expect(notificationCount == 1)

        settings.setShiftBypassed(false, bundleIdentifier: "com.example.remote")
        #expect(notificationCount == 2)
        #expect(!settings.isShiftBypassed(for: "com.example.remote"))
        #expect(settings.isPinyinWidthBypassed(for: "com.example.remote"))
        #expect(settings.excludedApplicationBundleIDs.contains("com.example.remote"))

        settings.setBypassed(false, bundleIdentifier: "com.example.remote")
        #expect(notificationCount == 3)
        #expect(settings.excludedApplicationBundleIDs.isEmpty)
    }

    @Test("v2 settings defaults, master pause, and permission identity tracking")
    func v2SettingsAndPermissionTracking() {
        let (settings, cleanup) = makeIsolatedStore()
        defer { cleanup() }

        #expect(settings.shiftTriggerSide == .either)
        #expect(settings.maxShiftTapDurationMs == 350)
        #expect(settings.maxShiftTapDurationNanoseconds == 350_000_000)
        #expect(settings.preferNativeHotkeySwitch)
        #expect(!settings.allowFocusHandoffFallback)
        #expect(!settings.isMasterPaused)
        #expect(!settings.hadGrantedPermissionsBefore)
        #expect(settings.lastGrantedCodeIdentity == nil)

        settings.isMasterPaused = true
        #expect(!settings.hasEnabledKeyboardFeature)
        settings.isMasterPaused = false
        #expect(settings.hasEnabledKeyboardFeature)

        settings.maxShiftTapDurationMs = 0
        #expect(settings.maxShiftTapDurationNanoseconds == nil)

        settings.recordGrantedPermissions(codeIdentity: "cdhash-123")
        #expect(settings.hadGrantedPermissionsBefore)
        #expect(settings.lastGrantedCodeIdentity == "cdhash-123")
    }
}
