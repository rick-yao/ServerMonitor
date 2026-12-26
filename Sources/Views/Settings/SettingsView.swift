import AppKit
import SwiftUI

struct SettingsView: View {
    enum Tab: Hashable {
        case general
        case displayAndNetwork
        case menuBar
        case sshKey
    }

    @Bindable var store: MonitorStore
    @State private var selectedTab: Tab
    @State private var copiedKind: String?
    @State private var isConfirmingRegenerateKey: Bool = false

    init(store: MonitorStore, initialTab: Tab = .general) {
        self.store = store
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tag(Tab.general)
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }

            displayAndNetworkTab
                .tag(Tab.displayAndNetwork)
                .tabItem {
                    Label("显示与网络", systemImage: "network")
                }

            menuBarTab
                .tag(Tab.menuBar)
                .tabItem {
                    Label("菜单栏", systemImage: "menubar.rectangle")
                }

            sshKeyTab
                .tag(Tab.sshKey)
                .tabItem {
                    Label("SSH 密钥", systemImage: "key.fill")
                }
        }
        .padding(.top, 4)
        .frame(minWidth: 560, idealWidth: 580, minHeight: 640, idealHeight: 690)
        .onAppear {
            store.refreshLaunchAtLoginStatus()
            store.refreshManagedSSHKey()
        }
        .alert("重新生成本机专属密钥？", isPresented: $isConfirmingRegenerateKey) {
            Button("取消", role: .cancel) {}
            Button("重新生成", role: .destructive) {
                _ = store.regenerateManagedSSHKey()
            }
        } message: {
            Text("重新生成后会替换当前设备的 Ed25519 密钥对。之前使用本机专属密钥连接的服务器需要将新的公钥重新添加到 ~/.ssh/authorized_keys。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshLaunchAtLoginStatus()
        }
    }

    // MARK: - 通用

    private var generalTab: some View {
        Form {
            Section("采样与趋势") {
                Picker(
                    "采样刷新间隔",
                    selection: Binding(
                        get: { store.settings.refreshInterval },
                        set: { store.setRefreshInterval($0) }
                    )
                ) {
                    ForEach(RefreshInterval.allCases) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                .pickerStyle(.segmented)

                Picker("默认趋势图时间窗口", selection: $store.settings.chartTimeRange) {
                    ForEach(ChartTimeRange.allCases) { range in
                        Text(range.label).tag(range)
                    }
                }
            }

            Section("本机监控") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        "检测本机",
                        isOn: Binding(
                            get: { store.settings.monitorLocalHost },
                            set: { store.setMonitorLocalHost($0) }
                        )
                    )
                    Text("直接通过 macOS 本地系统接口实时采集本机 CPU、内存、GPU、网络、磁盘与进程状态，无需 SSH。本机将独立置顶显示于首位，不可修改或调整顺序。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("启动与后台运行") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        "开机时自动启动 ServerMonitor",
                        isOn: Binding(
                            get: { store.launchAtLoginStatus.isEnabled },
                            set: { store.setLaunchAtLogin($0) }
                        )
                    )
                    Text("开机自启时默认静默运行，仅在顶部菜单栏显示图标，不弹出主窗口。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if store.launchAtLoginStatus == .requiresApproval {
                    HStack(spacing: 8) {
                        Text("需要在「系统设置 → 通用 → 登录项与扩展」中允许 ServerMonitor 开机启动。")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("打开系统设置…") {
                            store.openSystemLoginItemsSettings()
                        }
                        .controlSize(.small)
                        .pointingHandCursor()
                    }
                } else if let error = store.launchAtLoginError {
                    Text(error)
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.red)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("关闭主窗口时保持菜单栏后台运行", isOn: $store.settings.keepRunningOnWindowClose)
                    Text("开启后关闭主窗口会自动隐藏 Dock 图标，后续可通过顶部菜单栏图标重新进入主窗口。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("演示预览") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        "启用演示数据模式",
                        isOn: Binding(
                            get: { store.settings.demoModeEnabled },
                            set: { store.setDemoMode($0) }
                        )
                    )
                    Text("开启后将展示内置模拟服务器及实时指标，不会连接真实主机，也不会覆盖已保存的服务器列表。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("关于") {
                let version = AppVersion.current
                HStack(spacing: 10) {
                    if let appIcon = NSApp.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .frame(width: 34, height: 34)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ServerMonitor")
                            .font(AppTypography.sectionTitle)
                        Text("macOS 无代理 Linux 服务器实时监控工具")
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(version.detailedString)
                        .font(AppTypography.codeMeta)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 显示与网络

    private var displayAndNetworkTab: some View {
        Form {
            Section("网速显示") {
                Picker("网速显示单位", selection: $store.settings.speedUnit) {
                    ForEach(SpeedUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section("默认过滤项") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("默认显示虚拟网卡", isOn: $store.settings.showVirtualNetworkInterfaces)
                    Text("包含 docker0、veth*、br-* 与 lo 等虚拟或回环网络接口。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("默认显示系统挂载点", isOn: $store.settings.showAllDiskMounts)
                    Text("包含 tmpfs、devtmpfs、squashfs、overlay 等系统伪文件系统挂载点。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 菜单栏

    private var menuBarTab: some View {
        Form {
            Section("菜单栏状态图标") {
                Toggle("显示菜单栏图标", isOn: $store.settings.showMenuBarIcon)
            }

            Section("常驻状态展示") {
                Picker("菜单栏常驻展示方式", selection: $store.settings.pinnedMenuBarMetric) {
                    Text("仅图标").tag(PinnedMenuBarMetric.iconOnly)
                    Text("钉选服务器 CPU").tag(PinnedMenuBarMetric.cpu)
                    Text("钉选服务器网速").tag(PinnedMenuBarMetric.network)
                }
                .disabled(!store.settings.showMenuBarIcon)

                Picker("钉选服务器", selection: $store.settings.pinnedMenuBarServerID) {
                    Text("自动（首台在线服务器）").tag(UUID?.none)
                    ForEach(store.servers) { server in
                        Text(server.config.name).tag(Optional(server.id))
                    }
                }
                .disabled(!store.settings.showMenuBarIcon || store.settings.pinnedMenuBarMetric == .iconOnly)

                if store.settings.showMenuBarIcon {
                    HStack {
                        Text("当前预览")
                            .foregroundStyle(.secondary)
                        Spacer()
                        MenuBarLabelView(store: store)
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - SSH 密钥

    private var sshKeyTab: some View {
        Form {
            Section("本机专属 SSH 密钥（Ed25519）") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("为当前设备生成一把独立的 Ed25519 密钥对，私钥使用 AES-256-GCM 加密保存在应用专属安全区（不触发系统钥匙串密码弹窗）。只需把下方公钥放到服务器的 ~/.ssh/authorized_keys，即可免密安全登录。")
                        .font(AppTypography.fieldLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let error = store.managedSSHKeyError {
                        Text(error)
                            .font(AppTypography.fieldLabel)
                            .foregroundStyle(.red)
                    }
                }

                if let keyInfo = store.managedSSHKeyInfo {
                    LabeledContent("算法与标识") {
                        Text("\(keyInfo.algorithm) · \(keyInfo.comment)")
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.primary)
                    }

                    LabeledContent("SHA-256 指纹") {
                        Text(keyInfo.fingerprintSHA256)
                            .font(AppTypography.codeMeta)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("公钥（添加到服务器 ~/.ssh/authorized_keys）")
                                .font(AppTypography.fieldLabel.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                copyKeyString(keyInfo.publicKeyAuthorizedLine, kind: "pubkey")
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: copiedKind == "pubkey" ? "checkmark.circle.fill" : "doc.on.doc")
                                        .font(.system(size: 11, weight: .medium))
                                    Text(copiedKind == "pubkey" ? "已复制公钥" : "复制公钥")
                                }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .pointingHandCursor()
                        }

                        Text(keyInfo.publicKeyAuthorizedLine)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("一键部署到服务器的终端命令")
                                .font(AppTypography.fieldLabel.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                copyKeyString(keyInfo.installCommand, kind: "install")
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: copiedKind == "install" ? "checkmark.circle.fill" : "terminal")
                                        .font(.system(size: 11, weight: .medium))
                                    Text(copiedKind == "install" ? "已复制命令" : "复制安装命令")
                                }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .pointingHandCursor()
                        }

                        Text(keyInfo.installCommand)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }

                    HStack {
                        Spacer()
                        Button(role: .destructive) {
                            isConfirmingRegenerateKey = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("重新生成密钥…")
                            }
                        }
                        .controlSize(.small)
                        .pointingHandCursor()
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("尚未生成本机专属密钥")
                                .font(AppTypography.rowPrimary)
                            Text("点击右侧按钮立即生成 Ed25519 密钥对并加密存入应用专属安全区。")
                                .font(AppTypography.fieldLabel)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            _ = store.ensureManagedSSHKey()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("生成专属密钥")
                            }
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .fixedSize()
                        .pointingHandCursor()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func copyKeyString(_ text: String, kind: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copiedKind = kind
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            if copiedKind == kind {
                copiedKind = nil
            }
        }
    }
}

#Preview("设置窗口") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.settings")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    return SettingsView(store: store)
}
