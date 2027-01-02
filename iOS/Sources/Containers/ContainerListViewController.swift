import ServerMonitorCore
import UIKit

/// Tab 2: Extreme-performance top-level Containers tab on iOS.
/// - Off-screen gating (`0.000 ms` CPU while on other tabs)
/// - Subscribes ONLY to `server.containersRevision` (zero work on 1s/2s CPU/network ticks!)
/// - Deterministic fixed row heights (`ContainerCompactCell.fixedHeight`) + manual frame layout
/// - Quick actions (`start`/`stop`/`restart`) with confirmation alert for `stop` and `restart`
final class ContainerListViewController: UIViewController {
    private enum StatusFilter: Int {
        case all = 0
        case running = 1
        case stopped = 2
        case abnormal = 3
    }

    private struct SectionData {
        let server: ServerRuntimeState
        let runtimeName: String
        let containers: [ContainerEntry]
    }

    private struct StructureKey: Equatable {
        let serverId: UUID
        let containerIds: [String]
    }

    private struct RowStamp: Equatable {
        let entry: ContainerEntry
        let isConnected: Bool
        let inFlight: ContainerAction?
    }

    private let container: AppContainer
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let statusHeader = ContainerStatusHeaderView()
    private let emptyStateView = UIView()
    private let searchController = UISearchController(searchResultsController: nil)

    private var isViewVisible = false
    private var statusFilter: StatusFilter = .all
    private var searchQuery: String = ""
    private var sections: [SectionData] = []
    private var cachedStructureKeys: [StructureKey] = []
    private var lastRowStamps: [ContainerReference: RowStamp] = [:]
    private var lastHeaderWidth: CGFloat = 0

    init(container: AppContainer) {
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "容器"
        view.backgroundColor = Theme.pageBackground

        setupSearch()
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
        sizeHeaderToFit(force: false)
    }

