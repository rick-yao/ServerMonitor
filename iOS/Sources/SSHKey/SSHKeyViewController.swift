import ServerMonitorCore
import UIKit

/// Tab 2: Dedicated management of the device's app-managed Ed25519 SSH keypair (stored in iOS Keychain).
final class SSHKeyViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case keyIdentity
        case copyActions
        case management
    }

    private let container: AppContainer
    private var isViewVisible = false
    private var lastRenderedKeyInfo: ManagedSSHKeyInfo?
    private var lastRenderedError: String?
    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    init(container: AppContainer) {
        self.container = container
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "SSH 密钥"
        navigationItem.largeTitleDisplayMode = .automatic
        tableView.backgroundColor = Theme.pageBackground
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        container.store.refreshManagedSSHKey()
        setNeedsUpdateProperties()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isViewVisible = false
    }

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }
        let info = container.store.managedSSHKeyInfo
        let err = container.store.managedSSHKeyError
        guard info != lastRenderedKeyInfo || err != lastRenderedError else { return }
        lastRenderedKeyInfo = info
        lastRenderedError = err
        tableView.reloadData()
    }

    private var keyInfo: ManagedSSHKeyInfo? {
        container.store.managedSSHKeyInfo
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        keyInfo == nil ? 1 : Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard keyInfo != nil else { return 2 }
        switch Section(rawValue: section) {
        case .keyIdentity: return 4
        case .copyActions: return 2
        case .management: return 2
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard keyInfo != nil else { return "本机专属 Ed25519 密钥" }
        switch Section(rawValue: section) {
        case .keyIdentity: return "本机专属 Ed25519 密钥"
        case .copyActions: return "部署到 Linux 服务器"
        case .management: return "密钥生命周期"
        case .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if keyInfo == nil {
            return "本机专属密钥通过 Apple CryptoKit 在设备端生成，私钥永久保存在 iPhone 系统钥匙串中，不写入明文磁盘。"
        }
        switch Section(rawValue: section) {
        case .copyActions:
            return "复制一键安装命令并在目标 Linux 服务器终端执行，即可自动授权本机免密监控。"
        case .management:
            return "重新生成或删除密钥后，已使用该密钥的服务器需要更新 ~/.ssh/authorized_keys。"
        default:
            return container.store.managedSSHKeyError
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let info = keyInfo else {
            if indexPath.row == 0 {
                let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
                cell.selectionStyle = .none
                cell.imageView?.image = UIImage(systemName: "key.viewfinder")
                cell.imageView?.tintColor = .secondaryLabel
                cell.textLabel?.text = "尚未生成专属密钥"
                cell.textLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
                cell.detailTextLabel?.text = "生成后可用于所有 Linux 服务器的免密 SSH 监控认证。"
                cell.detailTextLabel?.numberOfLines = 0
                cell.detailTextLabel?.textColor = .secondaryLabel
                return cell
            } else {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.imageView?.image = UIImage(systemName: "plus.circle.fill")
                cell.imageView?.tintColor = .tintColor
                cell.textLabel?.text = "生成本机专属 Ed25519 密钥"
                cell.textLabel?.textColor = .tintColor
                cell.textLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
                return cell
            }
        }

        switch Section(rawValue: indexPath.section) {
        case .keyIdentity:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.selectionStyle = .none
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "算法与状态"
                cell.detailTextLabel?.text = "\(info.algorithm) · 已安全存于 iOS 钥匙串"
                cell.imageView?.image = UIImage(systemName: "checkmark.shield.fill")
                cell.imageView?.tintColor = Theme.online
            case 1:
                cell.textLabel?.text = "SHA-256 指纹"
                cell.detailTextLabel?.text = info.fingerprintSHA256
                cell.detailTextLabel?.font = Theme.codeFont(size: 11.5)
                cell.detailTextLabel?.numberOfLines = 0
            case 2:
                cell.textLabel?.text = "公钥（authorized_keys）"
                cell.detailTextLabel?.text = info.publicKeyAuthorizedLine
                cell.detailTextLabel?.font = Theme.codeFont(size: 11)
                cell.detailTextLabel?.numberOfLines = 3
            default:
                cell.textLabel?.text = "创建时间"
                cell.detailTextLabel?.text = dateFormatter.string(from: info.createdAt)
            }
            cell.detailTextLabel?.textColor = .secondaryLabel
            return cell

        case .copyActions:
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            if indexPath.row == 0 {
                cell.imageView?.image = UIImage(systemName: "doc.on.doc")
                cell.textLabel?.text = "复制公钥"
                cell.textLabel?.textColor = .tintColor
                cell.detailTextLabel?.text = "复制 ssh-ed25519 公钥行到剪贴板"
            } else {
                cell.imageView?.image = UIImage(systemName: "terminal")
                cell.textLabel?.text = "复制 Linux 一键安装命令"
                cell.textLabel?.textColor = .tintColor
                cell.detailTextLabel?.text = "自动创建 ~/.ssh 并追加到 authorized_keys"
            }
            cell.detailTextLabel?.textColor = .secondaryLabel
            return cell

        case .management:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            if indexPath.row == 0 {
                cell.imageView?.image = UIImage(systemName: "arrow.triangle.2.circlepath")
                cell.imageView?.tintColor = Theme.warning
                cell.textLabel?.text = "重新生成密钥"
                cell.textLabel?.textColor = Theme.warning
            } else {
                cell.imageView?.image = UIImage(systemName: "trash")
                cell.imageView?.tintColor = Theme.danger
                cell.textLabel?.text = "删除本机专属密钥"
                cell.textLabel?.textColor = Theme.danger
            }
            return cell

        case .none:
            return UITableViewCell()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        guard let info = keyInfo else {
            if indexPath.row == 1 {
                Haptics.success()
                _ = container.store.ensureManagedSSHKey(comment: container.defaultKeyComment)
            }
            return
        }

        switch Section(rawValue: indexPath.section) {
        case .copyActions:
            if indexPath.row == 0 {
                copyWithFeedback(info.publicKeyAuthorizedLine, message: "已复制公钥到剪贴板")
            } else {
                copyWithFeedback(info.installCommand, message: "已复制 Linux 一键安装命令")
            }

        case .management:
            if indexPath.row == 0 {
                confirmRegenerate()
            } else {
                confirmDelete()
            }

        default:
            break
        }
    }

    private func copyWithFeedback(_ content: String, message: String) {
        UIPasteboard.general.string = content
        Haptics.success()
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            alert.dismiss(animated: true)
        }
    }

    private func confirmRegenerate() {
        let alert = UIAlertController(
            title: "重新生成专属密钥？",
            message: "旧私钥将被覆盖且无法恢复，所有使用本机专属密钥的服务器都需要重新写入新公钥。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认重新生成", style: .destructive) { [weak self] _ in
            guard let self else { return }
            Haptics.warning()
            _ = self.container.store.regenerateManagedSSHKey(comment: self.container.defaultKeyComment)
        })
        present(alert, animated: true)
    }

    private func confirmDelete() {
        let alert = UIAlertController(
            title: "删除专属密钥？",
            message: "删除后，使用「本机专属密钥」认证的服务器将无法连接，直到重新生成并配置公钥。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认删除", style: .destructive) { [weak self] _ in
            Haptics.warning()
            self?.container.store.deleteManagedSSHKey()
        })
        present(alert, animated: true)
    }
}
