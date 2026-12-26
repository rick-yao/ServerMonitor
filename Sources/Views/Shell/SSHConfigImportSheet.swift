import SwiftUI

struct SSHConfigImportSheet: View {
    @Bindable var store: MonitorStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAliases: Set<String> = []
    @State private var targetGroup: String = "SSH 导入"
    @State private var hasLoaded: Bool = false

    init(store: MonitorStore) {
        self.store = store
    }

    private var existingTargetKeys: Set<String> {
        Set(store.servers.map { "\($0.config.effectiveSSHTarget):\($0.config.port)" })
    }

    private var existingAliases: Set<String> {
        Set(store.servers.compactMap { $0.config.sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private var existingGroups: [String] {
        let groups = Set(store.servers.map(\.config.displayGroup)).union(["SSH 导入", "生产环境", "默认分组"])
        return groups.sorted()
    }

    private func isAlreadyAdded(_ entry: SSHConfigHostEntry) -> Bool {
        let candidate = entry.toServerConfig(group: targetGroup)
        let key = "\(candidate.effectiveSSHTarget):\(candidate.port)"
        return existingTargetKeys.contains(key) || existingAliases.contains(entry.alias)
    }

    private var importableEntries: [SSHConfigHostEntry] {
        store.discoveredSSHHosts.filter { !isAlreadyAdded($0) }
    }

    private var selectedEntries: [SSHConfigHostEntry] {
        importableEntries.filter { selectedAliases.contains($0.alias) }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            groupSelectionBar
            Divider()
            hostListContent
            Divider()
            footerBar
        }
        .frame(width: 540, height: 480)
        .onAppear {
            if !hasLoaded {
                hasLoaded = true
                reloadHosts()
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .font(.title3)
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("从 ~/.ssh/config 导入服务器")
                    .font(.headline)
                Text("共发现 \(store.discoveredSSHHosts.count) 个主机条目，其中 \(importableEntries.count) 个可导入")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                reloadHosts()
            } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Target Group & Quick Select

    private var groupSelectionBar: some View {
        HStack(spacing: 12) {
            Text("目标分组")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                TextField("SSH 导入", text: $targetGroup)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(nil)
                    .autocorrectionDisabled(true)
                    .frame(width: 150)

                Menu {
                    ForEach(existingGroups, id: \.self) { group in
                        Button(group) {
                            targetGroup = group
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("选择已有分组")
            }

            Spacer()

            Button("全选可导入") {
                selectedAliases = Set(importableEntries.map(\.alias))
            }
            .buttonStyle(.link)
            .disabled(importableEntries.isEmpty)

            Button("清空选择") {
                selectedAliases.removeAll()
            }
            .buttonStyle(.link)
            .disabled(selectedAliases.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - List

    @ViewBuilder
    private var hostListContent: some View {
        if store.discoveredSSHHosts.isEmpty {
            ContentUnavailableView {
                Label("未发现可导入的主机配置", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("未在 ~/.ssh/config 中找到有效的非通配符 Host 条目，请确认文件存在且包含明确的主机别名。")
            } actions: {
                Button("重新扫描") {
                    reloadHosts()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(store.discoveredSSHHosts) { entry in
                    let alreadyAdded = isAlreadyAdded(entry)
                    SSHImportHostRow(
                        entry: entry,
                        isAlreadyAdded: alreadyAdded,
                        isSelected: Binding(
                            get: { !alreadyAdded && selectedAliases.contains(entry.alias) },
                            set: { checked in
                                if checked {
                                    selectedAliases.insert(entry.alias)
                                } else {
                                    selectedAliases.remove(entry.alias)
                                }
                            }
                        )
                    )
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Text("已选择 \(selectedEntries.count) 台服务器")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Spacer()

            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("导入所选（\(selectedEntries.count)）") {
                let trimmedGroup = targetGroup.trimmingCharacters(in: .whitespacesAndNewlines)
                store.importSSHHosts(selectedEntries, group: trimmedGroup.isEmpty ? "SSH 导入" : trimmedGroup)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(selectedEntries.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func reloadHosts() {
        store.discoverSSHConfigHosts()
        selectedAliases = Set(importableEntries.map(\.alias))
    }
}

private struct SSHImportHostRow: View {
    let entry: SSHConfigHostEntry
    let isAlreadyAdded: Bool
    @Binding var isSelected: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: $isSelected)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(isAlreadyAdded)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(entry.alias)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isAlreadyAdded ? .secondary : .primary)

                    if isAlreadyAdded {
                        Text("已添加")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    Text(endpointSummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if let proxy = entry.proxyJump, !proxy.isEmpty {
                        Label(proxy, systemImage: "arrow.triangle.branch")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let identity = entry.identityFile, !identity.isEmpty {
                        Label((identity as NSString).lastPathComponent, systemImage: "key")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .pointingHandCursor(!isAlreadyAdded)
        .onTapGesture {
            guard !isAlreadyAdded else { return }
            isSelected.toggle()
        }
    }

    private var endpointSummary: String {
        let host = (entry.hostName?.isEmpty == false) ? entry.hostName! : entry.alias
        let userPrefix = (entry.user?.isEmpty == false) ? "\(entry.user!)@" : ""
        let port = entry.port ?? 22
        if port == 22 {
            return "\(userPrefix)\(host)"
        }
        return "\(userPrefix)\(host):\(port)"
    }
}

#Preview("导入 SSH Config") {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "preview.sshimport")!, launchArguments: ["--demo"])
    let store = MonitorStore(services: .stub, settings: settings)
    store.bootstrap()
    return SSHConfigImportSheet(store: store)
}
