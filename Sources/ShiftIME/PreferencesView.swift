import AppKit
import ServiceManagement
import ShiftIMECore
import SwiftUI

struct ExcludedApplicationRow: Identifiable, Equatable {
    let bundleIdentifier: String
    let displayName: String
    let icon: NSImage?
    let isShiftBypassed: Bool
    let isPinyinWidthBypassed: Bool

    var id: String { bundleIdentifier }
}

struct RunningAppChoice: Identifiable, Equatable {
    let bundleIdentifier: String
    let displayName: String
    var id: String { bundleIdentifier }
}

@MainActor
final class PreferencesViewModel: ObservableObject {
    @Published private(set) var excludedApplications: [ExcludedApplicationRow] = []
    @Published private(set) var runningApps: [RunningAppChoice] = []
    @Published private(set) var permissionSnapshot = AccessibilityPermission.snapshot()
    @Published private(set) var permissionModel = AccessibilityPermission.permissionModel
    @Published private(set) var recoveryState: PermissionRecoveryState = .firstTimeSetup
    @Published private(set) var osVersion = AccessibilityPermission.osVersionDescription
    @Published private(set) var hotkeyStatusDescription = SymbolicHotkeyReader.statusDescription
    enum LoginStatus { case notRegistered, enabled, requiresApproval }
    @Published private(set) var launchAtLoginStatus: LoginStatus = .notRegistered
    @Published private(set) var launchAtLoginError: String?
    @Published private(set) var currentSource: InputSourceDescriptor
    @Published private(set) var lastTelemetry: SwitchTelemetry?
    @Published var sandboxText = ""
    @Published var selectedTab: Int = 0

    var onAddExcludedApp: (() -> Void)?
    var onOpenPermissionGuide: (() -> Void)?
    var isTapRunningProvider: (() -> Bool)?
    var currentSourceProvider: (() -> InputSourceDescriptor)?
    var lastTelemetryProvider: (() -> SwitchTelemetry?)?

    private let settings: SettingsStore
    private var displayNameCache: [String: String] = [:]
    private var iconCache: [String: NSImage] = [:]
    nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?

    init(settings: SettingsStore, initialSource: InputSourceDescriptor) {
        self.settings = settings
        self.currentSource = initialSource
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .shiftIMESettingsDidChange,
            object: settings,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        refresh()
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    func binding(for keyPath: ReferenceWritableKeyPath<SettingsStore, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { self.settings[keyPath: keyPath] = $0 }
        )
    }

    var triggerSideBinding: Binding<ShiftTriggerSide> {
        Binding(
            get: { self.settings.shiftTriggerSide },
            set: { self.settings.shiftTriggerSide = $0 }
        )
    }

    var maxTapDurationBinding: Binding<Int> {
        Binding(
            get: { self.settings.maxShiftTapDurationMs },
            set: { self.settings.maxShiftTapDurationMs = $0 }
        )
    }

