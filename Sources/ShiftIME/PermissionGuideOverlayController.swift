import AppKit
import ShiftIMECore
import SwiftUI

@MainActor
final class PermissionGuideOverlayController {
    private let panel: NSPanel
    private let viewModel: PermissionGuideViewModel

    init(settings: SettingsStore, isEventTapRunningProvider: @escaping () -> Bool) {
        self.viewModel = PermissionGuideViewModel(
            settings: settings,
            isEventTapRunningProvider: isEventTapRunningProvider
        )
        let hostingController = NSHostingController(
            rootView: PermissionGuideView(viewModel: viewModel)
        )
        if #available(macOS 13, *) {
            hostingController.sizingOptions = [.preferredContentSize]
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 420),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "ShiftIME 權限引導"
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentViewController = hostingController
        self.panel = panel
        if #unavailable(macOS 13) {
            viewModel.onHeight = { [weak panel] height in
                guard let panel, height > 0 else { return }
                let top = panel.frame.maxY
                panel.setContentSize(NSSize(width: 400, height: ceil(height)))
                panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
            }
        }

        viewModel.onClose = { [weak self] in
            self?.close()
        }
        viewModel.onAllGrantedAutoClose = { [weak self] in
            self?.close()
        }
    }

    func showAndOpenSystemSettings(openAccessibilityPane: Bool = true) {
        positionNearTopLeftOrScreenEdge()
        viewModel.startPolling()
        panel.orderFrontRegardless()
        if openAccessibilityPane {
            if !AccessibilityPermission.snapshot().isAccessibilityGranted {
                viewModel.openAccessibilityAndRequest()
            } else if !AccessibilityPermission.snapshot().inputMonitoring {
                viewModel.openInputMonitoring()
            }
        }
    }

    func showWithoutOpeningSettings() {
        positionNearTopLeftOrScreenEdge()
        viewModel.startPolling()
        panel.orderFrontRegardless()
    }

    func refresh() {
        viewModel.refresh()
    }

    func close() {
        viewModel.stopPolling()
        panel.orderOut(nil)
    }

    private func positionNearTopLeftOrScreenEdge() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        panel.layoutIfNeeded()
        let size = panel.frame.size
        let origin = NSPoint(
            x: visible.minX + 36,
            y: visible.maxY - size.height - 48
        )
        panel.setFrameOrigin(origin)
    }
}
