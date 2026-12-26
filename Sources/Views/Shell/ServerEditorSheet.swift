import AppKit
import SwiftUI

struct ServerEditorSheet: View {
    @Bindable var store: MonitorStore
    private let editingConfig: ServerConfig?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var group: String
    @State private var host: String
    @State private var portText: String
    @State private var username: String
    @State private var authKind: AuthKind
    @State private var keyFilePath: String
    @State private var password: String = ""
    @State private var proxyJump: String
    @State private var sshConfigAlias: String
    @State private var notes: String
    @State private var isEnabled: Bool
    @State private var hasStoredPassword: Bool
    @State private var copiedKeyFeedback: String?

    private enum AuthKind: String, CaseIterable, Identifiable {
        case sshConfig = "SSH Config"
        case managedKey = "专属密钥"
        case keyFile = "私钥文件"
        case password = "密码"

        var id: String { rawValue }
    }

    init(store: MonitorStore, editingConfig: ServerConfig? = nil) {
        self.store = store
        self.editingConfig = editingConfig

        let initial = editingConfig
        _name = State(initialValue: initial?.name ?? "")
        _group = State(initialValue: initial?.group ?? "默认分组")
        _host = State(initialValue: initial?.host ?? "")
        _portText = State(initialValue: String(initial?.port ?? 22))
        _username = State(initialValue: initial?.username ?? "root")
        _proxyJump = State(initialValue: initial?.proxyJump ?? "")
        _sshConfigAlias = State(initialValue: initial?.sshConfigAlias ?? "")
        _notes = State(initialValue: initial?.notes ?? "")
        _isEnabled = State(initialValue: initial?.isEnabled ?? true)

        switch initial?.authMethod ?? .sshConfig {
        case .sshConfig:
            _authKind = State(initialValue: .sshConfig)
            _keyFilePath = State(initialValue: "~/.ssh/id_ed25519")
        case .managedKey:
            _authKind = State(initialValue: .managedKey)
            _keyFilePath = State(initialValue: "~/.ssh/id_ed25519")
        case .keyFile(let path):
            _authKind = State(initialValue: .keyFile)
            _keyFilePath = State(initialValue: path)
        case .password:
            _authKind = State(initialValue: .password)
            _keyFilePath = State(initialValue: "~/.ssh/id_ed25519")
        }

        if let id = initial?.id, case .password = initial?.authMethod {
            _hasStoredPassword = State(initialValue: store.loadPassword(for: id) != nil)
        } else {
            _hasStoredPassword = State(initialValue: false)
        }
    }

    private var isEditing: Bool {
        editingConfig != nil
    }

    private var existingGroups: [String] {
        let groups = Set(store.servers.map(\.config.displayGroup)).union(["默认分组", "生产环境", "测试环境"])
        return groups.sorted()
    }

    private var parsedPort: Int? {
        guard let value = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(value) else {
            return nil
        }
        return value
    }

