import ServerMonitorCore
import UIKit

/// Tab 1: Extreme-performance grouped compact server list powered by native iOS 27 `updateProperties()`:
/// - Zero `Task { @MainActor }` bridging allocations
/// - Off-screen gating (`0.000 ms` CPU while viewing Detail or other tabs)
/// - Cached group structure (never sorts/allocates `groupedServers` dictionary on metric ticks)
/// - Single-pass zero-allocation online/reconnecting/offline counting
/// - Per-row timestamp dirty check (only touches the exact visible cell whose server ticked)
/// - Deterministic row heights (`heightForRowAt`) — zero Auto Layout self-sizing solver during scroll
final class ServerListViewController: UIViewController {
    private struct ServerRowKey: Equatable {
        let id: UUID
        let group: String
        let sortOrder: Int
        let name: String
    }

    private struct RowRenderStamp: Equatable {
        let lastUpdated: Date?
        let connectionState: ServerConnectionState
        let address: String
        let name: String
        let speedUnit: SpeedUnit
        let includeVirtual: Bool
    }

    private let container: AppContainer
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let statusHeader = ServerStatusHeaderView()
    private let emptyStateView = UIView()
    private let refreshControl = UIRefreshControl()

    private var isViewVisible = false
    private var groupedData: [(group: String, servers: [ServerRuntimeState])] = []
    private var cachedStructureKeys: [ServerRowKey] = []
    private var lastRenderStampByID: [UUID: RowRenderStamp] = [:]
    private var lastDemoModeBannerState: Bool?
    private var lastHeaderWidth: CGFloat = 0

    init(container: AppContainer) {
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "服务器"
        view.backgroundColor = Theme.pageBackground

        setupNavigationBar()
        setupTableView()
        setupEmptyState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        setNeedsUpdateProperties()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isViewVisible = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeTableHeaderToFit(force: false)
    }

    // MARK: - Native iOS 26/27 Observation Update

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }

        let store = container.store
        let settings = store.settings
        let allServers = store.servers
        let isDemo = settings.demoModeEnabled
        let speedUnit = settings.speedUnit
        let showVirtual = settings.showVirtualNetworkInterfaces

        // Single-pass zero-allocation status counts + structural fingerprint
        var online = 0
        var reconnecting = 0
        var offline = 0
        var currentKeys: [ServerRowKey] = []
        currentKeys.reserveCapacity(allServers.count)

        for server in allServers {
            let state = server.connectionState
            if state.isConnected {
                online &+= 1
            } else if state.isConnectingOrReconnecting {
                reconnecting &+= 1
            } else {
                offline &+= 1
            }
            if !server.config.isLocalHost {
                let cfg = server.config
                currentKeys.append(ServerRowKey(
                    id: server.id,
                    group: cfg.displayGroup,
                    sortOrder: cfg.sortOrder,
                    name: cfg.name
                ))
            }
            // Subscribe to live per-server properties for visible rows
            _ = server.lastUpdated
        }

        let isEmpty = currentKeys.isEmpty
        if emptyStateView.isHidden != !isEmpty { emptyStateView.isHidden = !isEmpty }
        if tableView.isHidden != isEmpty { tableView.isHidden = isEmpty }

        statusHeader.update(
            online: online,
            reconnecting: reconnecting,
            offline: offline,
            isDemoMode: isDemo
        )
        if lastDemoModeBannerState != isDemo {
            lastDemoModeBannerState = isDemo
            sizeTableHeaderToFit(force: true)
        }

        // Only compute `store.groupedServers` when structure actually changed (add/delete/edit/group change)!
        if currentKeys != cachedStructureKeys {
            cachedStructureKeys = currentKeys
            groupedData = store.groupedServers
            lastRenderStampByID.removeAll(keepingCapacity: true)
            tableView.reloadData()
            return
        }

        // Per-row dirty check: only update visible cells whose underlying server actually changed!
        var needsHeightRecalc = false
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard indexPath.section < groupedData.count,
                  indexPath.row < groupedData[indexPath.section].servers.count else {
                continue
            }
            let runtime = groupedData[indexPath.section].servers[indexPath.row]
            let stamp = RowRenderStamp(
                lastUpdated: runtime.lastUpdated,
                connectionState: runtime.connectionState,
                address: runtime.config.displayAddress,
                name: runtime.config.name,
                speedUnit: speedUnit,
                includeVirtual: showVirtual
            )
            if lastRenderStampByID[runtime.id] == stamp {
                continue
            }
            lastRenderStampByID[runtime.id] = stamp
            if let cell = tableView.cellForRow(at: indexPath) as? ServerCompactCell {
                if cell.configure(with: runtime, settings: settings) {
                    needsHeightRecalc = true
                }
            }
        }
        if needsHeightRecalc {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        }
    }

    // MARK: - Setup

    private func setupNavigationBar() {
        navigationItem.largeTitleDisplayMode = .automatic
        let addButton = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(handleAddServer)
        )
        addButton.accessibilityLabel = "添加服务器"
        addButton.accessibilityIdentifier = "server.list.add"
        navigationItem.rightBarButtonItem = addButton
    }

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.accessibilityIdentifier = "server.list.table"
        tableView.backgroundColor = Theme.pageBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ServerCompactCell.self, forCellReuseIdentifier: ServerCompactCell.reuseIdentifier)
        tableView.estimatedRowHeight = ServerCompactCell.connectedHeight

        statusHeader.onExitDemoMode = { [weak self] in
            self?.container.store.setDemoMode(false)
        }
        tableView.tableHeaderView = statusHeader

        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupEmptyState() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true

        let iconView = UIImageView(
            image: UIImage(
                systemName: "server.rack",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 48, weight: .light)
            )
        )
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = "尚未添加服务器"
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        let descLabel = UILabel()
        descLabel.text = "通过 SSH 无代理实时监控 Linux 服务器的 CPU、内存、网络、磁盘、GPU 与容器状态。"
        descLabel.font = .systemFont(ofSize: 14, weight: .regular)
        descLabel.textColor = .secondaryLabel
        descLabel.textAlignment = .center
        descLabel.numberOfLines = 0

        var addConfig = UIButton.Configuration.filled()
        addConfig.title = "添加服务器"
        addConfig.image = UIImage(systemName: "plus")
        addConfig.imagePadding = 6
        addConfig.cornerStyle = .large
        addConfig.buttonSize = .large
        let addBtn = UIButton(configuration: addConfig)
        addBtn.addTarget(self, action: #selector(handleAddServer), for: .touchUpInside)

        var demoConfig = UIButton.Configuration.tinted()
        demoConfig.title = "开启演示模式体验"
        demoConfig.image = UIImage(systemName: "play.circle")
        demoConfig.imagePadding = 6
        demoConfig.cornerStyle = .large
        demoConfig.buttonSize = .medium
        let demoBtn = UIButton(configuration: demoConfig)
        demoBtn.addTarget(self, action: #selector(handleEnableDemoMode), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, descLabel, addBtn, demoBtn])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(24, after: descLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)

        view.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -32),
            addBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 210),
            demoBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])
    }

    private func sizeTableHeaderToFit(force: Bool) {
        let targetWidth = tableView.bounds.width
        guard targetWidth > 0 else { return }
        let targetHeight = ServerStatusHeaderView.preferredHeight(isDemoMode: container.settings.demoModeEnabled)
        if !force && abs(lastHeaderWidth - targetWidth) < 0.5 && abs(statusHeader.frame.height - targetHeight) < 0.5 {
            return
        }
        lastHeaderWidth = targetWidth
        statusHeader.frame = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        tableView.tableHeaderView = statusHeader
    }

    // MARK: - Actions

    @objc private func handleAddServer() {
        presentServerForm(editing: nil)
    }

    @objc private func handleEnableDemoMode() {
        Haptics.light()
        container.store.setDemoMode(true)
    }

    @objc private func handlePullToRefresh() {
        Haptics.light()
        container.store.reconnectAllServers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.refreshControl.endRefreshing()
        }
    }

    private func presentServerForm(editing config: ServerConfig?) {
        let formVC = ServerFormViewController(container: container, editingConfig: config)
        let nav = UINavigationController(rootViewController: formVC)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private func confirmDelete(server: ServerRuntimeState) {
        let alert = UIAlertController(
            title: "删除服务器",
            message: "确定要删除「\(server.config.name)」吗？关联的钥匙串密码也会一并移除。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            Haptics.warning()
            self?.container.store.deleteServer(id: server.id)
        })
        present(alert, animated: true)
    }
}

