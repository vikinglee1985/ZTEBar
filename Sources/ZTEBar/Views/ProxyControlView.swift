import AppKit
import SwiftUI

@MainActor
private final class ProxyUIState: ObservableObject {
    @Published var selectedGroupName: String = ""
    @Published var showAllGroups: Bool = false
    @Published var sortByDelay: Bool = false
    @Published var showSubGroupsOnly: Bool = false
    @Published var searchText: String = ""
    @Published var isSwitchingMode: Bool = false
    @Published var switchingNodeName: String?
    @Published var testingGroupName: String?
    @Published var testingNodeName: String?
    @Published var updatingProviderName: String?
    @Published var isClosingConnections: Bool = false
    @Published var bannerMessage: String?
    @Published var bannerIsError: Bool = false
}

public struct ProxyControlView: View {
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var settings: AppSettings
    let onOpenSettings: () -> Void

    @StateObject private var uiState = ProxyUIState()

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
        Group {
            switch monitor.activeMihomo {
            case .disabled:
                disabledStateView
            case .unauthorized:
                unauthorizedStateView
            case .unavailable:
                unavailableStateView
            case .available(let snap):
                availableProxyContent(snap)
            }
        }
    }

    // MARK: - Available Proxy Dashboard

    private func availableProxyContent(_ snap: MihomoSnapshot) -> some View {
        let effectivePins = effectivePinnedGroups(for: snap)
        let activeGroup = resolveActiveGroup(in: snap, effectivePins: effectivePins)

        return VStack(spacing: 8) {
            if let msg = uiState.bannerMessage {
                HStack(spacing: 6) {
                    Image(systemName: uiState.bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                    Spacer()
                }
                .foregroundStyle(uiState.bannerIsError ? .red : .green)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background((uiState.bannerIsError ? Color.red : Color.green).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            modeAndControlCard(snap)

            groupAndNodeSection(snap: snap, effectivePins: effectivePins, activeGroup: activeGroup)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if uiState.selectedGroupName.isEmpty {
                uiState.selectedGroupName = snap.primaryGroupName ?? snap.allGroups.first?.name ?? ""
            }
        }
        .onChange(of: monitor.activeDevice?.id) { _, _ in
            uiState.selectedGroupName = ""
            uiState.searchText = ""
            uiState.showSubGroupsOnly = false
        }
    }

    // MARK: - 1. Mode & Toggle Card

    private func modeAndControlCard(_ snap: MihomoSnapshot) -> some View {
        ProxyCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: snap.mode.isProxyEnabled ? "globe.asia.australia.fill" : "arrow.triangle.branch")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(snap.mode.isProxyEnabled ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 24)
                        .background((snap.mode.isProxyEnabled ? Color.accentColor : Color.secondary).opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("Mihomo 代理")
                                .font(.system(size: 12, weight: .semibold))
                            Text(snap.version)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15))
                                .foregroundStyle(.secondary)
                                .clipShape(Capsule())
                        }
                        Text("\(snap.host):\(snap.port)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { snap.mode.isProxyEnabled },
                        set: { enabled in
                            switchProxyEnabled(enabled)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(uiState.isSwitchingMode)
                }

                // 3-Mode Segmented Control
                HStack(spacing: 5) {
                    ForEach(MihomoMode.allCases) { mode in
                        let isSelected = snap.mode == mode
                        Button {
                            switchMode(mode)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: modeIcon(mode))
                                    .font(.system(size: 10))
                                Text(mode.title)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .background(isSelected ? modeColor(mode).opacity(0.18) : Color.primary.opacity(0.04))
                            .foregroundStyle(isSelected ? modeColor(mode) : Color.primary)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? modeColor(mode).opacity(0.4) : Color.clear, lineWidth: 0.8)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(uiState.isSwitchingMode)
                    }
                }

                // Resolved Primary Exit Chain
                if snap.mode != .direct, !snap.primaryExitChain.isEmpty {
                    let leafNode = snap.primaryGroupName.flatMap { snap.resolvedExitNode(for: $0) }
                    HStack(spacing: 6) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(snap.primaryExitChain.joined(separator: " → "))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let delay = leafNode?.latestDelay {
                            delayBadge(delay)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else if snap.mode == .direct {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text("当前为直连模式，所有流量直接走 5G 出口")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                // Optional single-line airport subscription traffic summary (only if provider reports it)
                if let sub = snap.providers.compactMap(\.subscriptionInfo).first {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Text("订阅已用 \(ByteFormatters.formatBytes(sub.usedBytes)) / \(ByteFormatters.formatBytes(sub.total))")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        if let exp = sub.expireDateText {
                            Text("到期 \(exp)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }

                // Compact utility row
                let updatableProviders = snap.providers.filter(\.isUpdatable)
                HStack(spacing: 8) {
                    Toggle("切换清旧连接", isOn: $settings.autoCloseConnectionsOnSwitch)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if !updatableProviders.isEmpty {
                        Button {
                            refreshAllProviders(updatableProviders.map(\.name))
                        } label: {
                            if uiState.updatingProviderName != nil {
                                HStack(spacing: 3) {
                                    ProgressView().controlSize(.mini)
                                    Text("更新中").font(.system(size: 10))
                                }
                            } else {
                                Label("更新订阅", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(uiState.updatingProviderName != nil)
                        .help("一键刷新订阅节点")
                    }

                    Button {
                        closeConnectionsNow()
                    } label: {
                        if uiState.isClosingConnections {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("断连接", systemImage: "xmark.circle")
                                .font(.system(size: 10))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("立即断开 Mihomo 当前所有活跃连接")

                    if let url = snap.webUIURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("面板", systemImage: "safari")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
    }

    // MARK: - 2. Strategy Groups & Compact 2-Column Node Picker

    private func groupAndNodeSection(
        snap: MihomoSnapshot,
        effectivePins: [String],
        activeGroup: MihomoProxyNode?
    ) -> some View {
        let allGroups = snap.allGroups
        let displayedGroups: [MihomoProxyNode] = {
            if uiState.showAllGroups || effectivePins.isEmpty {
                return allGroups
            }
            let pinnedSet = Set(effectivePins)
            let pinned = allGroups.filter { pinnedSet.contains($0.name) }
            return pinned.isEmpty ? allGroups : pinned
        }()

        return ProxyCard {
            VStack(alignment: .leading, spacing: 7) {
                // Header + Pin filter toggle
                HStack(spacing: 6) {
                    Label("策略组与节点", systemImage: "list.bullet.rectangle.portrait")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            uiState.showAllGroups.toggle()
                        }
                    } label: {
                        Text(uiState.showAllGroups ? "仅看常用 (\(effectivePins.count))" : "全部策略组 (\(allGroups.count))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                // Group pill selector (horizontal scroll)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(displayedGroups) { group in
                            let isSelected = group.name == activeGroup?.name
                            let isPinned = effectivePins.contains(group.name)
                            Button {
                                uiState.selectedGroupName = group.name
                                uiState.searchText = ""
                                uiState.showSubGroupsOnly = false
                            } label: {
                                HStack(spacing: 3) {
                                    if isPinned && uiState.showAllGroups {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 8))
                                            .foregroundStyle(.orange)
                                    }
                                    Text(group.name)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .overlay(
                                    Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 0.8)
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let group = activeGroup {
                    let subGroups = group.all.filter { snap.proxiesByName[$0]?.isGroup == true }
                    let hasMixedSubGroupsAndNodes = !subGroups.isEmpty && subGroups.count < group.all.count

                    Divider().opacity(0.5)

                    // Active Group Toolbar: Title + Pin + Sort + Delay Test
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(group.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Text("\(group.all.count) 项")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            let chain = snap.resolveChain(from: group.name)
                            if chain.count > 1 {
                                Text("当前：\(chain.dropFirst().joined(separator: " → "))")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Spacer()

                        Button {
                            settings.togglePinnedProxyGroup(group.name, currentEffectivePins: effectivePins)
                        } label: {
                            Image(systemName: effectivePins.contains(group.name) ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundStyle(effectivePins.contains(group.name) ? .orange : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(effectivePins.contains(group.name) ? "取消置顶此策略组" : "置顶到常用策略组")

                        Button {
                            uiState.sortByDelay.toggle()
                        } label: {
                            Image(systemName: "arrow.up.arrow.down.circle\(uiState.sortByDelay ? ".fill" : "")")
                                .font(.system(size: 11))
                                .foregroundStyle(uiState.sortByDelay ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(uiState.sortByDelay ? "已按延迟从低到高排序（点击恢复默认）" : "按延迟从低到高排序")

                        Button {
                            testDelay(for: group.name)
                        } label: {
                            if uiState.testingGroupName == group.name {
                                HStack(spacing: 3) {
                                    ProgressView().controlSize(.mini)
                                    Text("测速").font(.system(size: 10))
                                }
                            } else {
                                Label("测速", systemImage: "bolt.horizontal.circle")
                                    .font(.system(size: 10, weight: .medium))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(uiState.testingGroupName != nil)
                    }

                    // Search & Sub-group Filter Bar
                    if group.all.count > 6 || hasMixedSubGroupsAndNodes {
                        HStack(spacing: 6) {
                            HStack(spacing: 5) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                TextField("搜节点（日本/香港/IPLC）", text: $uiState.searchText)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 10.5))
                                if !uiState.searchText.isEmpty {
                                    Button {
                                        uiState.searchText = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            if hasMixedSubGroupsAndNodes {
                                Button {
                                    uiState.showSubGroupsOnly.toggle()
                                } label: {
                                    Text(uiState.showSubGroupsOnly ? "子组(\(subGroups.count))" : "仅子组")
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(uiState.showSubGroupsOnly ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                        .foregroundStyle(uiState.showSubGroupsOnly ? Color.accentColor : Color.secondary)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help("只看地区/自动策略组，隐藏具体单节点")
                            }
                        }
                    }

                    // Internal bounded ScrollView with compact 2-column grid (eliminates endless outer scroll!)
                    let filteredNodes = filteredAndSortedChildren(of: group, snap: snap)
                    if filteredNodes.isEmpty {
                        Text("没有匹配的节点")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 5),
                                    GridItem(.flexible(), spacing: 5)
                                ],
                                spacing: 5
                            ) {
                                ForEach(filteredNodes, id: \.self) { childName in
                                    compactNodeTile(childName: childName, in: group, snap: snap)
                                }
                            }
                            .padding(.trailing, 2)
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func compactNodeTile(childName: String, in group: MihomoProxyNode, snap: MihomoSnapshot) -> some View {
        let isSelected = group.now == childName
        let childNode = snap.proxiesByName[childName]
        let isSubGroup = childNode?.isGroup == true
        let isSwitchingThis = uiState.switchingNodeName == childName
        let resolvedDelay: Int? = {
            if isSubGroup {
                return snap.resolvedExitNode(for: childName)?.latestDelay ?? childNode?.latestDelay
            }
            return childNode?.latestDelay
        }()

        return VStack(alignment: .leading, spacing: 3) {
            // Top row: select button covering full top area
            Button {
                if group.isSelectable {
                    selectNode(childName, in: group.name)
                } else if isSubGroup {
                    uiState.selectedGroupName = childName
                    uiState.searchText = ""
                }
            } label: {
                HStack(spacing: 4) {
                    if isSwitchingThis {
                        ProgressView().controlSize(.mini)
                            .frame(width: 11, height: 11)
                    } else {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : (isSubGroup ? "folder.fill" : "circle"))
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? Color.accentColor : (isSubGroup ? Color.blue.opacity(0.75) : Color.secondary.opacity(0.45)))
                    }

                    Text(childName)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!group.isSelectable && !isSubGroup)

            // Bottom row: latency pill + drill-down arrow (for subgroups) or single-node test
            HStack(spacing: 4) {
                if isSubGroup {
                    if let subNow = childNode?.now, !subNow.isEmpty {
                        Text(subNow)
                            .font(.system(size: 8.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("策略组")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 2)
                    if let delay = resolvedDelay {
                        miniDelayText(delay)
                    }
                    Button {
                        uiState.selectedGroupName = childName
                        uiState.searchText = ""
                        uiState.showSubGroupsOnly = false
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 15, height: 15)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("进入「\(childName)」")
                } else {
                    Text(childNode?.type ?? "")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        testSingleNode(childName)
                    } label: {
                        if uiState.testingNodeName == childName {
                            ProgressView().controlSize(.mini)
                        } else if let delay = resolvedDelay {
                            miniDelayText(delay)
                        } else {
                            Text("测速")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("测试此节点延迟")
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.032))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.05), lineWidth: 0.7)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(childName)
    }

    // MARK: - Empty / Auth States

    private var disabledStateView: some View {
        ProxyCard {
            VStack(spacing: 8) {
                Image(systemName: "shield.slash")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text("代理控制已关闭")
                    .font(.system(size: 13, weight: .semibold))
                Text("可在「设置 → 通用与菜单栏」中重新开启 Mihomo 代理控制。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("打开设置", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private var unauthorizedStateView: some View {
        ProxyCard {
            VStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.orange)
                Text("Mihomo 需要 API 密钥")
                    .font(.system(size: 13, weight: .semibold))
                Text("设备上的 Mihomo 已启用 Secret 鉴权，请在设置中填写并保存密钥。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("去设置密钥", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private var unavailableStateView: some View {
        ProxyCard {
            VStack(spacing: 8) {
                Image(systemName: "network.slash")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text("未检测到运行中的 Mihomo")
                    .font(.system(size: 13, weight: .semibold))
                if let host = monitor.activeDevice?.host {
                    Text("未能连接 http://\(host):\(settings.mihomoPort)，请确认设备内 Mihomo 已启动或端口配置正确。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    Button("重试探测") {
                        Task { await monitor.refreshActiveMihomo() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("端口设置", action: onOpenSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Actions

    private func switchProxyEnabled(_ enabled: Bool) {
        uiState.isSwitchingMode = true
        Task {
            let err = await monitor.setProxyEnabled(enabled)
            uiState.isSwitchingMode = false
            if let err {
                showBanner(err, isError: true)
            } else {
                showBanner(enabled ? "已开启代理（\(settings.lastActiveProxyMode.title)模式）" : "已切换为直连模式", isError: false)
            }
        }
    }

    private func switchMode(_ mode: MihomoMode) {
        uiState.isSwitchingMode = true
        Task {
            let err = await monitor.setProxyMode(mode)
            uiState.isSwitchingMode = false
            if let err {
                showBanner(err, isError: true)
            } else {
                showBanner("已切换为「\(mode.title)」模式", isError: false)
            }
        }
    }

    private func selectNode(_ nodeName: String, in groupName: String) {
        uiState.switchingNodeName = nodeName
        Task {
            let err = await monitor.selectProxy(nodeName, inGroup: groupName)
            uiState.switchingNodeName = nil
            if let err {
                showBanner(err, isError: true)
            } else {
                showBanner("已切换：\(nodeName)", isError: false)
            }
        }
    }

    private func testDelay(for groupName: String) {
        uiState.testingGroupName = groupName
        Task {
            let result = await monitor.testGroupDelay(groupName: groupName)
            uiState.testingGroupName = nil
            switch result {
            case .success(let map):
                showBanner("「\(groupName)」测速完成（\(map.count) 个可用节点）", isError: false)
            case .failure(let err):
                showBanner("测速失败：\(err.localizedDescription)", isError: true)
            }
        }
    }

    private func testSingleNode(_ nodeName: String) {
        uiState.testingNodeName = nodeName
        Task {
            let delay = await monitor.testSingleProxyDelay(proxyName: nodeName)
            uiState.testingNodeName = nil
            if let delay, delay > 0 {
                showBanner("\(nodeName)：\(delay) ms", isError: false)
            } else {
                showBanner("\(nodeName)：测速超时", isError: true)
            }
        }
    }

    private func refreshProvider(_ name: String) {
        uiState.updatingProviderName = name
        Task {
            let err = await monitor.updateProvider(name: name)
            uiState.updatingProviderName = nil
            if let err {
                showBanner("更新订阅失败：\(err)", isError: true)
            } else {
                showBanner("订阅「\(name)」已更新", isError: false)
            }
        }
    }

    private func refreshAllProviders(_ names: [String]) {
        guard let first = names.first else { return }
        uiState.updatingProviderName = first
        Task {
            var lastErr: String?
            for name in names {
                if let err = await monitor.updateProvider(name: name) {
                    lastErr = err
                }
            }
            uiState.updatingProviderName = nil
            if let lastErr {
                showBanner("更新订阅失败：\(lastErr)", isError: true)
            } else {
                showBanner("订阅已更新", isError: false)
            }
        }
    }

    private func closeConnectionsNow() {
        uiState.isClosingConnections = true
        Task {
            let err = await monitor.closeAllProxyConnections()
            uiState.isClosingConnections = false
            if let err {
                showBanner(err, isError: true)
            } else {
                showBanner("已清理全部活跃连接", isError: false)
            }
        }
    }

    private func showBanner(_ message: String, isError: Bool) {
        withAnimation(.easeInOut(duration: 0.15)) {
            uiState.bannerMessage = message
            uiState.bannerIsError = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            withAnimation(.easeInOut(duration: 0.15)) {
                if uiState.bannerMessage == message {
                    uiState.bannerMessage = nil
                }
            }
        }
    }

    // MARK: - Helpers

    private func effectivePinnedGroups(for snap: MihomoSnapshot) -> [String] {
        let existing = Set(snap.allGroups.map(\.name))
        let custom = settings.customPinnedProxyGroups.filter { existing.contains($0) }
        if !custom.isEmpty { return custom }
        return MihomoSnapshot.defaultPinnedGroupNames(from: snap.allGroups.map(\.name))
    }

    private func resolveActiveGroup(in snap: MihomoSnapshot, effectivePins: [String]) -> MihomoProxyNode? {
        if !uiState.selectedGroupName.isEmpty, let exact = snap.proxiesByName[uiState.selectedGroupName], exact.isGroup {
            return exact
        }
        if let firstPin = effectivePins.first, let node = snap.proxiesByName[firstPin] {
            return node
        }
        if let primary = snap.primaryGroupName, let node = snap.proxiesByName[primary] {
            return node
        }
        return snap.allGroups.first
    }

    private func filteredAndSortedChildren(of group: MihomoProxyNode, snap: MihomoSnapshot) -> [String] {
        var list = group.all
        if uiState.showSubGroupsOnly {
            list = list.filter { snap.proxiesByName[$0]?.isGroup == true }
        }
        let kw = uiState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kw.isEmpty {
            list = list.filter { $0.localizedCaseInsensitiveContains(kw) }
        }
        if uiState.sortByDelay {
            list.sort { lhs, rhs in
                let d1 = effectiveDelay(for: lhs, snap: snap) ?? Int.max
                let d2 = effectiveDelay(for: rhs, snap: snap) ?? Int.max
                if d1 != d2 { return d1 < d2 }
                return lhs < rhs
            }
        }
        return list
    }

    private func effectiveDelay(for name: String, snap: MihomoSnapshot) -> Int? {
        guard let node = snap.proxiesByName[name] else { return nil }
        if node.isGroup {
            return snap.resolvedExitNode(for: name)?.latestDelay ?? node.latestDelay
        }
        return node.latestDelay
    }

    private func modeIcon(_ mode: MihomoMode) -> String {
        switch mode {
        case .rule: return "checklist"
        case .global: return "globe"
        case .direct: return "arrow.right"
        }
    }

    private func modeColor(_ mode: MihomoMode) -> Color {
        switch mode {
        case .rule: return .accentColor
        case .global: return .purple
        case .direct: return .orange
        }
    }

    private func delayBadge(_ ms: Int) -> some View {
        let color: Color = ms < 150 ? .green : (ms < 350 ? .orange : .red)
        return Text("\(ms) ms")
            .font(.system(size: 9, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func miniDelayText(_ ms: Int) -> some View {
        let color: Color = ms < 150 ? .green : (ms < 350 ? .orange : .red)
        return Text("\(ms)ms")
            .font(.system(size: 8.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
    }
}

private struct ProxyCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