    var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { self.launchAtLoginStatus == .enabled },
            set: { self.setLaunchAtLogin($0) }
        )
    }

    func shiftBypassBinding(for bundleIdentifier: String) -> Binding<Bool> {
        Binding(
            get: { self.settings.isShiftBypassed(for: bundleIdentifier) },
            set: { self.settings.setShiftBypassed($0, bundleIdentifier: bundleIdentifier) }
        )
    }

    func pinyinWidthBypassBinding(for bundleIdentifier: String) -> Binding<Bool> {
        Binding(
            get: { self.settings.isPinyinWidthBypassed(for: bundleIdentifier) },
            set: { self.settings.setPinyinWidthBypassed($0, bundleIdentifier: bundleIdentifier) }
        )
    }

    func addBypassedApp(bundleIdentifier: String) {
        settings.setBypassed(true, bundleIdentifier: bundleIdentifier)
        refresh()
    }

    func removeExcludedApp(_ bundleIdentifier: String) {
        settings.setBypassed(false, bundleIdentifier: bundleIdentifier)
    }

    func addExcludedApp() {
        onAddExcludedApp?()
    }

    func openPermissionGuide() {
        onOpenPermissionGuide?()
    }

    func relaunchApp() {
        AccessibilityPermission.relaunchApplication()
    }

    func refreshRunningApps() {
        let ownBundleID = Bundle.main.bundleIdentifier
        let excluded = settings.excludedApplicationBundleIDs
        var seen = Set<String>()
        var choices: [RunningAppChoice] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular || app.bundleIdentifier == nil,
                  let identity = ForegroundApplicationInfo.from(app),
                  identity.bundleIdentifier != ownBundleID,
                  !excluded.contains(identity.bundleIdentifier),
                  seen.insert(identity.bundleIdentifier).inserted else { continue }
            choices.append(RunningAppChoice(
                bundleIdentifier: identity.bundleIdentifier,
                displayName: identity.localizedName
            ))
        }
        runningApps = choices.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    func refresh() {
        objectWillChange.send()
        excludedApplications = settings.excludedApplicationBundleIDs
            .map { bundleID in
                ExcludedApplicationRow(
                    bundleIdentifier: bundleID,
                    displayName: cachedDisplayName(for: bundleID),
                    icon: cachedIcon(for: bundleID),
                    isShiftBypassed: settings.isShiftBypassed(for: bundleID),
                    isPinyinWidthBypassed: settings.isPinyinWidthBypassed(for: bundleID)
                )
            }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }

        let tapRunning = isTapRunningProvider?() ?? false
        permissionSnapshot = AccessibilityPermission.snapshot(isEventTapRunning: tapRunning)
        permissionModel = AccessibilityPermission.permissionModel
        osVersion = AccessibilityPermission.osVersionDescription
        recoveryState = AccessibilityPermission.recoveryState(settings: settings, isEventTapRunning: tapRunning)
        hotkeyStatusDescription = SymbolicHotkeyReader.statusDescription
        if let source = currentSourceProvider?() {
            currentSource = source
        }
        lastTelemetry = lastTelemetryProvider?()
        refreshRunningApps()
    }

    /// Kept out of `refresh()`, which runs on every input source switch: macOS 12
    /// resolves each login item on the main thread, where the event tap also runs.
    func refreshLoginStatus() {
        if #available(macOS 13, *) {
            switch SMAppService.mainApp.status {
            case .enabled: launchAtLoginStatus = .enabled
            case .requiresApproval: launchAtLoginStatus = .requiresApproval
            default: launchAtLoginStatus = .notRegistered
            }
        } else {
            do {
                launchAtLoginStatus = try LoginItem12.update() ? .enabled : .notRegistered
                launchAtLoginError = nil
            } catch {
                launchAtLoginError = error.localizedDescription
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if #available(macOS 13, *) {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } else {
                launchAtLoginStatus = try LoginItem12.update(enabled) ? .enabled : .notRegistered
                return
            }
        } catch {
            refreshLoginStatus()
            launchAtLoginError = error.localizedDescription
            return
        }
        refreshLoginStatus()
    }

    private func cachedDisplayName(for bundleIdentifier: String) -> String {
        if let cached = displayNameCache[bundleIdentifier] {
            return cached
        }
        let resolved: String
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
           let bundle = Bundle(url: url) {
            resolved = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? bundleIdentifier
        } else {
            resolved = bundleIdentifier
        }
        displayNameCache[bundleIdentifier] = resolved
        return resolved
    }

    private func cachedIcon(for bundleIdentifier: String) -> NSImage {
        if let cached = iconCache[bundleIdentifier] {
            return cached
        }
        let icon: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else if FileManager.default.fileExists(atPath: bundleIdentifier) {
            icon = NSWorkspace.shared.icon(forFile: bundleIdentifier)
        } else {
            icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        iconCache[bundleIdentifier] = icon
        return icon
    }
}

