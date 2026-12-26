import UIKit

/// Secondary list pushed from Settings showing persisted TOFU trusted SSH hosts (`known_hosts.json`),
/// with swipe-to-revoke so users can handle reinstalled servers safely.
final class KnownHostsViewController: UITableViewController {
    private let verifier: IOSHostKeyVerifier
    private var records: [TrustedHostKeyRecord] = []

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df
    }()

    init(verifier: IOSHostKeyVerifier) {
        self.verifier = verifier
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "已信任主机"
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = Theme.pageBackground
        reloadRecords()
    }

    private func reloadRecords() {
        records = verifier.listTrustedHosts()
        tableView.reloadData()
        updateEmptyBackground()
    }

    private func updateEmptyBackground() {
        if records.isEmpty {
            let label = UILabel()
            label.text = "暂无已信任的 SSH 主机\n\n首次连接服务器并确认指纹后，会自动记录在此处。"
            label.font = .systemFont(ofSize: 14)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            label.numberOfLines = 0
            tableView.backgroundView = label
        } else {
            tableView.backgroundView = nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        records.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let record = records[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none
        cell.textLabel?.text = "\(record.displayEndpoint)  (\(record.keyType))"
        cell.textLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
        cell.detailTextLabel?.text = "\(record.fingerprintSHA256)\n信任于 \(dateFormatter.string(from: record.trustedAt))"
        cell.detailTextLabel?.font = Theme.codeFont(size: 11)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 0
        return cell
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let record = records[indexPath.row]
        let revokeAction = UIContextualAction(style: .destructive, title: "移除信任") { [weak self] _, _, done in
            self?.confirmRevoke(record: record)
            done(true)
        }
        revokeAction.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [revokeAction])
    }

    private func confirmRevoke(record: TrustedHostKeyRecord) {
        let alert = UIAlertController(
            title: "移除主机信任？",
            message: "移除 \(record.displayEndpoint) 后，下次连接该服务器将重新弹出指纹确认框。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "移除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            try? self.verifier.revokeHost(host: record.host, port: record.port)
            Haptics.warning()
            self.reloadRecords()
        })
        present(alert, animated: true)
    }
}
