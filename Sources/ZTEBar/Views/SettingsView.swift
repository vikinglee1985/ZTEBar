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
    @Published var mihomoSecretInput: String = ""
    @Published var mihomoPortInput: String = "9090"
    @Published var mihomoStatusMessage: String?
    @Published var mihomoStatusIsError: Bool = false
    @Published var isVerifyingMihomo: Bool = false
    @Published var savedMihomoAccounts: [String] = []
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
        .frame(width: 560, height: 500)
        .onAppear {
            uiState.savedAccounts = monitor.keychain.allSavedAccounts()
            uiState.savedMihomoAccounts = monitor.keychain.allSavedMihomoAccounts()
            uiState.mihomoPortInput = String(settings.mihomoPort)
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

            Section("代理控制（Mihomo）") {
                Toggle("启用代理控制（Mihomo）", isOn: $settings.enableProxyControl)
                Text("开启后将自动探测已连设备网关的 Mihomo REST API，提供代理开关、规则/全局/直连切换、节点测速与订阅更新；关闭则完全隐藏代理模块并不做端口探测。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.enableProxyControl {
                    Picker("菜单栏代理指示", selection: Binding(
                        get: { settings.menuBarProxyIndicatorStyle },
                        set: { settings.menuBarProxyIndicatorStyle = $0 }
                    )) {
                        ForEach(MenuBarProxyIndicatorStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }

                    Toggle("切换模式或节点时自动清理旧长连接", isOn: $settings.autoCloseConnectionsOnSwitch)
                }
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

    // MARK: - Tab 2: Devices & Router Login Passwords

    private var selectedTargetDevice: ZTEDeviceSnapshot? {
        monitor.devices.first(where: { $0.id == uiState.selectedTargetDeviceID }) ?? monitor.activeDevice
    }

    private var loginActionButtonTitle: String {
        if uiState.isVerifyingPassword {
            return "登录验证中…"
        }
        switch settings.routerPasswordPersistenceMode {
        case .permanentAutoLogin:
            return "验证并永久保存"
        case .memoryOnly:
            return "登录（仅本次运行暂存）"
        case .sessionOnly:
            return "仅本次登录"
        }
    }

    private var passwordPolicyDescription: String {
        switch settings.routerPasswordPersistenceMode {
        case .sessionOnly:
            return "不勾选则仅登录当前设备会话，不保存密码，将按路由器后台超时周期自动失效。"
        case .memoryOnly:
            return "仅勾选「保存登录密码」但未勾选「自动登录」：密码不会永久写入磁盘，仅暂存于本次运行内存，会话仍按设备超时周期失效；退出应用后自动清除。"
        case .permanentAutoLogin:
            return "已同时勾选「保存登录密码」与「自动登录」：密码将使用本机 AES-256-GCM 永久加密保存，设备会话失效或切换热点时自动重登。"
        }
    }

    private var devicesAndAuthTab: some View {
        Form {
            Section("设备后台登录与密码管理") {
                if monitor.devices.isEmpty {
                    Text("当前未检测到在线设备。连接 U30 Air 或 F50 Pro 后可在此登录设备后台。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("目标设备", selection: $uiState.selectedTargetDeviceID) {
                        ForEach(monitor.devices) { dev in
                            Text("\(dev.displayTitle)（\(dev.host) · \(dev.id)）").tag(dev.id)
                        }
                    }

                    SecureField("输入 Web 后台管理密码（默认通常为 admin）", text: $uiState.passwordInput)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 18) {
                        Toggle("保存登录密码", isOn: Binding(
                            get: { settings.saveRouterPassword },
                            set: { newValue in
                                settings.setSaveRouterPassword(newValue)
                                if !newValue {
                                    monitor.clearSessionPasswords()
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)

                        Toggle("自动登录", isOn: Binding(
                            get: { settings.autoLoginRouter },
                            set: { newValue in
                                settings.setAutoLoginRouter(newValue)
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(!settings.saveRouterPassword)
                    }

                    Text(passwordPolicyDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let target = selectedTargetDevice {
                    HStack(spacing: 8) {
                        Button(loginActionButtonTitle) {
                            verifyAndSaveSelectedDevice()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(uiState.passwordInput.isEmpty || uiState.isVerifyingPassword)

                        if settings.routerPasswordPersistenceMode == .memoryOnly,
                           monitor.hasSessionPassword(for: target.id),
                           target.authState != .authenticated {
                            Button("用暂存密码重登") {
                                reloginSelectedDeviceWithSessionPassword()
                            }
                            .disabled(uiState.isVerifyingPassword)
                        }

                        if target.authState == .authenticated, !settings.shouldPersistAndAutoLoginRouter {
                            Button("注销当前会话") {
                                Task {
                                    await monitor.logoutSession(for: target.id, host: target.host)
                                    uiState.loginStatusIsError = false
                                    uiState.loginStatusMessage = "已注销当前会话"
                                }
                            }
                            .disabled(uiState.isVerifyingPassword)
                        }
                    }

                    if let msg = uiState.loginStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(uiState.loginStatusIsError ? .red : .green)
                            .lineLimit(2)
                    }
                }

                if !uiState.savedAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("已永久加密保存的设备凭据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !settings.shouldPersistAndAutoLoginRouter {
                            Text("当前未同时开启「保存登录密码」与「自动登录」，以上凭据不会用于自动登录（同时勾选上方两项后立即生效，或点击右侧删除）。")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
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

            if settings.enableProxyControl {
                Section("Mihomo API 设置（默认端口 9090，无密钥可留空）") {
                    HStack {
                        TextField("API 端口（默认 9090）", text: $uiState.mihomoPortInput)
                            .monospacedDigit()
                        Button("应用端口") {
                            if let parsed = Int(uiState.mihomoPortInput.trimmingCharacters(in: .whitespacesAndNewlines)),
                               (1...65535).contains(parsed) {
                                settings.mihomoPort = parsed
                                uiState.mihomoStatusIsError = false
                                uiState.mihomoStatusMessage = "端口已更新为 \(parsed)"
                                Task { await monitor.refreshActiveMihomo() }
                            } else {
                                uiState.mihomoStatusIsError = true
                                uiState.mihomoStatusMessage = "请输入 1-65535 的有效端口号"
                            }
                        }
                    }

                    if !monitor.devices.isEmpty {
                        SecureField("可选：输入当前设备的 Mihomo Secret（无密钥留空即可）", text: $uiState.mihomoSecretInput)
                        HStack {
                            Button(uiState.isVerifyingMihomo ? "测试中…" : "测试连接并保存密钥") {
                                verifyAndSaveMihomoSecret()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(uiState.isVerifyingMihomo)

                            if let msg = uiState.mihomoStatusMessage {
                                Text(msg)
                                    .font(.caption)
                                    .foregroundStyle(uiState.mihomoStatusIsError ? .red : .green)
                                    .lineLimit(2)
                            }
                        }
                    }

                    if !uiState.savedMihomoAccounts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("已加密保存的 Mihomo Secret")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(uiState.savedMihomoAccounts, id: \.self) { account in
                                HStack {
                                    Label(account, systemImage: "lock.shield")
                                        .font(.system(size: 12))
                                    Spacer()
                                    Button("删除") {
                                        Task {
                                            await monitor.deleteMihomoSecret(for: account)
                                            uiState.savedMihomoAccounts = monitor.keychain.allSavedMihomoAccounts()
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
        guard let target = selectedTargetDevice else {
            return
        }
        let persistenceMode = settings.routerPasswordPersistenceMode
        uiState.isVerifyingPassword = true
        uiState.loginStatusMessage = nil

        Task {
            let result = await monitor.saveAndVerifyPassword(uiState.passwordInput, for: target.id, host: target.host)
            uiState.isVerifyingPassword = false
            uiState.savedAccounts = monitor.keychain.allSavedAccounts()
            handleLoginResult(result, mode: persistenceMode, clearInput: true)
        }
    }

    private func reloginSelectedDeviceWithSessionPassword() {
        guard let target = selectedTargetDevice else { return }
        let persistenceMode = settings.routerPasswordPersistenceMode
        uiState.isVerifyingPassword = true
        uiState.loginStatusMessage = nil

        Task {
            let result = await monitor.reloginWithSessionPassword(for: target.id, host: target.host)
            uiState.isVerifyingPassword = false
            uiState.savedAccounts = monitor.keychain.allSavedAccounts()
            if let result {
                handleLoginResult(result, mode: persistenceMode, clearInput: false)
            } else {
                uiState.loginStatusIsError = true
                uiState.loginStatusMessage = "未找到本次运行的暂存密码，请重新输入"
            }
        }
    }

    private func handleLoginResult(_ result: AuthState, mode: RouterPasswordPersistenceMode, clearInput: Bool) {
        switch result {
        case .authenticated:
            if clearInput {
                uiState.passwordInput = ""
            }
            uiState.loginStatusIsError = false
            switch mode {
            case .permanentAutoLogin:
                uiState.loginStatusMessage = "登录成功，已永久加密保存并开启自动登录！"
            case .memoryOnly:
                uiState.loginStatusMessage = "登录成功（密码仅暂存于本次运行内存，会话按设备超时失效）"
            case .sessionOnly:
                uiState.loginStatusMessage = "登录成功（未保存密码，将按设备后台超时周期自动失效）"
            }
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

    private func verifyAndSaveMihomoSecret() {
        guard let target = monitor.devices.first(where: { $0.id == uiState.selectedTargetDeviceID }) ?? monitor.activeDevice else {
            return
        }
        if let parsed = Int(uiState.mihomoPortInput.trimmingCharacters(in: .whitespacesAndNewlines)),
           (1...65535).contains(parsed) {
            settings.mihomoPort = parsed
        }
        uiState.isVerifyingMihomo = true
        uiState.mihomoStatusMessage = nil

        Task {
            let err = await monitor.saveAndVerifyMihomoSecret(uiState.mihomoSecretInput, for: target.id, host: target.host)
            uiState.isVerifyingMihomo = false
            uiState.savedMihomoAccounts = monitor.keychain.allSavedMihomoAccounts()
            if let err {
                uiState.mihomoStatusIsError = true
                uiState.mihomoStatusMessage = err
            } else {
                uiState.mihomoSecretInput = ""
                uiState.mihomoStatusIsError = false
                uiState.mihomoStatusMessage = "Mihomo 连接验证成功！"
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