struct PreferencesView: View {
    @ObservedObject var viewModel: PreferencesViewModel

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            generalTab
                .tabItem {
                    Label("一般", systemImage: "switch.2")
                }
                .tag(0)

            applicationsTab
                .tabItem {
                    Label("應用程式", systemImage: "app.badge.checkmark")
                }
                .tag(1)

            permissionsAndDiagnosticsTab
                .tabItem {
                    Label("權限與測試", systemImage: "hand.raised.shield")
                }
                .tag(2)
        }
        .frame(width: 580, height: 520)
    }

    @ViewBuilder
    private func settingsForm<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if #available(macOS 13, *) {
            Form { content() }.formStyle(.grouped)
        } else {
            ScrollView {
                Form { content() }.padding(16)
            }
        }
    }

    private var generalTab: some View {
        settingsForm {
            Section("Windows 風格 Shift 切換") {
                Toggle("啟用單按 Shift 切換中英文", isOn: viewModel.binding(for: \.shiftToggleEnabled))

                Picker("觸發按鍵", selection: viewModel.triggerSideBinding) {
                    Text("任一 Shift").tag(ShiftTriggerSide.either)
                    Text("僅左 Shift").tag(ShiftTriggerSide.leftOnly)
                    Text("僅右 Shift").tag(ShiftTriggerSide.rightOnly)
                }
                .pickerStyle(.segmented)

                Picker("長按忽略閾值", selection: viewModel.maxTapDurationBinding) {
                    Text("250 ms（靈敏）").tag(250)
                    Text("350 ms（Windows 推薦）").tag(350)
                    Text("500 ms（寬鬆）").tag(500)
                    Text("不限制").tag(0)
                }
                Text("按住 Shift 超過閾值後放開（未輸入其他鍵）將不會誤觸切換。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("進階快捷鍵與切換引擎") {
                Toggle("啟用 Shift + Space 拼音全形／半形切換", isOn: viewModel.binding(for: \.pinyinWidthToggleEnabled))
                Toggle("原生系統熱鍵切換（無焦點閃爍 · 推薦）", isOn: viewModel.binding(for: \.preferNativeHotkeySwitch))
                Text("透過 macOS 系統「選擇上一個輸入來源」熱鍵直接切換，不搶視窗焦點、支援多輸入法；在 Muse 等 App 中可避免拼音失效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Text("系統「選擇上一個輸入來源」熱鍵")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(viewModel.hotkeyStatusDescription)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Toggle("焦點刷新相容模式（僅在系統熱鍵停用時啟用）", isOn: viewModel.binding(for: \.allowFocusHandoffFallback))
                Toggle("macOS 未在游標旁顯示輸入法提示時，改在螢幕中央顯示", isOn: viewModel.binding(for: \.showCenterHUDAsFallback))
            }

            Section("系統與圖標顯示") {
                Toggle("開機時自動啟動 ShiftIME", isOn: viewModel.launchAtLoginBinding)
                if viewModel.launchAtLoginStatus == .requiresApproval {
                    Text("需在「系統設定 → 一般 → 登入項目」核准。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let error = viewModel.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle("在選單列顯示圖標", isOn: viewModel.binding(for: \.showStatusItem))
                Toggle("在 Dock 顯示圖標", isOn: viewModel.binding(for: \.showDockIcon))
                Text("若同時隱藏選單列與 Dock 圖標，可再次從 Finder 開啟 ShiftIME 以回到設定。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var applicationsTab: some View {
        settingsForm {
            Section("自動放行") {
                Toggle("在遠端軟體與遊戲中自動放行兩項快捷鍵", isOn: viewModel.binding(for: \.automaticallyBypassRemoteAppsAndGames))
                Text("自動辨識遠端桌面、串流工具、macOS 遊戲分類與 Steam / GOG / Epic 遊戲路徑。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("自訂放行應用程式清單") {
                if viewModel.excludedApplications.isEmpty {
                    Text("尚未加入任何應用程式。可點擊下方按鈕加入，或從執行中的 App 直接選取。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 18)
                } else {
                    ForEach(viewModel.excludedApplications) { app in
                        HStack(spacing: 10) {
                            if let icon = app.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 22, height: 22)
                            }
                            Text(app.displayName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(app.bundleIdentifier)
                            Spacer(minLength: 8)
                            Toggle("Shift", isOn: viewModel.shiftBypassBinding(for: app.bundleIdentifier))
                                .toggleStyle(.checkbox)
                            Toggle("Shift + Space", isOn: viewModel.pinyinWidthBypassBinding(for: app.bundleIdentifier))
                                .toggleStyle(.checkbox)
                            Button {
                                viewModel.removeExcludedApp(app.bundleIdentifier)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("移除 \(app.displayName)")
                        }
                    }
                }

                HStack {
                    Menu("從執行中 App 加入") {
                        if viewModel.runningApps.isEmpty {
                            Text("沒有可加入的執行中 App")
                        } else {
                            ForEach(viewModel.runningApps) { app in
                                Button(app.displayName) {
                                    viewModel.addBypassedApp(bundleIdentifier: app.bundleIdentifier)
                                }
                            }
                        }
                    }
                    .onAppear { viewModel.refreshRunningApps() }

                    Spacer()

                    Button("加入 App…") {
                        viewModel.addExcludedApp()
                    }
                }
            }
        }
    }

    private var permissionsAndDiagnosticsTab: some View {
        settingsForm {
            Section("系統權限狀態（\(viewModel.osVersion)）") {
                if viewModel.recoveryState == .staleAfterUpdate {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("偵測到應用程式更新，舊版授權已失效。請開啟引導視窗移除舊項目並重新拖入授權。")
                            .font(.caption)
                    }
                }

                statusRow(
                    title: viewModel.permissionModel == .modernMacOS27_3Plus ? "輔助使用（覆蓋系統防護）" : "輔助使用",
                    ok: viewModel.permissionSnapshot.isAccessibilityGranted,
                    okLabel: "已授權",
                    failLabel: "未授權"
                )
                statusRow(
                    title: "輸入監控（全域按鍵讀取）",
                    ok: viewModel.permissionSnapshot.inputMonitoring,
                    okLabel: "已授權",
                    failLabel: "未授權"
                )
                statusRow(
                    title: "鍵盤監聽引擎（CGEventTap）",
                    ok: viewModel.permissionSnapshot.isEventTapRunning,
                    okLabel: "運作中",
                    failLabel: "未啟動"
                )

                HStack {
                    Button("開啟浮動拖曳授權引導…") {
                        viewModel.openPermissionGuide()
                    }
                    .buttonStyle(.borderedProminent)

                    Spacer()

                    Button("重新檢查") {
                        viewModel.refresh()
                    }
                    Button("重新啟動 ShiftIME") {
                        viewModel.relaunchApp()
                    }
                }
            }

            Section("即時測試沙盒與切換遙測") {
                TextField(
                    "測試輸入",
                    text: $viewModel.sandboxText,
                    prompt: Text("在此點擊並測試按 Shift 切換後輸入中文或英文…")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)

                HStack {
                    Text("目前輸入法")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(viewModel.currentSource.name) (\(viewModel.currentSource.shortLabel))")
                        .font(.callout.weight(.medium))
                }

                if let telemetry = viewModel.lastTelemetry {
                    HStack {
                        Text("上次切換效能")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(telemetry.elapsedMilliseconds) ms · \(telemetry.path.rawValue)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func statusRow(title: String, ok: Bool, okLabel: String, failLabel: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(title)
            Spacer()
            Text(ok ? okLabel : failLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(ok ? .green : .orange)
        }
    }
}
