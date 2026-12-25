import AppKit
import ShiftIMECore
import SwiftUI

@MainActor
final class PermissionGuideViewModel: ObservableObject {
    @Published private(set) var snapshot = AccessibilityPermission.snapshot()
    @Published private(set) var permissionModel = AccessibilityPermission.permissionModel
    @Published private(set) var recoveryState: PermissionRecoveryState = .firstTimeSetup
    @Published private(set) var osVersion = AccessibilityPermission.osVersionDescription

    @Published private(set) var isReady = false
    @Published private(set) var didCopyPath = false

    private let settings: SettingsStore
    private let isEventTapRunningProvider: () -> Bool
    var onHeight: ((CGFloat) -> Void)?
    private var pollTimer: Timer?
    var onAllGrantedAutoClose: (() -> Void)?
    var onClose: (() -> Void)?

    init(settings: SettingsStore, isEventTapRunningProvider: @escaping () -> Bool) {
        self.settings = settings
        self.isEventTapRunningProvider = isEventTapRunningProvider
        refresh()
    }

    func startPolling() {
        stopPolling()
        refresh()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refresh() {
        let currentSnapshot = AccessibilityPermission.snapshot(isEventTapRunning: isEventTapRunningProvider())
        snapshot = currentSnapshot
        permissionModel = AccessibilityPermission.permissionModel
        osVersion = AccessibilityPermission.osVersionDescription
        recoveryState = AccessibilityPermission.recoveryState(
            settings: settings,
            isEventTapRunning: currentSnapshot.isEventTapRunning
        )
        let ready = currentSnapshot.isFullyGranted
            && (!settings.hasEnabledKeyboardFeature || currentSnapshot.isEventTapRunning)
        isReady = ready
        if ready {
            settings.recordGrantedPermissions(codeIdentity: AccessibilityPermission.currentCodeIdentity())
            stopPolling()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                guard let self, self.isReady else { return }
                self.onAllGrantedAutoClose?()
            }
        }
    }

    var appIcon: NSImage {
        NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    var appBundleURL: URL {
        Bundle.main.bundleURL
    }

    var appDisplayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "ShiftIME"
    }

    func openAccessibilityAndRequest() {
        _ = AccessibilityPermission.requestIfNeeded()
        AccessibilityPermission.openAccessibilitySettings()
    }

    func openInputMonitoring() {
        _ = AccessibilityPermission.requestIfNeeded()
        AccessibilityPermission.openInputMonitoringSettings()
    }

    func revealInFinder() {
        AccessibilityPermission.revealAppInFinder()
    }

    func copyAppPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Bundle.main.bundlePath, forType: .string)
        didCopyPath = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.didCopyPath = false
        }
    }

    func relaunchApp() {
        AccessibilityPermission.relaunchApplication()
    }
}

struct PermissionGuideView: View {
    @ObservedObject var viewModel: PermissionGuideViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerView

            if viewModel.recoveryState == .staleAfterUpdate {
                staleUpdateBanner
            }

            dragCardView

            stepsCardView

            statusBadgesView

