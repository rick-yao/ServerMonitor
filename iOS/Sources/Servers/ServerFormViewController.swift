import ServerMonitorCore
import UIKit

/// Pure validator for server form inputs (also unit-tested).
public enum ServerFormValidator {
    public struct ValidationError: Equatable, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func validate(
        name: String,
        host: String,
        portText: String,
        username: String,
        usesPassword: Bool,
        password: String,
        isEditingExistingPassword: Bool
    ) -> Result<Int, ValidationError> {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            return .failure(.init(message: "请填写服务器主机地址或 IP"))
        }

        let trimmedPort = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = trimmedPort.isEmpty ? 22 : (Int(trimmedPort) ?? -1)
        guard (1...65535).contains(port) else {
            return .failure(.init(message: "端口号必须在 1 到 65535 之间"))
        }

        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty else {
            return .failure(.init(message: "请填写 SSH 登录用户名"))
        }

        if usesPassword && password.isEmpty && !isEditingExistingPassword {
            return .failure(.init(message: "使用密码认证时请填写 SSH 密码"))
        }

        _ = name
        return .success(port)
    }
}

/// Modal Add / Edit Server sheet.
/// Defaults to `.managedKey` with inline key generation & one-click install command copy,
/// plus quick selection from existing server groups.
final class ServerFormViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case basic
        case connection
        case authentication
        case extra
    }

    private let container: AppContainer
    private let editingConfig: ServerConfig?
    private var lastKeyFingerprint: String?

    private let nameField = UITextField()
    private let groupField = UITextField()
    private let hostField = UITextField()
    private let portField = UITextField()
    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let notesField = UITextField()
    private let enabledSwitch = UISwitch()
    private let authSegment = UISegmentedControl(items: ["本机专属密钥", "密码"])

    private var hasExistingPassword = false

    init(container: AppContainer, editingConfig: ServerConfig?) {
        self.container = container
        self.editingConfig = editingConfig
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = editingConfig == nil ? "添加服务器" : "编辑服务器"
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(handleCancel)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存",
            style: .prominent,
            target: self,
            action: #selector(handleSave)
        )

        configureFields()
        populateInitialValues()
        lastKeyFingerprint = container.store.managedSSHKeyInfo?.fingerprintSHA256
    }

    override func updateProperties() {
        super.updateProperties()
        let currentFP = container.store.managedSSHKeyInfo?.fingerprintSHA256
        guard currentFP != lastKeyFingerprint else { return }
        lastKeyFingerprint = currentFP
        if authSegment.selectedSegmentIndex == 0 {
            tableView.reloadSections(IndexSet(integer: Section.authentication.rawValue), with: .none)
        }
    }

    private func configureFields() {
        nameField.placeholder = "如：北京主力机（留空自动用主机名）"
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .next

        groupField.placeholder = "默认分组"
        groupField.clearButtonMode = .whileEditing

        hostField.placeholder = "192.168.1.10 或 server.example.com"
        hostField.keyboardType = .URL
        hostField.autocapitalizationType = .none
        hostField.autocorrectionType = .no
        hostField.clearButtonMode = .whileEditing

        portField.placeholder = "22"
        portField.keyboardType = .numberPad

        usernameField.placeholder = "root"
        usernameField.autocapitalizationType = .none
        usernameField.autocorrectionType = .no
        usernameField.clearButtonMode = .whileEditing

        passwordField.placeholder = "SSH 登录密码（加密存钥匙串）"
        passwordField.isSecureTextEntry = true
        passwordField.autocapitalizationType = .none
        passwordField.autocorrectionType = .no
        passwordField.clearButtonMode = .whileEditing

        notesField.placeholder = "可选备注"
        notesField.clearButtonMode = .whileEditing

        authSegment.addTarget(self, action: #selector(handleAuthChanged), for: .valueChanged)
    }

    private func populateInitialValues() {
        if let config = editingConfig {
            nameField.text = config.name
            groupField.text = config.group
            hostField.text = config.host
            portField.text = "\(config.port)"
            usernameField.text = config.username
            notesField.text = config.notes
            enabledSwitch.isOn = config.isEnabled

            switch config.authMethod {
            case .password:
                authSegment.selectedSegmentIndex = 1
                let existing = container.store.loadPassword(for: config.id) ?? ""
                hasExistingPassword = !existing.isEmpty
                passwordField.placeholder = hasExistingPassword ? "留空则保留原密码" : "请输入 SSH 密码"
            case .managedKey, .keyFile, .sshConfig:
                authSegment.selectedSegmentIndex = 0
            }
        } else {
            groupField.text = "默认分组"
            portField.text = "22"
            usernameField.text = "root"
            enabledSwitch.isOn = true
            authSegment.selectedSegmentIndex = 0
        }
    }

    private var existingGroups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for (group, _) in container.store.groupedServers {
            if seen.insert(group).inserted {
                result.append(group)
            }
        }
        if !seen.contains("默认分组") {
            result.insert("默认分组", at: 0)
        }
        return result
    }

    // MARK: - Actions

    @objc private func handleCancel() {
        dismiss(animated: true)
    }

    @objc private func handleAuthChanged() {
        tableView.reloadSections(IndexSet(integer: Section.authentication.rawValue), with: .automatic)
    }

    @objc private func handleSave() {
        let usesPassword = authSegment.selectedSegmentIndex == 1
        let nameInput = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hostInput = (hostField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let portInput = portField.text ?? ""
        let userInput = (usernameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let passwordInput = passwordField.text ?? ""
        let groupInput = (groupField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let notesInput = (notesField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let validation = ServerFormValidator.validate(
            name: nameInput,
            host: hostInput,
            portText: portInput,
            username: userInput,
            usesPassword: usesPassword,
            password: passwordInput,
            isEditingExistingPassword: hasExistingPassword
        )

        switch validation {
        case .failure(let error):
            Haptics.error()
            let alert = UIAlertController(title: "请检查输入", message: error.message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好的", style: .default))
            present(alert, animated: true)

        case .success(let validPort):
            if !usesPassword && container.store.managedSSHKeyInfo == nil {
                _ = container.store.ensureManagedSSHKey(comment: container.defaultKeyComment)
            }

            let resolvedName = nameInput.isEmpty ? hostInput : nameInput
            let resolvedGroup = groupInput.isEmpty ? "默认分组" : groupInput
            let authMethod: SSHAuthMethod = usesPassword ? .password : .managedKey

            if var existing = editingConfig {
                existing.name = resolvedName
                existing.group = resolvedGroup
                existing.host = hostInput
                existing.port = validPort
                existing.username = userInput
                existing.authMethod = authMethod
                existing.notes = notesInput
                existing.isEnabled = enabledSwitch.isOn
                container.store.updateServer(existing, password: usesPassword ? passwordInput : nil)
            } else {
                let config = ServerConfig(
                    name: resolvedName,
                    group: resolvedGroup,
                    host: hostInput,
                    port: validPort,
                    username: userInput,
                    authMethod: authMethod,
                    notes: notesInput,
                    isEnabled: enabledSwitch.isOn
                )
                container.store.addServer(config, password: usesPassword ? passwordInput : nil)
            }
            Haptics.success()
            dismiss(animated: true)
        }
    }

    @objc private func handlePickGroup() {
        let sheet = UIAlertController(title: "选择已有分组", message: nil, preferredStyle: .actionSheet)
        for group in existingGroups {
            sheet.addAction(UIAlertAction(title: group, style: .default) { [weak self] _ in
                self?.groupField.text = group
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func handleGenerateKey() {
        Haptics.success()
        _ = container.store.ensureManagedSSHKey(comment: container.defaultKeyComment)
    }

    private func copyToPasteboard(_ text: String, feedbackTitle: String) {
        UIPasteboard.general.string = text
        Haptics.success()
        let alert = UIAlertController(title: feedbackTitle, message: nil, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            alert.dismiss(animated: true)
        }
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .basic:
            return 2
        case .connection:
            return 3
        case .authentication:
            if authSegment.selectedSegmentIndex == 1 {
                return 2
            }
            return container.store.managedSSHKeyInfo == nil ? 2 : 4
        case .extra:
            return 2
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .basic: return "基本信息"
        case .connection: return "SSH 连接"
        case .authentication: return "身份认证"
        case .extra: return "其他"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .authentication, authSegment.selectedSegmentIndex == 0 else {
            return nil
        }
        return "推荐将本机专属 Ed25519 公钥写入目标服务器 ~/.ssh/authorized_keys，私钥仅保存在 iPhone 钥匙串中。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }

        switch sec {
        case .basic:
            if indexPath.row == 0 {
                return makeTextFieldCell(title: "名称", field: nameField)
            } else {
                let cell = makeTextFieldCell(title: "分组", field: groupField)
                let pickerBtn = UIButton(type: .system)
                pickerBtn.setImage(UIImage(systemName: "chevron.up.chevron.down"), for: .normal)
                pickerBtn.addTarget(self, action: #selector(handlePickGroup), for: .touchUpInside)
                pickerBtn.sizeToFit()
                cell.accessoryView = pickerBtn
                return cell
            }

        case .connection:
            switch indexPath.row {
            case 0: return makeTextFieldCell(title: "主机", field: hostField)
            case 1: return makeTextFieldCell(title: "端口", field: portField)
            default: return makeTextFieldCell(title: "用户名", field: usernameField)
            }

        case .authentication:
            if indexPath.row == 0 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                authSegment.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(authSegment)
                NSLayoutConstraint.activate([
                    authSegment.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                    authSegment.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
                    authSegment.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                    authSegment.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16)
                ])
                return cell
            }

            if authSegment.selectedSegmentIndex == 1 {
                return makeTextFieldCell(title: "密码", field: passwordField)
            }

            // Managed Key inline helper rows
            if let keyInfo = container.store.managedSSHKeyInfo {
                let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
                switch indexPath.row {
                case 1:
                    cell.selectionStyle = .none
                    cell.textLabel?.text = "本机专属密钥已就绪（\(keyInfo.algorithm)）"
                    cell.textLabel?.font = .systemFont(ofSize: 14, weight: .medium)
                    cell.detailTextLabel?.text = keyInfo.fingerprintSHA256
                    cell.detailTextLabel?.font = Theme.codeFont(size: 11)
                    cell.detailTextLabel?.textColor = .secondaryLabel
                    cell.imageView?.image = UIImage(systemName: "checkmark.shield.fill")
                    cell.imageView?.tintColor = Theme.online
                case 2:
                    cell.textLabel?.text = "复制公钥（authorized_keys 行）"
                    cell.textLabel?.textColor = .tintColor
                    cell.imageView?.image = UIImage(systemName: "doc.on.doc")
                default:
                    cell.textLabel?.text = "复制 Linux 一键安装命令"
                    cell.textLabel?.textColor = .tintColor
                    cell.imageView?.image = UIImage(systemName: "terminal")
                }
                return cell
            } else {
                let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
                cell.textLabel?.text = "一键生成本机专属 Ed25519 密钥"
                cell.textLabel?.textColor = .tintColor
                cell.detailTextLabel?.text = "当前设备尚未生成专属密钥，点击立即创建"
                cell.detailTextLabel?.textColor = .secondaryLabel
                cell.imageView?.image = UIImage(systemName: "key.fill")
                return cell
            }

        case .extra:
            if indexPath.row == 0 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                cell.textLabel?.text = "启用自动连接"
                cell.accessoryView = enabledSwitch
                return cell
            } else {
                return makeTextFieldCell(title: "备注", field: notesField)
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .authentication,
              authSegment.selectedSegmentIndex == 0 else {
            return
        }
        if let keyInfo = container.store.managedSSHKeyInfo {
            if indexPath.row == 2 {
                copyToPasteboard(keyInfo.publicKeyAuthorizedLine, feedbackTitle: "已复制公钥")
            } else if indexPath.row == 3 {
                copyToPasteboard(keyInfo.installCommand, feedbackTitle: "已复制一键安装命令")
            }
        } else if indexPath.row == 1 {
            handleGenerateKey()
        }
    }

    private func makeTextFieldCell(title: String, field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15, weight: .regular)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false

        field.font = .systemFont(ofSize: 15, weight: .regular)
        field.textColor = .label
        field.translatesAutoresizingMaskIntoConstraints = false

        cell.contentView.addSubview(label)
        cell.contentView.addSubview(field)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
            label.widthAnchor.constraint(equalToConstant: 64),

            field.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11)
        ])

        return cell
    }
}