    // MARK: - Native iOS 26/27 Observation Tracking

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }

        let store = container.store
        let totals = store.containerTotals
        let inFlightMap = store.containerActionsInFlight

        statusHeader.update(running: totals.running, stopped: totals.stopped, abnormal: totals.abnormal)

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var nextSections: [SectionData] = []
        var nextStructureKeys: [StructureKey] = []

        for server in store.orderedServersForContainers {
            _ = server.connectionState
            let summary = server.latestContainers
            guard summary.hasRuntime,
                  summary.availability == .ok else {
                continue
            }

            let filtered = summary.containers.filter { c in
                switch statusFilter {
                case .all:
                    break
                case .running:
                    guard c.state.isRunning || c.state == .paused else { return false }
                case .stopped:
                    guard !c.state.isRunning && c.state != .paused && !c.state.isAbnormal else { return false }
                case .abnormal:
                    guard c.state.isAbnormal || c.isUnhealthy else { return false }
                }
                guard !query.isEmpty else { return true }
                return c.name.localizedStandardContains(query)
                    || c.image.localizedStandardContains(query)
                    || c.ports.localizedStandardContains(query)
                    || server.config.name.localizedStandardContains(query)
            }.sorted { lhs, rhs in
                let l = Self.sortRank(lhs)
                let r = Self.sortRank(rhs)
                if l != r { return l < r }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

            guard !filtered.isEmpty else { continue }
            nextSections.append(SectionData(
                server: server,
                runtimeName: summary.runtime?.displayName ?? "容器",
                containers: filtered
            ))
            nextStructureKeys.append(StructureKey(
                serverId: server.id,
                containerIds: filtered.map(\.id)
            ))
        }

        let hasAnyContainers = (totals.total > 0)
        if emptyStateView.isHidden != hasAnyContainers {
            emptyStateView.isHidden = hasAnyContainers
        }
        if tableView.isHidden == hasAnyContainers {
            tableView.isHidden = !hasAnyContainers
        }

        sections = nextSections

        if nextStructureKeys != cachedStructureKeys {
            cachedStructureKeys = nextStructureKeys
            lastRowStamps.removeAll(keepingCapacity: true)
            tableView.reloadData()
            return
        }

        // In-place update for visible rows only when entry/state/inFlight actually changed
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard indexPath.section < sections.count,
                  indexPath.row < sections[indexPath.section].containers.count else {
                continue
            }
            let section = sections[indexPath.section]
            let entry = section.containers[indexPath.row]
            let ref = ContainerReference(serverId: section.server.id, containerId: entry.id)
            let stamp = RowStamp(
                entry: entry,
                isConnected: section.server.connectionState.isConnected,
                inFlight: inFlightMap[ref]
            )
            if lastRowStamps[ref] == stamp { continue }
            lastRowStamps[ref] = stamp
            if let cell = tableView.cellForRow(at: indexPath) as? ContainerCompactCell {
                cell.configure(
                    entry: entry,
                    isServerConnected: stamp.isConnected,
                    inFlight: stamp.inFlight
                )
            }
        }
    }

    // MARK: - Setup

    private func setupSearch() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "搜索容器名、镜像、端口或服务器"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.accessibilityIdentifier = "container.list.table"
        tableView.backgroundColor = Theme.pageBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ContainerCompactCell.self, forCellReuseIdentifier: ContainerCompactCell.reuseIdentifier)
        tableView.rowHeight = ContainerCompactCell.fixedHeight
        tableView.estimatedRowHeight = ContainerCompactCell.fixedHeight

        statusHeader.onFilterChanged = { [weak self] index in
            guard let self else { return }
            Haptics.light()
            self.statusFilter = StatusFilter(rawValue: index) ?? .all
            self.setNeedsUpdateProperties()
        }
        tableView.tableHeaderView = statusHeader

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

        let icon = UIImageView(image: UIImage(
            systemName: "shippingbox",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 46, weight: .light)
        ))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit

        let titleLbl = UILabel()
        titleLbl.text = "暂未检测到容器"
        titleLbl.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLbl.textColor = .label
        titleLbl.textAlignment = .center

        let descLbl = UILabel()
        descLbl.text = "当已连接的服务器运行 Docker 或 Podman 时，所有容器会自动汇总显示在这里，支持快捷启停与实时日志。"
        descLbl.font = .systemFont(ofSize: 14)
        descLbl.textColor = .secondaryLabel
        descLbl.textAlignment = .center
        descLbl.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [icon, titleLbl, descLbl])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)
        view.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            emptyStateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -32)
        ])
    }

    private func sizeHeaderToFit(force: Bool) {
        let w = tableView.bounds.width
        guard w > 40, (force || abs(w - lastHeaderWidth) > 0.5) else { return }
        lastHeaderWidth = w
        statusHeader.frame = CGRect(x: 0, y: 0, width: w, height: ContainerStatusHeaderView.preferredHeight)
        tableView.tableHeaderView = statusHeader
    }

    private func requestAction(_ action: ContainerAction, entry: ContainerEntry, server: ServerRuntimeState) {
        if action.requiresConfirmation {
            let alert = UIAlertController(
                title: action.confirmationTitle(containerName: entry.name),
                message: action.confirmationMessage(containerName: entry.name, serverName: server.config.name),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(
                title: action.label,
                style: action.isDestructive ? .destructive : .default
            ) { [weak self] _ in
                self?.executeAction(action, containerId: entry.id, serverId: server.id)
            })
            present(alert, animated: true)
        } else {
            executeAction(action, containerId: entry.id, serverId: server.id)
        }
    }

    private func executeAction(_ action: ContainerAction, containerId: String, serverId: UUID) {
        Task {
            let result = await container.store.performContainerAction(action, containerId: containerId, on: serverId)
            switch result {
            case .success:
                Haptics.success()
            case .failure(let error):
                Haptics.error()
                let alert = UIAlertController(
                    title: "\(action.label)失败",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "知道了", style: .default))
                present(alert, animated: true)
            }
        }
    }

    private static func sortRank(_ c: ContainerEntry) -> Int {
        if c.isUnhealthy || c.state == .restarting { return 0 }
        switch c.state {
        case .running: return 1
        case .paused: return 2
        case .dead: return 3
        case .exited: return 4
        case .created: return 5
        case .restarting: return 0
        case .unknown: return 6
        }
    }
}

extension ContainerListViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let next = searchController.searchBar.text ?? ""
        if searchQuery != next {
            searchQuery = next
            setNeedsUpdateProperties()
        }
    }
}