// MARK: - UITableViewDataSource & Delegate

extension ServerListViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        groupedData.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groupedData[section].servers.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        groupedData[section].group
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        let runtime = groupedData[indexPath.section].servers[indexPath.row]
        return ServerCompactCell.preferredHeight(for: runtime)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: ServerCompactCell.reuseIdentifier,
            for: indexPath
        ) as? ServerCompactCell else {
            return UITableViewCell()
        }
        let runtime = groupedData[indexPath.section].servers[indexPath.row]
        let settings = container.settings
        cell.configure(with: runtime, settings: settings)
        lastRenderStampByID[runtime.id] = RowRenderStamp(
            lastUpdated: runtime.lastUpdated,
            connectionState: runtime.connectionState,
            address: runtime.config.displayAddress,
            name: runtime.config.name,
            speedUnit: settings.speedUnit,
            includeVirtual: settings.showVirtualNetworkInterfaces
        )
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let runtime = groupedData[indexPath.section].servers[indexPath.row]
        let detailVC = ServerDetailViewController(runtime: runtime, container: container)
        detailVC.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(detailVC, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let runtime = groupedData[indexPath.section].servers[indexPath.row]
        let isDemo = container.settings.demoModeEnabled

        var actions: [UIContextualAction] = []

        if !isDemo {
            let deleteAction = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                self?.confirmDelete(server: runtime)
                done(true)
            }
            deleteAction.image = UIImage(systemName: "trash")
            actions.append(deleteAction)

            let editAction = UIContextualAction(style: .normal, title: "编辑") { [weak self] _, _, done in
                self?.presentServerForm(editing: runtime.config)
                done(true)
            }
            editAction.backgroundColor = .systemBlue
            editAction.image = UIImage(systemName: "pencil")
            actions.append(editAction)
        }

        let isConnectedOrConnecting = runtime.connectionState.isConnected || runtime.connectionState.isConnectingOrReconnecting
        let connTitle = isConnectedOrConnecting ? "重连" : "连接"
        let connAction = UIContextualAction(style: .normal, title: connTitle) { [weak self] _, _, done in
            Haptics.light()
            self?.container.store.reconnectServer(id: runtime.id)
            done(true)
        }
        connAction.backgroundColor = .systemTeal
        connAction.image = UIImage(systemName: "arrow.clockwise")
        actions.append(connAction)

        let config = UISwipeActionsConfiguration(actions: actions)
        config.performsFirstActionWithFullSwipe = false
        return config
    }
}
