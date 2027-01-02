import SwiftUI

// MARK: - Shared Status Visuals (Shell & MenuBar)

extension ServerConnectionState {
    var indicatorColor: Color {
        switch self {
        case .connected:
            return .green
        case .connecting, .reconnecting:
            return .orange
        case .awaitingHostKey:
            return .yellow
        case .failed:
            return .red
        case .disconnected:
            return .secondary
        }
    }

    var shortBadgeLabel: String {
        switch self {
        case .connected:
            return "在线"
        case .connecting:
            return "连接中"
        case .reconnecting(let attempt, _, _):
            return "重连 #\(attempt)"
        case .awaitingHostKey:
            return "待验证"
        case .failed:
            return "失败"
        case .disconnected:
            return "离线"
        }
    }
}

struct ConnectionStatusDot: View {
    let state: ServerConnectionState
    var size: CGFloat = 8

    var body: some View {
        ZStack {
            if state.isConnected {
                Circle()
                    .fill(state.indicatorColor.opacity(0.28))
                    .frame(width: size + 4, height: size + 4)
            }
            Circle()
                .fill(state.indicatorColor)
                .frame(width: size, height: size)
        }
        .frame(width: size + 4, height: size + 4)
        .accessibilityLabel(state.statusLabel)
    }
}

// MARK: - Main Window View

struct MainWindowView<DetailContent: View>: View {
    @Bindable var store: MonitorStore
    private let onOpenSettings: () -> Void
    private let detailContent: (ServerRuntimeState) -> DetailContent

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var searchText: String = ""
    @State private var collapsedGroups: Set<String> = []
    @State private var serverPendingDelete: ServerConfig?
    @State private var isReadyToPersistSidebarWidth: Bool = false
    private let initialSidebarWidth: CGFloat

    init(
        store: MonitorStore,
        onOpenSettings: @escaping () -> Void = {},
        @ViewBuilder detailContent: @escaping (ServerRuntimeState) -> DetailContent
    ) {
        self.store = store
        self.onOpenSettings = onOpenSettings
        self.detailContent = detailContent
        self.initialSidebarWidth = CGFloat(store.settings.sidebarWidth)
    }