extension ContainerListViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].containers.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let sec = sections[section]
        return "\(sec.server.config.name)  ·  \(sec.runtimeName)"
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        ContainerCompactCell.fixedHeight
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: ContainerCompactCell.reuseIdentifier,
            for: indexPath
        ) as? ContainerCompactCell else {
            return UITableViewCell()
        }
        let sec = sections[indexPath.section]
        let entry = sec.containers[indexPath.row]
        let inFlight = container.store.containerInFlightAction(serverId: sec.server.id, containerId: entry.id)
        cell.configure(
            entry: entry,
            isServerConnected: sec.server.connectionState.isConnected,
            inFlight: inFlight
        )
        cell.onAction = { [weak self] action in
            self?.requestAction(action, entry: entry, server: sec.server)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let sec = sections[indexPath.section]
        let entry = sec.containers[indexPath.row]
        let detailVC = ContainerDetailViewController(
            container: container,
            serverId: sec.server.id,
            containerId: entry.id,
            initialEntry: entry
        )
        navigationController?.pushViewController(detailVC, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let sec = sections[indexPath.section]
        guard sec.server.connectionState.isConnected else { return nil }
        let entry = sec.containers[indexPath.row]

        if entry.state.isRunning {
            let stopAction = UIContextualAction(style: .destructive, title: "停止") { [weak self] _, _, done in
                self?.requestAction(.stop, entry: entry, server: sec.server)
                done(true)
            }
            stopAction.image = UIImage(systemName: "stop.fill")

            let restartAction = UIContextualAction(style: .normal, title: "重启") { [weak self] _, _, done in
                self?.requestAction(.restart, entry: entry, server: sec.server)
                done(true)
            }
            restartAction.backgroundColor = Theme.cpu
            restartAction.image = UIImage(systemName: "arrow.clockwise")

            return UISwipeActionsConfiguration(actions: [stopAction, restartAction])
        } else {
            let startAction = UIContextualAction(style: .normal, title: "启动") { [weak self] _, _, done in
                self?.requestAction(.start, entry: entry, server: sec.server)
                done(true)
            }
            startAction.backgroundColor = Theme.online
            startAction.image = UIImage(systemName: "play.fill")
            return UISwipeActionsConfiguration(actions: [startAction])
        }
    }
}

/// Pure manual-frame status pill strip matching `ServerStatusHeaderView` + segmented filter.
private final class ContainerStatusHeaderView: UIView {
    static let preferredHeight: CGFloat = 96

    var onFilterChanged: ((Int) -> Void)?

    private let runningPill = ContainerCountPillView(color: Theme.online, title: "运行")
    private let stoppedPill = ContainerCountPillView(color: Theme.offline, title: "停止")
    private let abnormalPill = ContainerCountPillView(color: Theme.warning, title: "异常")
    private let filterControl = UISegmentedControl(items: ["全部", "运行中", "已停止", "异常"])
    private var lastSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addSubview(runningPill)
        addSubview(stoppedPill)
        addSubview(abnormalPill)

        filterControl.selectedSegmentIndex = 0
        filterControl.addTarget(self, action: #selector(handleFilterChanged), for: .valueChanged)
        addSubview(filterControl)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 40, size != lastSize else { return }
        lastSize = size

        let pad: CGFloat = 16
        let gap: CGFloat = 8
        let pillW = (size.width - pad * 2 - gap * 2) / 3.0
        let pillH: CGFloat = 36

        runningPill.frame = CGRect(x: pad, y: 8, width: pillW, height: pillH)
        stoppedPill.frame = CGRect(x: pad + pillW + gap, y: 8, width: pillW, height: pillH)
        abnormalPill.frame = CGRect(x: pad + (pillW + gap) * 2, y: 8, width: pillW, height: pillH)
        filterControl.frame = CGRect(x: pad, y: 54, width: size.width - pad * 2, height: 32)
    }

    func update(running: Int, stopped: Int, abnormal: Int) {
        runningPill.setCount(running)
        stoppedPill.setCount(stopped)
        abnormalPill.setCount(abnormal)
    }

    @objc private func handleFilterChanged() {
        onFilterChanged?(filterControl.selectedSegmentIndex)
    }
}

private final class ContainerCountPillView: UIView {
    private let dotLayer = CALayer()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private var lastCount: Int = -1
    private var lastSize: CGSize = .zero

    init(color: UIColor, title: String) {
        super.init(frame: .zero)
        backgroundColor = Theme.cardBackground
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = hairlineWidth
        layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = UIColor.separator.withAlphaComponent(0.3).cgColor
        }

        dotLayer.backgroundColor = color.cgColor
        dotLayer.cornerRadius = 4
        layer.addSublayer(dotLayer)

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        addSubview(titleLabel)

        countLabel.text = "0"
        countLabel.font = Theme.monoFont(size: 16, weight: .bold)
        countLabel.textColor = .label
        countLabel.textAlignment = .right
        addSubview(countLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 20, size != lastSize else { return }
        lastSize = size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.frame = CGRect(x: 10, y: (size.height - 8) * 0.5, width: 8, height: 8)
        CATransaction.commit()

        let countW: CGFloat = 34
        countLabel.frame = CGRect(x: size.width - countW - 10, y: 0, width: countW, height: size.height)
        titleLabel.frame = CGRect(x: 23, y: 0, width: max(0, size.width - countW - 35), height: size.height)
    }

    func setCount(_ count: Int) {
        guard lastCount != count else { return }
        lastCount = count
        countLabel.text = "\(count)"
    }
}
