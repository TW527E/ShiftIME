import AppKit
import ShiftIMECore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = SettingsStore()
    private lazy var inputSources = InputSourceManager(settings: settings)
    private let keyboardMonitor = GlobalKeyboardMonitor()
    private let hud = InputSourceHUDController()
    private lazy var statusBar = StatusBarController(settings: settings, initialSource: inputSources.currentDescriptor)
    private lazy var preferences = PreferencesWindowController(settings: settings, initialSource: inputSources.currentDescriptor)
    private lazy var permissionGuide = PermissionGuideOverlayController(settings: settings) { [weak self] in
        self?.keyboardMonitor.isRunning ?? false
    }
    private var foregroundApplication: ApplicationIdentity?
    private var settingsObserver: NSObjectProtocol?
    private var workspaceObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isFirstLaunch = settings.consumeFirstLaunch()
        rememberForegroundApplication(NSWorkspace.shared.frontmostApplication)
        configureApplicationMenu()
        configureCallbacks()

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .shiftIMESettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.settingsDidChange()
            }
        }
        // Also fires for this app; permission may have been granted meanwhile.
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = application?.processIdentifier
            let identity = application.flatMap(ForegroundApplicationInfo.from)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.keyboardMonitor.frontmostApplicationDidChange(to: pid)
                if let identity {
                    self.foregroundApplication = identity
                }
                self.refreshKeyboardMonitor()
            }
        }

        if AccessibilityPermission.isGranted {
            settings.recordGrantedPermissions(codeIdentity: AccessibilityPermission.currentCodeIdentity())
        } else if settings.hasEnabledKeyboardFeature {
            _ = AccessibilityPermission.requestIfNeeded()
        }

        settingsDidChange()

        let recoveryState = AccessibilityPermission.recoveryState(
            settings: settings,
            isEventTapRunning: keyboardMonitor.isRunning
        )
        if recoveryState == .staleAfterUpdate {
            DispatchQueue.main.async { [weak self] in
                self?.permissionGuide.showAndOpenSystemSettings()
            }
        } else if CommandLine.arguments.contains("--relaunch-after") {
            DispatchQueue.main.async { [weak self] in self?.preferences.showAndActivate(tab: 2) }
        } else if isFirstLaunch || !AccessibilityPermission.isGranted {
            DispatchQueue.main.async { [weak self] in
                self?.preferences.showAndActivate(tab: AccessibilityPermission.isGranted ? 0 : 2)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        preferences.showAndActivate()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionGuide.close()
        keyboardMonitor.stop()
        inputSources.stop()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    private func configureCallbacks() {
        inputSources.onInputSourceChanged = { [weak self] source in
            guard let self else { return }
            self.statusBar.update(source: source)
            self.preferences.refresh()
        }
        keyboardMonitor.isShiftToggleEnabled = { [weak self] in
            guard let self else { return false }
            return !self.settings.isMasterPaused && self.settings.shiftToggleEnabled
        }
        keyboardMonitor.isShiftBypassed = { [weak self] in
            guard let self else { return false }
            return self.isBypassed(self.settings.shiftExcludedBundleIDs)
        }
        keyboardMonitor.isWidthToggleEligible = { [weak self] in
            guard let self else { return false }
            return !self.settings.isMasterPaused
                && self.settings.pinyinWidthToggleEnabled
                && self.inputSources.currentSourceSupportsPinyinWidthToggle
                && !self.isBypassed(self.settings.pinyinWidthExcludedBundleIDs)
        }
        keyboardMonitor.shiftTriggerSide = { [weak self] in
            self?.settings.shiftTriggerSide ?? .either
        }
        keyboardMonitor.maxShiftTapDurationNanoseconds = { [weak self] in
            self?.settings.maxShiftTapDurationNanoseconds
        }
        keyboardMonitor.onCancelSwitch = { [weak self] token in
            self?.inputSources.cancelSwitch(token: token)
        }
        keyboardMonitor.onStartSwitch = { [weak self] token, targetPID in
            guard let self else { return }
            self.inputSources.startSwitch(token: token, targetPID: targetPID) { [weak self] result in
                guard let self else { return }
                switch result {
                case .switched(let source, let nativeIndicatorShown):
                    self.keyboardMonitor.finishSwitch(token: token)
                    self.statusBar.update(source: source)
                    self.preferences.refresh()
                    if !nativeIndicatorShown, self.settings.showCenterHUDAsFallback {
                        self.hud.show(source: source)
                    }
                case .interrupted(let source):
                    self.keyboardMonitor.finishSwitch(token: token)
                    self.statusBar.update(source: source)
                    self.preferences.refresh()
                case .unavailable:
                    self.keyboardMonitor.finishSwitch(token: token)
                    self.preferences.refresh()
                    NSSound.beep()
                case .ignoredInProgress:
                    self.keyboardMonitor.finishSwitch(token: token)
                case .cancelled:
                    break
                }
            }
        }
        keyboardMonitor.onTapDisabled = { [weak self] in
            DispatchQueue.main.async { self?.refreshKeyboardMonitor() }
        }

        statusBar.onOpenPreferences = { [weak self] in self?.preferences.showAndActivate() }
        statusBar.onOpenPermissionGuide = { [weak self] in self?.permissionGuide.showAndOpenSystemSettings() }
        statusBar.foregroundApplicationProvider = { [weak self] in self?.foregroundApplication }
        statusBar.isTapRunningProvider = { [weak self] in self?.keyboardMonitor.isRunning ?? false }
        statusBar.lastTelemetryProvider = { [weak self] in self?.inputSources.lastTelemetry }

        preferences.onOpenPermissionGuide = { [weak self] in self?.permissionGuide.showAndOpenSystemSettings() }
        preferences.isTapRunningProvider = { [weak self] in self?.keyboardMonitor.isRunning ?? false }
        preferences.currentSourceProvider = { [weak self] in self?.inputSources.currentDescriptor ?? InputSourceDescriptor(id: "unknown", name: "未知", languages: []) }
        preferences.lastTelemetryProvider = { [weak self] in self?.inputSources.lastTelemetry }
    }

    private func isBypassed(_ excludedBundleIDs: Set<String>) -> Bool {
        ApplicationBypassPolicy.shouldBypass(
            application: foregroundApplication,
            excludedBundleIDs: excludedBundleIDs,
            automaticallyBypassRemoteAppsAndGames: settings.automaticallyBypassRemoteAppsAndGames
        )
    }

    private func rememberForegroundApplication(_ application: NSRunningApplication?) {
        guard let application,
              let identity = ForegroundApplicationInfo.from(application) else { return }
        foregroundApplication = identity
    }

    private func settingsDidChange() {
        NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)
        statusBar.applyVisibility()
        refreshKeyboardMonitor()
        preferences.refresh()
    }

    private func refreshKeyboardMonitor() {
        if AccessibilityPermission.isGranted {
            settings.recordGrantedPermissions(codeIdentity: AccessibilityPermission.currentCodeIdentity())
        }
        if settings.hasEnabledKeyboardFeature, AccessibilityPermission.isGranted {
            keyboardMonitor.start()
        } else {
            keyboardMonitor.stop()
        }
        permissionGuide.refresh()
    }

    private func configureApplicationMenu() {
        let mainMenu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(withTitle: "關於 ShiftIME", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        applicationMenu.addItem(.separator())
        let preferencesItem = NSMenuItem(title: "設定…", action: #selector(openPreferencesFromMenu), keyEquivalent: ",")
        preferencesItem.target = self
        applicationMenu.addItem(preferencesItem)
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "隱藏 ShiftIME", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        applicationMenu.addItem(withTitle: "結束 ShiftIME", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        mainMenu.addItem(applicationItem)
        NSApp.mainMenu = mainMenu
    }

    @objc private func openPreferencesFromMenu() {
        preferences.showAndActivate()
    }
}