    private var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请输入服务器名称"
        }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlias = sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.isEmpty && trimmedAlias.isEmpty {
            return "请输入主机地址或 SSH Config 别名"
        }
        if parsedPort == nil {
            return "端口必须是 1 至 65535 之间的整数"
        }
        if authKind == .managedKey && store.managedSSHKeyInfo == nil {
            return "请先点击下方按钮生成本机专属密钥"
        }
        if authKind == .keyFile && keyFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请选择或输入私钥文件路径"
        }
        if authKind == .password && password.isEmpty && !hasStoredPassword {
            return "请输入 SSH 登录密码"
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isEditing ? "编辑服务器" : "添加服务器")
                    .font(.headline)
                Spacer()
                if isEditing, let config = editingConfig {
                    Text(config.displayAddress)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section("基本信息") {
                    TextField("服务器名称", text: $name, prompt: Text("例如：生产 Web 节点 · Tokyo"))

                    HStack(spacing: 8) {
                        TextField("分组", text: $group, prompt: Text("默认分组"))
                        Menu {
                            ForEach(existingGroups, id: \.self) { existing in
                                Button(existing) {
                                    group = existing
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

                    TextField("备注（可选）", text: $notes, prompt: Text("记录节点用途、机房位置等"))

                    Toggle("启动时自动连接监控", isOn: $isEnabled)
                }

                Section("SSH 连接") {
                    TextField("主机地址", text: $host, prompt: Text("IP 或域名，例如 203.0.113.42"))

                    HStack {
                        TextField("端口", text: $portText, prompt: Text("22"))
                            .monospacedDigit()
                            .frame(width: 110)
                        Spacer()
                        if parsedPort == nil {
                            Text("有效范围 1–65535")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    TextField("用户名", text: $username, prompt: Text("root"))

                    TextField("SSH Config 别名（可选）", text: $sshConfigAlias, prompt: Text("匹配 ~/.ssh/config 中的 Host 名称"))

                    TextField("ProxyJump 跳板机（可选）", text: $proxyJump, prompt: Text("例如：ops@bastion.example.com:22"))
                }

                Section("身份认证") {
                    Picker("认证方式", selection: $authKind) {
                        ForEach(AuthKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch authKind {
                    case .sshConfig:
                        Text("连接时将优先使用 ~/.ssh/config、默认私钥以及本机 ssh-agent。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case .managedKey:
                        if let keyInfo = store.managedSSHKeyInfo {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .foregroundStyle(.green)
                                        .font(.caption)
                                    Text("已就绪（\(keyInfo.algorithm) · \(keyInfo.fingerprintSHA256)）")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                HStack(spacing: 8) {
                                    Button {
                                        copyToClipboard(keyInfo.publicKeyAuthorizedLine, tag: "pub")
                                    } label: {
                                        Label(
                                            copiedKeyFeedback == "pub" ? "已复制公钥" : "复制公钥",
                                            systemImage: copiedKeyFeedback == "pub" ? "checkmark" : "doc.on.doc"
                                        )
                                    }
                                    .controlSize(.small)
                                    .pointingHandCursor()

                                    Button {
                                        copyToClipboard(keyInfo.installCommand, tag: "cmd")
                                    } label: {
                                        Label(
                                            copiedKeyFeedback == "cmd" ? "已复制命令" : "复制安装命令",
                                            systemImage: copiedKeyFeedback == "cmd" ? "checkmark" : "terminal"
                                        )
                                    }
                                    .controlSize(.small)
                                    .pointingHandCursor()
                                }
                                Text("请确保已将本机公钥写入目标服务器的 ~/.ssh/authorized_keys。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack(alignment: .center, spacing: 8) {
                                Text("尚未生成本机专属 Ed25519 密钥。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    _ = store.ensureManagedSSHKey()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "key.fill")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("立即生成密钥")
                                    }
                                    .padding(.horizontal, 3)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .fixedSize()
                                .pointingHandCursor()
                            }
                        }

                    case .keyFile:
                        HStack(spacing: 8) {
                            TextField("私钥路径", text: $keyFilePath, prompt: Text("~/.ssh/id_ed25519"))
                            Button("选择文件…") {
                                pickPrivateKeyFile()
                            }
                        }
                        Text("将通过 ssh -i 参数加载所选私钥文件，不会复制或上传私钥内容。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case .password:
                        SecureField(
                            hasStoredPassword ? "留空保持已存密码" : "SSH 登录密码",
                            text: $password,
                            prompt: Text(hasStoredPassword ? "安全区中已保存密码，输入新密码可覆盖" : "输入密码（AES-256-GCM 加密存储）")
                        )
                        .textContentType(nil)
                        .autocorrectionDisabled(true)
                        HStack(spacing: 6) {
                            Image(systemName: "lock.shield.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("密码使用 AES-256-GCM 加密保存在应用专属安全区中，绝不以明文存盘。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .textContentType(nil)
            .autocorrectionDisabled(true)

            Divider()

            HStack {
                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(isEditing ? "保存更改" : "添加服务器") {
                    saveServer()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(validationError != nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 610)
    }

    private func pickPrivateKeyFile() {
        let panel = NSOpenPanel()
        panel.title = "选择 SSH 私钥文件"
        panel.prompt = "选择"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }

        if panel.runModal() == .OK, let selectedURL = panel.url {
            let homePath = FileManager.default.homeDirectoryForCurrentUser.path
            let rawPath = selectedURL.path
            if rawPath.hasPrefix(homePath + "/") {
                keyFilePath = "~/" + String(rawPath.dropFirst(homePath.count + 1))
            } else {
                keyFilePath = rawPath
            }
        }
    }

    private func saveServer() {
        guard let port = parsedPort else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProxy = proxyJump.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlias = sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let authMethod: SSHAuthMethod = switch authKind {
        case .sshConfig:
            .sshConfig
        case .managedKey:
            .managedKey
        case .keyFile:
            .keyFile(path: keyFilePath.trimmingCharacters(in: .whitespacesAndNewlines))
        case .password:
            .password
        }

        let config = ServerConfig(
            id: editingConfig?.id ?? UUID(),
            name: trimmedName,
            group: trimmedGroup.isEmpty ? "默认分组" : trimmedGroup,
            host: trimmedHost.isEmpty ? trimmedAlias : trimmedHost,
            port: port,
            username: trimmedUser.isEmpty ? "root" : trimmedUser,
            authMethod: authMethod,
            proxyJump: trimmedProxy.isEmpty ? nil : trimmedProxy,
            sshConfigAlias: trimmedAlias.isEmpty ? nil : trimmedAlias,
            notes: trimmedNotes,
            isEnabled: isEnabled,
            sortOrder: editingConfig?.sortOrder ?? 0
        )

        let passwordToPersist: String? = (authKind == .password && !password.isEmpty) ? password : nil

        if isEditing {
            store.updateServer(config, password: passwordToPersist)
        } else {
            store.addServer(config, password: passwordToPersist)
        }

        dismiss()
    }

    private func copyToClipboard(_ value: String, tag: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        copiedKeyFeedback = tag
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            if copiedKeyFeedback == tag {
                copiedKeyFeedback = nil
            }
        }
    }
}

#Preview("添加服务器") {
    ServerEditorSheet(store: MonitorStore(services: .stub))
}
