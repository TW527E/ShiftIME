import AppKit
import ShiftIMECore
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    var onOpenPreferences: (() -> Void)?
    var onOpenPermissionGuide: (() -> Void)?
    var foregroundApplicationProvider: (() -> ApplicationIdentity?)?
    var isTapRunningProvider: (() -> Bool)?
    var lastTelemetryProvider: (() -> SwitchTelemetry?)?

    private let settings: SettingsStore
    private var statusItem: NSStatusItem?
    private var currentSource: InputSourceDescriptor
    private let popover: NSPopover
    private let popoverViewModel: MenuBarPopoverViewModel

    init(settings: SettingsStore, initialSource: InputSourceDescriptor) {
        self.settings = settings
        self.currentSource = initialSource
        self.popoverViewModel = MenuBarPopoverViewModel(settings: settings, initialSource: initialSource)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuBarPopoverView(viewModel: popoverViewModel))

        popoverViewModel.onOpenPreferences = { [weak self] in
            self?.closePopover()
            self?.onOpenPreferences?()
        }
        popoverViewModel.onOpenPermissionGuide = { [weak self] in
            self?.closePopover()
            self?.onOpenPermissionGuide?()
        }
        popoverViewModel.onQuit = {
            NSApp.terminate(nil)
        }

        applyVisibility()
    }

    func applyVisibility() {
        if settings.showStatusItem, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(togglePopover(_:))
            }
            statusItem = item
            updateButton()
        } else if !settings.showStatusItem, let statusItem {
            closePopover()
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        } else {
            updateButton()
        }
    }

    func update(source: InputSourceDescriptor) {
        currentSource = source
        updateButton()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        let description = "ShiftIME，目前輸入法：\(currentSource.name)"
        let symbolName = settings.isMasterPaused ? "pause.circle" : "character.cursor.ibeam"
        let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: description)
        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageLeading
        button.title = settings.isMasterPaused ? " 暫停" : " \(currentSource.shortLabel)"
        button.font = .systemFont(ofSize: 13, weight: .semibold)
        button.toolTip = settings.isMasterPaused ? "ShiftIME · 已暫停" : "ShiftIME · \(currentSource.name)"
        button.setAccessibilityLabel(description)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
            return
        }
        guard let button = statusItem?.button else { return }
        popoverViewModel.refresh(
            source: currentSource,
            foregroundApp: foregroundApplicationProvider?(),
            isTapRunning: isTapRunningProvider?() ?? false,
            lastTelemetry: lastTelemetryProvider?()
        )
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}
