import AppKit
import ShiftIMECore
import SwiftUI

@MainActor
final class MenuBarPopoverViewModel: ObservableObject {
    @Published private(set) var currentSource: InputSourceDescriptor
    @Published private(set) var frozenForegroundApp: ApplicationIdentity?
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var permissionSnapshot = AccessibilityPermission.snapshot()
    @Published private(set) var recoveryState: PermissionRecoveryState = .granted
    @Published private(set) var lastTelemetry: SwitchTelemetry?
    @Published private(set) var isTapRunning = false

    private let settings: SettingsStore
    var onOpenPreferences: (() -> Void)?
    var onOpenPermissionGuide: (() -> Void)?
    var onQuit: (() -> Void)?

    init(settings: SettingsStore, initialSource: InputSourceDescriptor) {
        self.settings = settings
        self.currentSource = initialSource
    }

    func refresh(
        source: InputSourceDescriptor,
        foregroundApp: ApplicationIdentity?,
        isTapRunning: Bool,
        lastTelemetry: SwitchTelemetry?
    ) {
        objectWillChange.send()
        self.currentSource = source
        self.frozenForegroundApp = foregroundApp
        self.appIcon = foregroundApp.flatMap { Self.resolveIcon(for: $0.bundleIdentifier) }
        self.isTapRunning = isTapRunning
        self.lastTelemetry = lastTelemetry
        self.permissionSnapshot = AccessibilityPermission.snapshot(isEventTapRunning: isTapRunning)
        self.recoveryState = AccessibilityPermission.recoveryState(
            settings: settings,
            isEventTapRunning: isTapRunning
        )
    }

    func binding(for keyPath: ReferenceWritableKeyPath<SettingsStore, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { self.settings[keyPath: keyPath] = $0 }
        )
    }

    var isMasterPaused: Bool {
        get { settings.isMasterPaused }
        set { settings.isMasterPaused = newValue }
    }

    var shiftSubtitle: String {
        let side: String
        switch settings.shiftTriggerSide {
        case .either: side = "任一 Shift"
        case .leftOnly: side = "僅左 Shift"
        case .rightOnly: side = "僅右 Shift"
        }
        let ms = settings.maxShiftTapDurationMs
        let duration = ms > 0 ? "≤\(ms)ms" : "不限時長"
        return "\(side) · \(duration)"
    }

    var currentAppBypassStatus: (isAuto: Bool, isFull: Bool, isMixed: Bool) {
        guard let app = frozenForegroundApp else { return (false, false, false) }
        if settings.automaticallyBypassRemoteAppsAndGames && app.isRemoteOrGame {
            return (true, true, false)
        }
        let s = settings.isShiftBypassed(for: app.bundleIdentifier)
        let w = settings.isPinyinWidthBypassed(for: app.bundleIdentifier)
        return (false, s && w, s != w)
    }

    func toggleFrozenAppBypass() {
        guard let app = frozenForegroundApp else { return }
        let isFull = settings.isShiftBypassed(for: app.bundleIdentifier)
            && settings.isPinyinWidthBypassed(for: app.bundleIdentifier)
        settings.setBypassed(!isFull, bundleIdentifier: app.bundleIdentifier)
        objectWillChange.send()
    }

    private static func resolveIcon(for bundleIdentifier: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if FileManager.default.fileExists(atPath: bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: bundleIdentifier)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: MenuBarPopoverViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerCard

            if !viewModel.permissionSnapshot.isFullyGranted {
                permissionBanner
            }

            if let app = viewModel.frozenForegroundApp {
                activeAppCard(app)
            }

            quickTogglesCard

            footerBar
        }
        .padding(14)
        .frame(width: 296)
    }

    private var headerCard: some View {
        HStack(spacing: 10) {
            Text(viewModel.currentSource.shortLabel)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.16)))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.currentSource.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(statusSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Toggle("", isOn: viewModel.binding(for: \.isMasterPaused).inverted())
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(viewModel.isMasterPaused ? "恢復 ShiftIME" : "暫時停用 ShiftIME")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var statusDotColor: Color {
        if !viewModel.permissionSnapshot.isFullyGranted { return .orange }
        if viewModel.isMasterPaused { return .secondary }
        return viewModel.isTapRunning ? .green : .orange
    }

    private var statusSubtitle: String {
        if !viewModel.permissionSnapshot.isFullyGranted { return "尚缺系統權限" }
        if viewModel.isMasterPaused { return "已暫停攔截" }
        if let t = viewModel.lastTelemetry {
            return "運作中 · 上次 \(t.elapsedMilliseconds) ms"
        }
        return viewModel.isTapRunning ? "監聽運作中" : "待機中"
    }

    private var permissionBanner: some View {
        Button {
            viewModel.onOpenPermissionGuide?()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: viewModel.recoveryState == .staleAfterUpdate ? "arrow.triangle.2.circlepath.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.recoveryState == .staleAfterUpdate ? "更新後需重新授權" : "尚缺：\(viewModel.permissionSnapshot.missingDescription)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("點此開啟浮動拖曳引導…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    private func activeAppCard(_ app: ApplicationIdentity) -> some View {
        let bypass = viewModel.currentAppBypassStatus
        return HStack(spacing: 9) {
            if let icon = viewModel.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.localizedName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(bypass.isAuto ? "自動放行（遠端／遊戲）" : (bypass.isFull ? "已放行快捷鍵" : (bypass.isMixed ? "部分放行" : "已啟用 ShiftIME")))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !bypass.isAuto {
                Button(bypass.isFull ? "恢復攔截" : "放行此 App") {
                    viewModel.toggleFrozenAppBypass()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var quickTogglesCard: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shift 切換中英")
                        .font(.callout)
                    Text(viewModel.shiftSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: viewModel.binding(for: \.shiftToggleEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shift + Space 全／半形")
                        .font(.callout)
                    Text("僅套用於 Apple 拼音")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: viewModel.binding(for: \.pinyinWidthToggleEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var footerBar: some View {
        HStack {
            Button {
                viewModel.onOpenPreferences?()
            } label: {
                Label("偏好設定…", systemImage: "gearshape")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)

            Spacer()

            Button("結束") {
                viewModel.onQuit?()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .font(.callout)
        .padding(.horizontal, 2)
    }
}

private extension Binding where Value == Bool {
    func inverted() -> Binding<Bool> {
        Binding<Bool>(
            get: { !wrappedValue },
            set: { wrappedValue = !$0 }
        )
    }
}
