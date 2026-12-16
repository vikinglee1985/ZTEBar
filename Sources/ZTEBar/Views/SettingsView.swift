import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class SettingsUIState: ObservableObject {
    @Published var selectedTargetDeviceID: String = ""
    @Published var passwordInput: String = ""
    @Published var manualHostInput: String = ""
    @Published var loginStatusMessage: String?
    @Published var loginStatusIsError: Bool = false
    @Published var isVerifyingPassword: Bool = false
    @Published var savedAccounts: [String] = []
    @Published var launchAtLoginToggle: Bool = false
    @Published var launchAtLoginError: String?
}

public struct SettingsView: View {
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var settings: AppSettings

    @StateObject private var uiState = SettingsUIState()

    public init(monitor: DeviceMonitor, settings: AppSettings) {
        self.monitor = monitor
        self.settings = settings
    }

    public var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用与菜单栏", systemImage: "menubar.rectangle") }

            devicesAndAuthTab
                .tabItem { Label("设备与密码", systemImage: "key.fill") }

            notificationsAndPollingTab
                .tabItem { Label("通知与刷新", systemImage: "bell.badge") }

            diagnosticsTab
                .tabItem { Label("接口诊断", systemImage: "stethoscope") }
        }
        .padding(16)
        .frame(width: 540, height: 430)
        .onAppear {
            uiState.savedAccounts = monitor.keychain.allSavedAccounts()
            uiState.launchAtLoginToggle = settings.launchAtLoginEnabled
            if uiState.selectedTargetDeviceID.isEmpty, let first = monitor.activeDevice {
                uiState.selectedTargetDeviceID = first.id
            }
        }
    }

    // MARK: - Tab 1: General & Menu Bar

    private var generalTab: some View {
        Form {
            Section("顶部菜单栏样式") {
                Picker("显示风格", selection: Binding(
                    get: { settings.menuBarDisplayStyle },
                    set: { settings.menuBarDisplayStyle = $0 }
                )) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }

                Toggle("未连接 U30 Air / F50 Pro 时自动隐藏菜单栏图标", isOn: $settings.autoHideWhenOffline)
                Text("开启自动隐藏后，断开随身 Wi-Fi 时顶部图标会消失；如需打开设置，重新在「应用程序」或 Spotlight 启动 ZTEBar 即可。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("系统集成") {
                Toggle("开机自动启动 ZTEBar", isOn: Binding(
                    get: { uiState.launchAtLoginToggle },
                    set: { newValue in
                        uiState.launchAtLoginError = settings.setLaunchAtLogin(newValue)
                        uiState.launchAtLoginToggle = settings.launchAtLoginEnabled
                    }
                ))
                if let err = uiState.launchAtLoginError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Devices & Keychain Passwords

    private var devicesAndAuthTab: some View {
        Form {
            Section("配置设备后台密码（安全存储于 macOS 钥匙串）") {
                if monitor.devices.isEmpty {
                    Text("当前未检测到在线设备。连接 U30 Air 或 F50 Pro 后可在此一键验证并保存该设备的后台密码。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("目标设备", selection: $uiState.selectedTargetDeviceID) {
                        ForEach(monitor.devices) { dev in
                            Text("\(dev.displayTitle)（\(dev.host) · \(dev.id)）").tag(dev.id)
                        }
                    }

                    SecureField("输入 Web 后台管理密码（默认通常为 admin）", text: $uiState.passwordInput)

                    HStack {
                        Button(uiState.isVerifyingPassword ? "验证中…" : "验证并保存到钥匙串") {
                            verifyAndSaveSelectedDevice()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(uiState.passwordInput.isEmpty || uiState.isVerifyingPassword)

                        if let msg = uiState.loginStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(uiState.loginStatusIsError ? .red : .green)
                                .lineLimit(2)
                        }
                    }
                }

                if !uiState.savedAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("钥匙串中已保存的设备凭据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(uiState.savedAccounts, id: \.self) { account in
                            HStack {
                                Label(account, systemImage: "key.horizontal.fill")
                                    .font(.system(size: 12))
                                Spacer()
                                Button("删除") {
                                    let host = monitor.devices.first(where: { $0.id == account })?.host
                                    Task {
                                        await monitor.deletePassword(for: account, host: host)
                                        uiState.savedAccounts = monitor.keychain.allSavedAccounts()
                                    }
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.red)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Section("自定义探测网关 IP（默认自动扫描 Wi-Fi 与 USB 活跃网卡）") {
                HStack {
                    TextField("例如 192.168.0.1 或 192.168.8.1", text: $uiState.manualHostInput)
                    Button("添加") {
                        settings.addCustomGateway(uiState.manualHostInput)
                        uiState.manualHostInput = ""
                        Task { await monitor.refreshNow() }
                    }
                    .disabled(uiState.manualHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(settings.customGateways, id: \.self) { gw in
                    HStack {
                        Text(gw).monospacedDigit()
                        Spacer()
                        Button("移除") {
                            settings.removeCustomGateway(gw)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: monitor.devices) { _, newDevices in
            if uiState.selectedTargetDeviceID.isEmpty, let first = newDevices.first {
                uiState.selectedTargetDeviceID = first.id
            }
        }
    }

    private func verifyAndSaveSelectedDevice() {
        guard let target = monitor.devices.first(where: { $0.id == uiState.selectedTargetDeviceID }) ?? monitor.activeDevice else {
            return
        }
        uiState.isVerifyingPassword = true
        uiState.loginStatusMessage = nil

        Task {
            let result = await monitor.saveAndVerifyPassword(uiState.passwordInput, for: target.id, host: target.host)
            uiState.isVerifyingPassword = false
            uiState.savedAccounts = monitor.keychain.allSavedAccounts()
            switch result {
            case .authenticated:
                uiState.passwordInput = ""
                uiState.loginStatusIsError = false
                uiState.loginStatusMessage = "验证成功，已存入钥匙串并解锁完整数据！"
            case .invalidPassword(let reason):
                uiState.loginStatusIsError = true
                uiState.loginStatusMessage = reason
            case .accountLocked:
                uiState.loginStatusIsError = true
                uiState.loginStatusMessage = "连续输错次数过多，路由器后台已临时锁定"
            case .unauthenticated:
                uiState.loginStatusIsError = true
                uiState.loginStatusMessage = "无法连接到设备后台"
            }
        }
    }

    // MARK: - Tab 3: Notifications & Polling

    private var notificationsAndPollingTab: some View {
        Form {
            Section("macOS 系统通知提醒") {
                Toggle("U30 Air 低电量提醒", isOn: $settings.notifyLowBattery)
                if settings.notifyLowBattery {
                    Stepper(
                        "低电量提醒阈值：\(settings.lowBatteryThreshold)%",
                        value: $settings.lowBatteryThreshold,
                        in: 10...45,
                        step: 5
                    )
                }

                Toggle("收到新 SIM 卡短信时推送系统通知", isOn: $settings.notifyNewSMS)
                Text("系统通知需要以 ZTEBar.app 身份运行并在「系统设置 → 通知」中允许通知权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("智能自适应轮询频率") {
                Stepper(
                    "弹窗展开时刷新间隔：\(Int(settings.activePollingInterval)) 秒",
                    value: $settings.activePollingInterval,
                    in: 1...10,
                    step: 1
                )
                Stepper(
                    "弹窗收起时后台间隔：\(Int(settings.backgroundPollingInterval)) 秒",
                    value: $settings.backgroundPollingInterval,
                    in: 5...60,
                    step: 5
                )
                Text("未连接到目标设备时将自动暂停轮询以节省电量，并在 Wi-Fi 切换或 USB 插拔时立即自动唤醒扫描。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 4: Raw API Diagnostics

    private var diagnosticsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("原始接口诊断数据（敏感字段已脱敏）")
                    .font(.headline)
                Spacer()
                Button("刷新") {
                    Task { await monitor.refreshNow() }
                }
                Button("复制 JSON") {
                    if let json = monitor.activeDevice?.rawDiagnosticJSON {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(json, forType: .string)
                    }
                }
                .disabled(monitor.activeDevice == nil)

                Button("导出文件…") {
                    exportDiagnostics()
                }
                .disabled(monitor.activeDevice == nil)
            }

            if let device = monitor.activeDevice {
                ScrollView {
                    Text(device.rawDiagnosticJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                )
            } else {
                Spacer()
                Text("当前无在线设备，连接 U30 Air 或 F50 Pro 后可查看实时接口字段。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            }
        }
    }

    private func exportDiagnostics() {
        guard let device = monitor.activeDevice else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ZTEBar-\(device.kind.shortLabel.replacingOccurrences(of: " ", with: ""))-\(Int(Date().timeIntervalSince1970)).json"
        if panel.runModal() == .OK, let url = panel.url {
            try? device.rawDiagnosticJSON.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