            footerButtons
        }
        .padding(18)
        .frame(width: 400)
        .background {
            if #unavailable(macOS 13) {
                GeometryReader { proxy in
                    Color.clear.onAppear { viewModel.onHeight?(proxy.size.height) }
                        .onChange(of: proxy.size.height) { viewModel.onHeight?($0) }
                }
            }
        }
        .background(.ultraThickMaterial)
    }

    private var settingsAppName: String {
        if #available(macOS 13, *) { return "系統設定" }
        return "系統偏好設定"
    }

    private var legacyInstructions: String {
        let instructions = "依下方步驟授權（或將圖示直接拖入「\(settingsAppName)」清單）。"
        if #available(macOS 13, *) { return instructions }
        return "請先點「\(settingsAppName)」視窗左下角的鎖頭解鎖，再" + instructions
    }

    private var headerView: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("權限授權引導")
                        .font(.headline)
                    Text(viewModel.permissionModel == .modernMacOS27_3Plus ? "\(viewModel.osVersion) 新版流程" : "\(viewModel.osVersion) 傳統流程")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        .foregroundStyle(Color.accentColor)
                }
                Text(viewModel.isReady
                     ? "兩項權限皆已就緒，ShiftIME 監聽引擎已開始運作。"
                     : (viewModel.snapshot.isFullyGranted
                        ? "權限已授予，但監聽引擎尚未生效，請點擊下方「重新啟動 ShiftIME」。"
                        : (viewModel.permissionModel == .modernMacOS27_3Plus
                           ? "macOS 27.3 不支援直接拖入設定清單；請先點「+」或「選擇 App⋯」開啟選檔視窗，再將下方圖示拖進選檔視窗。"
                           : legacyInstructions)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                viewModel.onClose?()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("關閉引導視窗")
        }
    }

    private var staleUpdateBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("偵測到版本更新，舊權限已失效")
                    .font(.subheadline.weight(.semibold))
                Text(viewModel.permissionModel == .modernMacOS27_3Plus
                     ? "因簽署身分變更，請先在「覆蓋系統與 App 防護」點選舊 ShiftIME →「移除權限」，並於「輸入監控」按「−」移除舊項目，再重新授權。"
                     : "因簽署身分變更，請先在輔助使用與輸入監控清單選取舊 ShiftIME 並按「−」移除，再拖入下方新圖示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
    }

    private var dragCardView: some View {
        HStack(spacing: 10) {
            DraggableAppCardRepresentable(
                bundleURL: viewModel.appBundleURL,
                appIcon: viewModel.appIcon,
                title: viewModel.appDisplayName,
                subtitle: viewModel.permissionModel == .modernMacOS27_3Plus
                    ? "先點「+」或「選擇 App⋯」，再拖入選檔視窗"
                    : "拖曳此卡片到\(settingsAppName)清單內"
            )
            .frame(height: 68)

            VStack(spacing: 6) {
                Button("在 Finder 顯示") {
                    viewModel.revealInFinder()
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity)

                Button(viewModel.didCopyPath ? "已複製路徑" : "複製路徑") {
                    viewModel.copyAppPath()
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var stepsCardView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if viewModel.permissionModel == .modernMacOS27_3Plus {
                stepRow(1, viewModel.recoveryState == .staleAfterUpdate
                        ? "在「覆蓋系統與 App 防護」點開舊 ShiftIME →「移除權限」，再點「最近要求」或「選擇 App⋯」（可將上方卡片拖入選檔視窗）並開啟「控制整部 Mac 和所有 App」。"
                        : "開啟「覆蓋系統與 App 防護（輔助使用）」，從「最近要求」或點「選擇 App⋯」（可將上方卡片拖入選檔視窗）加入 ShiftIME，並開啟「控制整部 Mac 和所有 App」。")
                stepRow(2, viewModel.recoveryState == .staleAfterUpdate
                        ? "到「輸入監控」按「−」移除舊項目，再點「+」開啟選檔視窗，將上方卡片拖進選檔視窗並按加入，最後開啟開關。"
                        : "點擊下方「開啟頁面」前往「輸入監控」，點清單左下角「+」開啟選檔視窗，再將上方卡片拖進選檔視窗並按加入、開啟開關。")
                stepRow(3, "若兩項都已亮綠燈但監聽仍未啟動，請點左下角「重新啟動 ShiftIME」。")
            } else {
                stepRow(1, viewModel.recoveryState == .staleAfterUpdate
                        ? "在「輔助使用」清單選取舊 ShiftIME → 按「−」移除後再拖入新圖示。"
                        : "開啟「輔助使用」頁面，將上方圖示拖入清單並勾選。")
                stepRow(2, viewModel.recoveryState == .staleAfterUpdate
                        ? "在「輸入監控」清單按「−」移除舊項目，再拖入新圖示並勾選。"
                        : "開啟「輸入監控」頁面，拖入圖示並勾選。")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.12)))
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.caption2.bold())
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
                .foregroundStyle(Color.accentColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusBadgesView: some View {
        VStack(spacing: 8) {
            permissionStatusRow(
                title: viewModel.permissionModel == .modernMacOS27_3Plus ? "輔助使用（覆蓋系統防護）" : "輔助使用",
                granted: viewModel.snapshot.isAccessibilityGranted,
                buttonTitle: "開啟頁面"
            ) {
                viewModel.openAccessibilityAndRequest()
            }

            permissionStatusRow(
                title: "輸入監控（全域按鍵讀取）",
                granted: viewModel.snapshot.inputMonitoring,
                buttonTitle: "開啟頁面"
            ) {
                viewModel.openInputMonitoring()
            }
        }
    }

    private func permissionStatusRow(
        title: String,
        granted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.callout)
            Spacer()
            if granted {
                Text("已授權")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var footerButtons: some View {
        HStack {
            Button("授權後無反應？重新啟動") {
                viewModel.relaunchApp()
            }
            .buttonStyle(.link)
            .font(.caption)

            Spacer()

            Button("完成") {
                viewModel.onClose?()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
