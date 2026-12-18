import AppKit
import SwiftUI

private enum PopoverTab: String, CaseIterable {
    case device = "设备状态"
    case proxy = "代理控制"
}

@MainActor
private final class PopoverUIState: ObservableObject {
    @Published var selectedTab: PopoverTab = .device
    @Published var isTogglingQuickProxy = false
    @Published var switchingSIMSlotID: String?
    @Published var isUpdatingSmartSwitch = false
    @Published var simSwitchMessage: String?
    @Published var simSwitchIsError = false
    @Published var stationsExpanded = false
    @Published var smsExpanded = true
    @Published var showAllSMS = false
    @Published var expandedSMSIDs: Set<String> = []
    @Published var pendingDeleteSMSID: String?
    @Published var busySMSIDs: Set<String> = []
    @Published var isMarkingAllRead = false
    @Published var isComposingSMS = false
    @Published var composeRecipient = ""
    @Published var composeBody = ""
    @Published var isSendingSMS = false
    @Published var smsStatusMessage: String?
    @Published var smsStatusIsError = false
    @Published var copiedFeedback: String?
}

public struct PopoverDashboardView: View {
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var settings: AppSettings
    let onOpenSettings: () -> Void

    @StateObject private var uiState = PopoverUIState()

    public init(
        monitor: DeviceMonitor,
        settings: AppSettings,
        onOpenSettings: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.settings = settings
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let device = monitor.activeDevice {
                if monitor.devices.count > 1 {
                    deviceSwitcherBar
                    Divider()
                }
                if shouldShowProxyTab {
                    popoverTabBar
                    Divider()
                }
                if shouldShowProxyTab && uiState.selectedTab == .proxy {
                    ProxyControlView(
                        monitor: monitor,
                        settings: settings,
                        onOpenSettings: onOpenSettings
                    )
                    .padding(10)
                    .frame(height: 540, alignment: .top)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 10) {
                            headerOverviewCard(device)
                            if settings.enableProxyControl {
                                compactProxyQuickBar
                            }
                            if let simSwitch = device.simSwitch {
                                simSwitchCard(device, simSwitch: simSwitch)
                            }
                            batteryAndTempCard(device)
                            trafficCard(device)
                            rfSignalCard(device)
                            stationsCard(device)
                            smsCard(device)
                        }
                        .padding(12)
                    }
                    .frame(height: 540)
                }
            } else {
                offlineView
            }

            Divider()
            footerBar
        }
        .frame(width: 384)
    }

    // MARK: - Multi-Device Switcher

    private var deviceSwitcherBar: some View {
        HStack(spacing: 6) {
            ForEach(monitor.devices) { dev in
                let isSelected = dev.id == monitor.activeDevice?.id
                Button {
                    monitor.selectDevice(dev.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: dev.connectionMedium.sfSymbol)
                            .font(.system(size: 10))
                        Text(dev.displayTitle)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Dual Tab Switcher & Compact Proxy Bar

    private var shouldShowProxyTab: Bool {
        guard settings.enableProxyControl else { return false }
        switch monitor.activeMihomo {
        case .available, .unauthorized:
            return true
        case .disabled, .unavailable:
            return false
        }
    }

    private var popoverTabBar: some View {
        HStack(spacing: 6) {
            ForEach(PopoverTab.allCases, id: \.self) { tab in
                let isSelected = uiState.selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        uiState.selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab == .device ? "wifi.router" : "globe.asia.australia.fill")
                            .font(.system(size: 11))
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        if tab == .proxy, let snap = monitor.activeMihomoSnapshot {
                            Circle()
                                .fill(snap.mode.isProxyEnabled ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 0.8)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var compactProxyQuickBar: some View {
        switch monitor.activeMihomo {
        case .available(let snap):
            DashboardCard {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            uiState.selectedTab = .proxy
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: snap.mode.isProxyEnabled ? "globe.asia.australia.fill" : "arrow.right.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(snap.mode.isProxyEnabled ? Color.accentColor : Color.orange)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text("Mihomo")
                                        .font(.system(size: 11, weight: .semibold))
                                    statusPill(
                                        text: snap.mode.title,
                                        color: snap.mode == .direct ? .orange : (snap.mode == .global ? .purple : .green)
                                    )
                                }
                                Text(snap.primaryExitDisplayName)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Spacer(minLength: 4)
                            Text("切换 ›")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Toggle("", isOn: Binding(
                        get: { snap.mode.isProxyEnabled },
                        set: { enabled in
                            uiState.isTogglingQuickProxy = true
                            Task {
                                _ = await monitor.setProxyEnabled(enabled)
                                uiState.isTogglingQuickProxy = false
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .disabled(uiState.isTogglingQuickProxy)
                }
            }
        case .unauthorized:
            DashboardCard {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text("Mihomo 需要配置 API Secret")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去配置", action: onOpenSettings)
                        .font(.system(size: 11))
                        .buttonStyle(.link)
                }
            }
        case .disabled, .unavailable:
            EmptyView()
        }
    }

    // MARK: - 1.5 SIM / Network Switch Card

    private func simSwitchCard(_ device: ZTEDeviceSnapshot, simSwitch: SIMSwitchInfo) -> some View {
        let builtIn = simSwitch.builtInOptions
        let physical = simSwitch.physicalOptions
        let hasBothTypes = !builtIn.isEmpty && !physical.isEmpty
        let isLoggedIn = device.authState == .authenticated

        return DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label("网络 / SIM 切换", systemImage: "simcard.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if let current = simSwitch.currentOption {
                        statusPill(
                            text: current.title,
                            color: current.isPhysical ? .blue : .teal
                        )
                    }

                    Spacer()

                    if !isLoggedIn {
                        Button("登录以切换", action: onOpenSettings)
                            .font(.system(size: 10))
                            .buttonStyle(.link)
                    } else if !simSwitch.isCurrentPhysical, let smartOn = simSwitch.smartSwitchEnabled {
                        Toggle("智能切卡", isOn: Binding(
                            get: { smartOn },
                            set: { newValue in
                                toggleSmartSIMSwitch(newValue, on: device)
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .disabled(uiState.isUpdatingSmartSwitch || uiState.switchingSIMSlotID != nil)
                    }
                }

                if hasBothTypes {
                    // F50 Pro: Built-in eSIM networks + 2 physical SIM slots
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("内置网络")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .leading)
                            HStack(spacing: 5) {
                                ForEach(builtIn) { option in
                                    simSlotButton(option: option, isCurrent: simSwitch.currentSlot == option.id, device: device)
                                }
                            }
                        }

                        HStack(spacing: 6) {
                            Text("实体卡槽")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .leading)
                            HStack(spacing: 5) {
                                ForEach(physical) { option in
                                    simSlotButton(option: option, isCurrent: simSwitch.currentSlot == option.id, device: device)
                                }
                            }
                        }
                    }
                } else {
                    // U30 Air (built-in dual SIM) or physical-only layout
                    HStack(spacing: 6) {
                        ForEach(simSwitch.options) { option in
                            simSlotButton(option: option, isCurrent: simSwitch.currentSlot == option.id, device: device)
                        }
                    }
                }

                if let msg = uiState.simSwitchMessage {
                    HStack(spacing: 5) {
                        Image(systemName: uiState.simSwitchIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 10))
                        Text(msg)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(2)
                        Spacer()
                    }
                    .foregroundStyle(uiState.simSwitchIsError ? .red : .green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background((uiState.simSwitchIsError ? Color.red : Color.green).opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    private func simSlotButton(option: SIMSlotOption, isCurrent: Bool, device: ZTEDeviceSnapshot) -> some View {
        let isSwitching = uiState.switchingSIMSlotID == option.id
        let isLoggedIn = device.authState == .authenticated
        let tint: Color = option.isPhysical ? .blue : .teal

        return Button {
            guard !isCurrent else { return }
            if !isLoggedIn {
                showSIMSwitchFeedback("请先在设置中配置设备后台密码后再切换", isError: true)
                return
            }
            performSIMSwitch(to: option, on: device)
        } label: {
            HStack(spacing: 4) {
                if isSwitching {
                    ProgressView().controlSize(.mini)
                        .frame(width: 11, height: 11)
                } else {
                    Image(systemName: option.isPhysical ? "simcard.fill" : "antenna.radiowaves.left.and.right")
                        .font(.system(size: 9.5))
                }
                Text(option.shortTitle)
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(isCurrent ? tint.opacity(0.18) : Color.primary.opacity(0.04))
            .foregroundStyle(isCurrent ? tint : Color.primary)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isCurrent ? tint.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(uiState.switchingSIMSlotID != nil)
    }

    private func performSIMSwitch(to option: SIMSlotOption, on device: ZTEDeviceSnapshot) {
        uiState.switchingSIMSlotID = option.id
        uiState.simSwitchMessage = nil
        Task {
            let err = await monitor.switchSIMSlot(option.id, on: device)
            uiState.switchingSIMSlotID = nil
            if let err {
                showSIMSwitchFeedback(err, isError: true)
            } else {
                showSIMSwitchFeedback("已切换至 \(option.title)，正在重新搜网…", isError: false)
            }
        }
    }

    private func toggleSmartSIMSwitch(_ enabled: Bool, on device: ZTEDeviceSnapshot) {
        uiState.isUpdatingSmartSwitch = true
        Task {
            let err = await monitor.setDualSIMSmartSwitch(enabled, on: device)
            uiState.isUpdatingSmartSwitch = false
            if let err {
                showSIMSwitchFeedback(err, isError: true)
            } else {
                showSIMSwitchFeedback(enabled ? "已开启智能切卡" : "已关闭智能切卡", isError: false)
            }
        }
    }

    private func showSIMSwitchFeedback(_ msg: String, isError: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            uiState.simSwitchMessage = msg
            uiState.simSwitchIsError = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            withAnimation(.easeInOut(duration: 0.15)) {
                if uiState.simSwitchMessage == msg {
                    uiState.simSwitchMessage = nil
                }
            }
        }
    }

    // MARK: - 1. Overview Card

    private func headerOverviewCard(_ device: ZTEDeviceSnapshot) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: device.kind.sfSymbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(device.displayTitle)
                                .font(.system(size: 14, weight: .semibold))
                            statusPill(
                                text: device.isInternetConnected ? "已联网" : "未拨号",
                                color: device.isInternetConnected ? .green : .orange
                            )
                        }
                        HStack(spacing: 6) {
                            Text(device.carrier)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if device.isRoaming {
                                statusPill(text: "漫游", color: .orange)
                            }
                            if !device.firmwareVersion.isEmpty {
                                Text("· \(device.firmwareVersion)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(spacing: 4) {
                            Image(systemName: "cellularbars", variableValue: Double(device.rf.signalBars) / 5.0)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(signalColor(for: device.rf))
                            Text(device.rf.shortNetworkBadge)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(signalColor(for: device.rf))
                        }
                        Text("\(device.rf.signalBars)/5 格")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider().opacity(0.5)

                HStack(spacing: 10) {
                    Label("\(device.connectionMedium.rawValue) · \(device.host)", systemImage: device.connectionMedium.sfSymbol)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()

                    authBadgeButton(device.authState)
                }
            }
        }
    }

    @ViewBuilder
    private func authBadgeButton(_ state: AuthState) -> some View {
        switch state {
        case .authenticated:
            Label("已登录后台", systemImage: "lock.open.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.green)
        case .unauthenticated:
            Button(action: onOpenSettings) {
                Label("免密模式 · 点此登录", systemImage: "key.fill")
                    .font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
        case .invalidPassword(let msg):
            Button(action: onOpenSettings) {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
        case .accountLocked:
            Label("后台登录已临时锁定", systemImage: "lock.slash.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.red)
        }
    }

    // MARK: - 2. Battery & Temperature Card

    private func batteryAndTempCard(_ device: ZTEDeviceSnapshot) -> some View {
        DashboardCard {
            HStack(spacing: 12) {
                if device.battery.hasBattery, let pct = device.battery.percent {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label(
                                device.battery.isFull ? "电池已充满" : (device.battery.isCharging ? "充电中" : "电池供电"),
                                systemImage: batterySymbol(percent: pct, charging: device.battery.isCharging)
                            )
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(batteryColor(percent: pct, charging: device.battery.isCharging))

                            Spacer()

                            Text("\(pct)%")
                                .font(.system(size: 13, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(batteryColor(percent: pct, charging: device.battery.isCharging))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.18))
                                Capsule()
                                    .fill(batteryColor(percent: pct, charging: device.battery.isCharging))
                                    .frame(width: max(4, geo.size.width * CGFloat(min(100, max(0, pct))) / 100.0))
                            }
                        }
                        .frame(height: 6)
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("USB 外部供电")
                                .font(.system(size: 12, weight: .medium))
                            Text("\(device.displayTitle) 无内置电池")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }

                if let tempDesc = device.battery.temperatureDescription {
                    Divider().frame(height: 28)
                    VStack(alignment: .trailing, spacing: 2) {
                        Label("温度", systemImage: "thermometer.medium")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(tempDesc)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(device.battery.isOverheating ? .red : .primary)
                    }
                }
            }
        }
    }

    // MARK: - 3. Realtime Speed & Traffic Card

    private func trafficCard(_ device: ZTEDeviceSnapshot) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("实时网速与流量", systemImage: "speedometer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let sec = device.traffic.sessionDurationSeconds, sec > 0 {
                        Text("在线 \(ByteFormatters.formatDuration(sec))")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                HStack(spacing: 12) {
                    speedBox(
                        title: "下行速率",
                        value: ByteFormatters.formatSpeed(device.traffic.downloadBytesPerSec),
                        symbol: "arrow.down.circle.fill",
                        color: .blue
                    )
                    speedBox(
                        title: "上行速率",
                        value: ByteFormatters.formatSpeed(device.traffic.uploadBytesPerSec),
                        symbol: "arrow.up.circle.fill",
                        color: .teal
                    )
                }

                if let monthlyTotal = device.traffic.monthlyTotalBytes {
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("本月已用")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if device.traffic.limitEnabled, let limit = device.traffic.monthlyLimitBytes, limit > 0 {
                                Text("\(ByteFormatters.formatBytes(monthlyTotal)) / \(ByteFormatters.formatBytes(limit))")
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                            } else {
                                Text(ByteFormatters.formatBytes(monthlyTotal))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                            }
                        }

                        if let ratio = device.traffic.monthlyUsageRatio {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.18))
                                    Capsule()
                                        .fill(ratio > 0.85 ? Color.orange : Color.accentColor)
                                        .frame(width: max(4, geo.size.width * CGFloat(ratio)))
                                }
                            }
                            .frame(height: 5)
                        }

                        if let sessionTotal = device.traffic.sessionTotalBytes {
                            HStack {
                                Text("本次会话流量")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Text(ByteFormatters.formatBytes(sessionTotal))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                } else if device.authState != .authenticated {
                    Text("提示：配置后台密码后可显示本月累计流量与会话时长")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func speedBox(title: String, value: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - 4. RF Signal Details Card

    private func rfSignalCard(_ device: ZTEDeviceSnapshot) -> some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("射频与基站参数", systemImage: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusPill(text: "信号\(device.rf.signalQualityLabel)", color: signalColor(for: device.rf))
                }

                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6),
                    GridItem(.flexible(), spacing: 6)
                ], spacing: 6) {
                    rfMetricTile(title: "频段 Band", value: device.rf.band ?? "--")
                    rfMetricTile(title: "RSRP", value: device.rf.rsrp.map { "\($0) dBm" } ?? "--")
                    rfMetricTile(title: "SINR", value: device.rf.sinr.map { String(format: "%.0f dB", $0) } ?? "--")
                    rfMetricTile(title: "小区 PCI", value: device.rf.pci ?? "--")
                }

                if device.rf.rsrq != nil || device.rf.bandwidth != nil || device.wanIPv4 != nil {
                    HStack(spacing: 10) {
                        if let rsrq = device.rf.rsrq {
                            Text(String(format: "RSRQ %.0f dB", rsrq))
                        }
                        if let bw = device.rf.bandwidth {
                            Text("带宽 \(bw)")
                        }
                        Spacer()
                        if let wan = device.wanIPv4 {
                            Text("WAN \(wan)")
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
        }
    }

    private func rfMetricTile(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: - 5. Connected Devices Card

    private func stationsCard(_ device: ZTEDeviceSnapshot) -> some View {
        Group {
            switch device.stations {
            case .requiresLogin(let knownCount):
                DashboardCard {
                    HStack {
                        Label("已连接终端", systemImage: "laptopcomputer.and.iphone")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let knownCount {
                            statusPill(text: "\(knownCount) 台", color: .blue)
                        }
                        Spacer()
                        Button("登录查看详情", action: onOpenSettings)
                            .font(.system(size: 11))
                            .buttonStyle(.link)
                    }
                }

            case .available(let totalCount, let clients):
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            uiState.stationsExpanded.toggle()
                        }
                    } label: {
                        HStack {
                            Label("已连接终端", systemImage: "laptopcomputer.and.iphone")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            statusPill(text: "\(totalCount) 台", color: .blue)
                            Spacer()
                            Image(systemName: uiState.stationsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if uiState.stationsExpanded {
                        VStack(alignment: .leading, spacing: 6) {
                            Divider().opacity(0.5)
                            if clients.isEmpty {
                                Text("当前暂无终端明细数据")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 2)
                            } else {
                                VStack(spacing: 6) {
                                    ForEach(clients) { client in
                                        HStack(spacing: 8) {
                                            Image(systemName: client.isWired ? "cable.connector" : "wifi")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 16)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(client.hostName)
                                                    .font(.system(size: 11, weight: .medium))
                                                    .lineLimit(1)
                                                Text(client.macAddress.isEmpty ? client.ipAddress : "\(client.ipAddress) · \(client.macAddress)")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                        }
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    // MARK: - 6. SIM SMS Card

    private func smsCard(_ device: ZTEDeviceSnapshot) -> some View {
        Group {
            switch device.sms {
            case .requiresLogin:
                DashboardCard {
                    HStack {
                        Label("SIM 卡短信", systemImage: "message.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("登录查看短信", action: onOpenSettings)
                            .font(.system(size: 11))
                            .buttonStyle(.link)
                    }
                }

            case .unsupportedByFirmware:
                DashboardCard {
                    HStack {
                        Label("SIM 卡短信", systemImage: "message")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("当前固件未开放短信接口")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }

            case .available(let unreadCount, let messages):
                let unreadIDs = messages.filter(\.isUnread).map(\.id)
                let visibleMessages = uiState.showAllSMS ? messages : Array(messages.prefix(3))

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                uiState.smsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Label("SIM 卡短信", systemImage: "message.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                if unreadCount > 0 {
                                    statusPill(text: "\(unreadCount) 未读", color: .red)
                                } else {
                                    statusPill(text: "\(messages.count) 条", color: .secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if unreadCount > 0 && !unreadIDs.isEmpty {
                            Button {
                                markAllSMSRead(ids: unreadIDs, on: device)
                            } label: {
                                if uiState.isMarkingAllRead {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Text("全部已读")
                                        .font(.system(size: 10, weight: .medium))
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .disabled(uiState.isMarkingAllRead)
                            .help("将所有未读短信标记为已读")
                        }

                        Button {
                            openSMSComposer(recipient: "")
                        } label: {
                            Label("发短信", systemImage: "square.and.pencil")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(uiState.isComposingSMS ? Color.accentColor : Color.secondary)
                        .help("发送新短信")

                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                uiState.smsExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: uiState.smsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)

                    if uiState.smsExpanded {
                        VStack(alignment: .leading, spacing: 8) {
                            Divider().opacity(0.5)

                            if let status = uiState.smsStatusMessage {
                                HStack(spacing: 6) {
                                    Image(systemName: uiState.smsStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                        .font(.system(size: 10))
                                    Text(status)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(2)
                                    Spacer()
                                }
                                .foregroundStyle(uiState.smsStatusIsError ? .red : .green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background((uiState.smsStatusIsError ? Color.red : Color.green).opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }

                            if uiState.isComposingSMS {
                                smsComposerView(device)
                            }

                            if messages.isEmpty {
                                Text("收件箱暂无短信")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 2)
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(visibleMessages) { msg in
                                        smsMessageRow(msg, device: device)
                                    }
                                }
                                .padding(.top, 2)

                                if messages.count > 3 {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            uiState.showAllSMS.toggle()
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(uiState.showAllSMS ? "收起，仅看最新 3 条" : "展开全部 \(messages.count) 条短信")
                                                .font(.system(size: 10, weight: .medium))
                                            Image(systemName: uiState.showAllSMS ? "chevron.up" : "chevron.down")
                                                .font(.system(size: 9))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(.secondary)
                                        .background(Color.primary.opacity(0.03))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func smsComposerView(_ device: ZTEDeviceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("发送短信", systemImage: "paperplane.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        uiState.isComposingSMS = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            TextField("收件号码（如 10001 / 10086）", text: $uiState.composeRecipient)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))

            TextField("输入短信内容…", text: $uiState.composeBody, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .lineLimit(2...4)

            HStack {
                Text("\(uiState.composeBody.count) 字")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
                Button("取消") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        uiState.isComposingSMS = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(uiState.isSendingSMS)

                Button {
                    sendComposedSMS(on: device)
                } label: {
                    if uiState.isSendingSMS {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("发送中")
                        }
                    } else {
                        Text("发送")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(
                    uiState.isSendingSMS
                        || uiState.composeRecipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || uiState.composeBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func smsMessageRow(_ msg: SMSMessage, device: ZTEDeviceSnapshot) -> some View {
        let isExpanded = uiState.expandedSMSIDs.contains(msg.id)
        let isLong = msg.content.count > 48 || msg.content.contains("\n")
        let isBusy = uiState.busySMSIDs.contains(msg.id)
        let isConfirmingDelete = uiState.pendingDeleteSMSID == msg.id

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                if msg.isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(msg.number)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(msg.dateText)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(msg.content)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(isExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if isLong {
                    Text(isExpanded ? "收起正文" : "点击展开全文")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                guard isLong else { return }
                withAnimation(.easeInOut(duration: 0.14)) {
                    if isExpanded {
                        uiState.expandedSMSIDs.remove(msg.id)
                    } else {
                        uiState.expandedSMSIDs.insert(msg.id)
                    }
                }
            }

            if isConfirmingDelete {
                HStack(spacing: 6) {
                    Text("确认删除此短信？")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.red)
                    Spacer()
                    Button("取消") {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            uiState.pendingDeleteSMSID = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy)

                    Button {
                        confirmDeleteSMS(msg, on: device)
                    } label: {
                        if isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("确认删除")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.mini)
                    .disabled(isBusy)
                }
                .padding(.top, 2)
            } else {
                HStack(spacing: 6) {
                    if let otp = msg.verificationCode {
                        Button {
                            copyToClipboard(otp, label: "已复制验证码 \(otp)")
                        } label: {
                            Label("验证码 \(otp)", systemImage: "key.fill")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }

                    Button {
                        copyToClipboard(msg.content, label: "已复制短信全文")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        openSMSComposer(recipient: msg.number)
                    } label: {
                        Label("回复", systemImage: "arrowshape.turn.up.left")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if msg.isUnread {
                        Button {
                            markSingleSMSRead(msg, on: device)
                        } label: {
                            if isBusy {
                                ProgressView().controlSize(.mini)
                            } else {
                                Label("已读", systemImage: "checkmark.circle")
                                    .font(.system(size: 10))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(isBusy)
                    }

                    Spacer(minLength: 0)

                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            uiState.pendingDeleteSMSID = msg.id
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("删除短信")
                }
                .padding(.top, 2)
            }
        }
        .padding(7)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - SMS Action Handlers

    private func openSMSComposer(recipient: String) {
        NSApp.activate(ignoringOtherApps: true)
        withAnimation(.easeInOut(duration: 0.16)) {
            uiState.smsExpanded = true
            uiState.isComposingSMS = true
            if !recipient.isEmpty {
                uiState.composeRecipient = recipient
            }
        }
    }

    private func showSMSStatus(_ message: String, isError: Bool) {
        withAnimation {
            uiState.smsStatusMessage = message
            uiState.smsStatusIsError = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            withAnimation {
                if uiState.smsStatusMessage == message {
                    uiState.smsStatusMessage = nil
                }
            }
        }
    }

    private func markSingleSMSRead(_ msg: SMSMessage, on device: ZTEDeviceSnapshot) {
        uiState.busySMSIDs.insert(msg.id)
        Task {
            let err = await monitor.markSMSRead(messageIDs: [msg.id], on: device)
            uiState.busySMSIDs.remove(msg.id)
            if let err {
                showSMSStatus(err, isError: true)
            } else {
                showSMSStatus("已标记为已读", isError: false)
            }
        }
    }

    private func markAllSMSRead(ids: [String], on device: ZTEDeviceSnapshot) {
        uiState.isMarkingAllRead = true
        Task {
            let err = await monitor.markSMSRead(messageIDs: ids, on: device)
            uiState.isMarkingAllRead = false
            if let err {
                showSMSStatus(err, isError: true)
            } else {
                showSMSStatus("已将全部未读短信标为已读", isError: false)
            }
        }
    }

    private func confirmDeleteSMS(_ msg: SMSMessage, on device: ZTEDeviceSnapshot) {
        uiState.busySMSIDs.insert(msg.id)
        Task {
            let err = await monitor.deleteSMS(messageID: msg.id, on: device)
            uiState.busySMSIDs.remove(msg.id)
            withAnimation(.easeInOut(duration: 0.14)) {
                if uiState.pendingDeleteSMSID == msg.id {
                    uiState.pendingDeleteSMSID = nil
                }
            }
            if let err {
                showSMSStatus(err, isError: true)
            } else {
                uiState.expandedSMSIDs.remove(msg.id)
                showSMSStatus("已删除短信", isError: false)
            }
        }
    }

    private func sendComposedSMS(on device: ZTEDeviceSnapshot) {
        let recipient = uiState.composeRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = uiState.composeBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recipient.isEmpty, !body.isEmpty else { return }

        uiState.isSendingSMS = true
        Task {
            let err = await monitor.sendSMS(to: recipient, body: body, on: device)
            uiState.isSendingSMS = false
            if let err {
                showSMSStatus(err, isError: true)
            } else {
                withAnimation(.easeInOut(duration: 0.15)) {
                    uiState.composeBody = ""
                    uiState.isComposingSMS = false
                }
                showSMSStatus("已发送短信至 \(recipient)", isError: false)
            }
        }
    }

    // MARK: - Offline View

    private var offlineView: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.router")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text("未检测到 U30 Air 或 F50 Pro")
                    .font(.system(size: 13, weight: .semibold))
                Text("连接随身 Wi-Fi 或插入 USB-C 线后将自动识别并显示状态")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                Task { await monitor.refreshNow() }
            } label: {
                Label(monitor.isScanning ? "扫描中…" : "立即扫描", systemImage: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(monitor.isScanning)

            if let last = monitor.lastKnownSnapshot {
                DashboardCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("上次连接：\(last.displayTitle)")
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Text(last.updatedAt.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Text("\(last.carrier) \(last.rf.shortNetworkBadge)")
                            if last.battery.hasBattery, let pct = last.battery.percent {
                                Text("电量 \(pct)%")
                            }
                            if let monthly = last.traffic.monthlyTotalBytes {
                                Text("本月 \(ByteFormatters.formatBytes(monthly))")
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let url = monitor.activeDevice?.adminURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("管理后台", systemImage: "safari")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            }

            Button {
                Task { await monitor.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .rotationEffect(.degrees(monitor.isScanning ? 360 : 0))
            }
            .buttonStyle(.plain)
            .help("立即刷新")

            if let device = monitor.activeDevice {
                Button {
                    copyToClipboard(device.rawDiagnosticJSON, label: "已复制诊断 JSON")
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("复制接口诊断 JSON")
            }

            if let feedback = uiState.copiedFeedback {
                Text(feedback)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.green)
                    .transition(.opacity)
            }

            Spacer()

            Button(action: onOpenSettings) {
                Label("设置", systemImage: "gearshape")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Visual Helpers

    private func statusPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func signalColor(for rf: RFMetrics) -> Color {
        if let rsrp = rf.rsrp {
            switch rsrp {
            case (-85)...0: return .green
            case (-100)...(-86): return .teal
            case (-110)...(-101): return .orange
            default: return .red
            }
        }
        switch rf.signalBars {
        case 4...5: return .green
        case 3: return .teal
        case 2: return .orange
        default: return .red
        }
    }

    private func batteryColor(percent: Int, charging: Bool) -> Color {
        if charging { return .green }
        if percent <= 20 { return .red }
        if percent <= 40 { return .orange }
        return .green
    }

    private func batterySymbol(percent: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case 85...100: return "battery.100percent"
        case 60..<85: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func copyToClipboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        withAnimation {
            uiState.copiedFeedback = label
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                if uiState.copiedFeedback == label {
                    uiState.copiedFeedback = nil
                }
            }
        }
    }
}

private struct DashboardCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
