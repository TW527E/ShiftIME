import AppKit
import ShiftIMECore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    var onOpenPermissionGuide: (() -> Void)? {
        didSet { viewModel.onOpenPermissionGuide = onOpenPermissionGuide }
    }
    var isTapRunningProvider: (() -> Bool)? {
        didSet { viewModel.isTapRunningProvider = isTapRunningProvider }
    }
    var currentSourceProvider: (() -> InputSourceDescriptor)? {
        didSet { viewModel.currentSourceProvider = currentSourceProvider }
    }
    var lastTelemetryProvider: (() -> SwitchTelemetry?)? {
        didSet { viewModel.lastTelemetryProvider = lastTelemetryProvider }
    }

    private let settings: SettingsStore
    private let viewModel: PreferencesViewModel

    init(settings: SettingsStore, initialSource: InputSourceDescriptor) {
        self.settings = settings
        self.viewModel = PreferencesViewModel(settings: settings, initialSource: initialSource)

        let hostingController = NSHostingController(rootView: PreferencesView(viewModel: viewModel))
        let window = NSWindow(contentViewController: hostingController)
        window.title = "ShiftIME 設定"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 580, height: 520))
        window.center()

        super.init(window: window)
        window.delegate = self
        viewModel.onAddExcludedApp = { [weak self] in
            self?.addExcludedApp()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndActivate(tab: Int? = nil) {
        if let tab {
            viewModel.selectedTab = tab
        }
        viewModel.refresh()
        viewModel.refreshLoginStatus()
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Permissions and login items change in System Settings, so the window
    /// rechecks them whenever the user comes back to it.
    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refresh()
        viewModel.refreshLoginStatus()
    }

    func refresh() {
        viewModel.refresh()
    }

    private func addExcludedApp() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "選擇要放行快捷鍵的 App"
        panel.prompt = "加入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK,
                  let url = panel.url,
                  let bundleIdentifier = Bundle(url: url)?.bundleIdentifier else { return }
            self?.settings.setBypassed(true, bundleIdentifier: bundleIdentifier)
            self?.viewModel.refresh()
        }
    }
}