    private var sidebarSelectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: { store.selectedSidebarItem },
            set: { newValue in
                store.selectSidebarItem(newValue ?? .overview)
            }
        )
    }

    private var filteredLocalHost: ServerRuntimeState? {
        guard let local = store.localHostServer else { return nil }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return local }
        let matches = local.config.name.localizedStandardContains(query)
            || "本机".localizedStandardContains(query)
            || "macos".localizedStandardContains(query)
            || (local.staticInfo?.hostname.localizedStandardContains(query) ?? false)
            || (local.staticInfo?.cpuModel.localizedStandardContains(query) ?? false)
        return matches ? local : nil
    }

    private var filteredGroupedServers: [(group: String, servers: [ServerRuntimeState])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return store.groupedServers
        }
        return store.groupedServers.compactMap { section in
            let matches = section.servers.filter { server in
                server.config.name.localizedStandardContains(query)
                    || server.config.host.localizedStandardContains(query)
                    || server.config.displayGroup.localizedStandardContains(query)
                    || (server.config.sshConfigAlias?.localizedStandardContains(query) ?? false)
                    || (server.staticInfo?.hostname.localizedStandardContains(query) ?? false)
            }
            return matches.isEmpty ? nil : (group: section.group, servers: matches)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(
                    min: CGFloat(AppSettings.minSidebarWidth),
                    ideal: initialSidebarWidth,
                    max: CGFloat(AppSettings.maxSidebarWidth)
                )
                .onGeometryChange(for: Int.self) { proxy in
                    Int(proxy.size.width.rounded())
                } action: { newWidth in
                    guard isReadyToPersistSidebarWidth else { return }
                    let w = Double(newWidth)
                    guard w >= AppSettings.minSidebarWidth,
                          w <= AppSettings.maxSidebarWidth,
                          abs(store.settings.sidebarWidth - w) >= 1 else {
                        return
                    }
                    store.settings.sidebarWidth = w
                }
                .task {
                    try? await Task.sleep(for: .milliseconds(250))
                    isReadyToPersistSidebarWidth = true
                }
        } detail: {
            detailPane
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            mainToolbar
        }
        .sheet(isPresented: $store.isShowingAddServer) {
            ServerEditorSheet(store: store, editingConfig: nil)
        }
        .sheet(item: $store.editingServer) { config in
            ServerEditorSheet(store: store, editingConfig: config)
        }
        .sheet(isPresented: $store.isShowingSSHImport) {
            SSHConfigImportSheet(store: store)
        }
        .sheet(item: $store.pendingHostKeyChallenge) { challenge in
            HostKeyConfirmSheet(store: store, challenge: challenge)
        }
        .alert(
            "删除服务器",
            isPresented: Binding(
                get: { serverPendingDelete != nil },
                set: { if !$0 { serverPendingDelete = nil } }
            ),
            presenting: serverPendingDelete
        ) { config in
            Button("取消", role: .cancel) {
                serverPendingDelete = nil
            }
            Button("删除", role: .destructive) {
                store.deleteServer(id: config.id)
                serverPendingDelete = nil
            }
        } message: { config in
            Text("确定要删除「\(config.name)」吗？关联的钥匙串密码也将一并移除，此操作无法撤销。")
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List(selection: sidebarSelectionBinding) {
            Section {
                overviewRow
                    .tag(SidebarSelection.overview)
                    .contentShape(Rectangle())
                    .pointingHandCursor()
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            store.selectSidebarItem(.overview)
                        }
                    )

                containersRow
                    .tag(SidebarSelection.containers)
                    .contentShape(Rectangle())
                    .pointingHandCursor()
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            store.selectSidebarItem(.containers)
                        }
                    )
            }

            if let local = filteredLocalHost {
                Section {
                    LocalHostSidebarRow(
                        server: local,
                        isPinned: store.isServerPinned(local.id)
                    )
                    .tag(SidebarSelection.server(local.id))
                    .contentShape(Rectangle())
                    .pointingHandCursor()
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            store.selectSidebarItem(.server(local.id))
                        }
                    )
                    .contextMenu {
                        ServerContextMenuContent(
                            server: local,
                            store: store,
                            onRequestDelete: { _ in },
                            onOpenSettings: onOpenSettings
                        )
                    }
                } header: {
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.indigo)
                        Text("本机监控")
                            .foregroundStyle(Color.indigo)
                        Spacer()
                        Text("固定")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.indigo.opacity(0.85))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.11), in: Capsule())
                    }
                }
            }

            if filteredLocalHost == nil && filteredGroupedServers.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("未找到匹配的服务器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .listRowBackground(Color.clear)
            } else {
                ForEach(filteredGroupedServers, id: \.group) { section in
                    Section(isExpanded: groupExpandedBinding(for: section.group)) {
                        ForEach(section.servers) { server in
                            SidebarServerRow(
                                server: server,
                                isPinned: store.isServerPinned(server.id)
                            )
                                .tag(SidebarSelection.server(server.id))
                                .contentShape(Rectangle())
                                .pointingHandCursor()
                                .simultaneousGesture(
                                    TapGesture().onEnded {
                                        store.selectSidebarItem(.server(server.id))
                                    }
                                )
                                .contextMenu {
                                    ServerContextMenuContent(server: server, store: store) { config in
                                        serverPendingDelete = config
                                    }
                                }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(section.group)
                            Spacer()
                            Text("\(section.servers.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "搜索服务器…")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let errorMessage = store.lastErrorMessage {
                sidebarErrorBanner(errorMessage)
            }
        }
    }

    private var overviewRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .foregroundStyle(.tint)
            Text("全部概览")
                .font(.system(size: 14.5, weight: .medium))
            Spacer()
            Text("\(store.onlineCount)/\(store.servers.count)")
                .font(AppTypography.pillValue)
                .foregroundStyle(store.onlineCount > 0 ? .primary : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.8), in: Capsule())
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var containersRow: some View {
        let totals = store.containerTotals
        return HStack(spacing: 8) {
            Image(systemName: "shippingbox")
                .foregroundStyle(.tint)
            Text("容器")
                .font(.system(size: 14.5, weight: .medium))
            Spacer()
            Text("\(totals.running)/\(totals.total)")
                .font(AppTypography.pillValue)
                .foregroundStyle(totals.abnormal > 0 ? Color.orange : (totals.running > 0 ? .primary : .secondary))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.8), in: Capsule())
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupExpandedBinding(for group: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedGroups.contains(group) },
            set: { isExpanded in
                if isExpanded {
                    collapsedGroups.remove(group)
                } else {
                    collapsedGroups.insert(group)
                }
            }
        )
    }

    private func sidebarErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .padding(.top, 2)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                store.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("关闭提示")
        }
        .padding(10)
        .liquidGlassCard(cornerRadius: 12, tint: Color.orange.opacity(0.14))
        .padding(8)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        switch store.selectedSidebarItem {
        case .overview:
            OverviewWallView(store: store)
        case .containers:
            ContainersTabView(store: store)
        case .server(let id):
            if let runtime = store.servers.first(where: { $0.id == id }) {
                detailContent(runtime)
            } else {
                ContentUnavailableView {
                    Label("未找到服务器", systemImage: "server.rack")
                } description: {
                    Text("该服务器可能已被移除，请从左侧边栏重新选择。")
                } actions: {
                    Button("返回全部概览") {
                        store.selectSidebarItem(.overview)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if store.settings.demoModeEnabled {
                Menu {
                    Button("退出演示模式") {
                        store.setDemoMode(false)
                    }
                    Button("打开设置…") {
                        onOpenSettings()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                        Text("演示模式")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.orange)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .liquidGlassCapsule(tint: .orange.opacity(0.18), interactive: true)
                .overlay(
                    Capsule()
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .pointingHandCursor()
                .help("当前处于演示模式，点击切换或打开设置")
            }

            Button {
                store.reconnectAllServers()
            } label: {
                Label("全部重连", systemImage: "arrow.clockwise")
            }
            .pointingHandCursor(!store.servers.isEmpty)
            .help("重新连接所有已启用的服务器")
            .disabled(store.servers.isEmpty)

            Button {
                store.isShowingSSHImport = true
            } label: {
                Label("导入 SSH Config", systemImage: "square.and.arrow.down")
            }
            .pointingHandCursor()
            .help("从 ~/.ssh/config 导入服务器")

            Button {
                store.isShowingAddServer = true
            } label: {
                Label("添加服务器", systemImage: "plus")
            }
            .pointingHandCursor()
            .help("添加新服务器")
        }
    }
}

// MARK: - Local Host Sidebar Row (Isolated & Distinct Style)

private struct LocalHostSidebarRow: View {
    let server: ServerRuntimeState
    let isPinned: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.indigo, Color.teal],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 22, height: 22)
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Text(server.config.name)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.indigo)
            }

            Spacer(minLength: 4)

            Text("直采")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.teal)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.teal.opacity(0.13), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.indigo.opacity(0.085), Color.teal.opacity(0.055)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.indigo.opacity(0.22), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Sidebar Server Row

private struct SidebarServerRow: View {
    let server: ServerRuntimeState
    let isPinned: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ConnectionStatusDot(state: server.connectionState, size: 8)

            Text(server.config.name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Spacer(minLength: 4)

            Text(server.connectionState.shortBadgeLabel)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(statusTextColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusTextColor: Color {
        switch server.connectionState {
        case .connected:
            return .secondary
        case .connecting, .reconnecting:
            return .orange
        case .awaitingHostKey:
            return .yellow
        case .failed:
            return .red
        case .disconnected:
            return .secondary.opacity(0.75)
        }
    }
}

#Preview("主窗口（演示数据）") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.mainwindow")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    return MainWindowView(store: store) { runtime in
        Text("详情视图：\(runtime.config.name)")
    }
    .frame(width: 1120, height: 720)
}
