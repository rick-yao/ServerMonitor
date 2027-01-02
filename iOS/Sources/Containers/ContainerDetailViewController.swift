import ServerMonitorCore
import UIKit

/// Pushed detail screen for one container on iOS:
/// Segment 0 = Full on-demand `inspect` metadata + live resources + quick actions (with stop/restart confirmation).
/// Segment 1 = Embedded virtualized real-time `ContainerLogViewController`.
final class ContainerDetailViewController: UIViewController {
    private let container: AppContainer
    private let serverId: UUID
    private let containerId: String
    private var fallbackEntry: ContainerEntry?

    private let segmentControl = UISegmentedControl(items: ["详细信息", "实时日志"])
    private let overviewScrollView = UIScrollView()
    private let overviewStack = UIStackView()
    private let refreshControl = UIRefreshControl()

    private let headerCard = MetricCardView(title: "容器状态", systemImage: "shippingbox.fill", accentColor: Theme.cpu)
    private let statusLineLabel = UILabel()
    private let metricsRowLabel = UILabel()
    private let actionsRow = UIStackView()
    private let startButton = UIButton(type: .system)
    private let restartButton = UIButton(type: .system)
    private let stopButton = UIButton(type: .system)
    private let actionSpinner = UIActivityIndicatorView(style: .medium)

    private let inspectStatusLabel = UILabel()
    private let basicCard = MetricCardView(title: "基本配置", systemImage: "info.circle.fill", accentColor: Theme.cpu)
    private let networkCard = MetricCardView(title: "网络与端口", systemImage: "network", accentColor: .systemCyan)
    private let mountsCard = MetricCardView(title: "存储挂载", systemImage: "externaldrive.fill", accentColor: Theme.disk)
    private let envCard = MetricCardView(title: "环境变量", systemImage: "list.bullet.rectangle", accentColor: Theme.swap)

    private lazy var logVC = ContainerLogViewController(
        container: container,
        serverId: serverId,
        containerId: containerId
    )
    private var isLogChildAttached = false
    private var isViewVisible = false
    private var inspectInfo: ContainerInspectInfo?
    private var inspectTask: Task<Void, Never>?
    private var revealedSecrets: Set<String> = []
    private var showAllEnvVars = false
    private var lastObservedRevision: UInt64 = .max
    private var lastObservedInFlight: ContainerAction?

    deinit {
        inspectTask?.cancel()
    }

    init(
        container: AppContainer,
        serverId: UUID,
        containerId: String,
        initialEntry: ContainerEntry?
    ) {
        self.container = container
        self.serverId = serverId
        self.containerId = containerId
        self.fallbackEntry = initialEntry
        super.init(nibName: nil, bundle: nil)
        self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.pageBackground
        title = fallbackEntry?.name ?? containerId
        navigationItem.largeTitleDisplayMode = .never

        setupLayout()
        startInspectLoad(forceRefresh: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        setNeedsUpdateProperties()
        if segmentControl.selectedSegmentIndex == 1 {
            logVC.startStreamingIfNeeded()
        } else if inspectInfo == nil {
            startInspectLoad(forceRefresh: false)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isViewVisible = false
        inspectTask?.cancel()
        inspectTask = nil
        logVC.stopAndClear()
    }

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }

        guard let server = container.store.servers.first(where: { $0.id == serverId }) else { return }
        let rev = server.containersRevision
        let inFlight = container.store.containerInFlightAction(serverId: serverId, containerId: containerId)
        _ = server.connectionState

        if rev != lastObservedRevision || inFlight != lastObservedInFlight {
            lastObservedRevision = rev
            lastObservedInFlight = inFlight
            if let live = server.latestContainers.containers.first(where: { $0.id == containerId }) {
                fallbackEntry = live
            }
            updateHeaderState(server: server, inFlight: inFlight)
        }
    }

    // MARK: - Layout

    private func setupLayout() {
        segmentControl.selectedSegmentIndex = 0
        segmentControl.translatesAutoresizingMaskIntoConstraints = false
        segmentControl.addTarget(self, action: #selector(handleSegmentChanged), for: .valueChanged)
        view.addSubview(segmentControl)

        overviewScrollView.translatesAutoresizingMaskIntoConstraints = false
        overviewScrollView.alwaysBounceVertical = true
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        overviewScrollView.refreshControl = refreshControl
        view.addSubview(overviewScrollView)

        overviewStack.axis = .vertical
        overviewStack.spacing = Theme.cardSpacing
        overviewStack.translatesAutoresizingMaskIntoConstraints = false
        overviewScrollView.addSubview(overviewStack)

        NSLayoutConstraint.activate([
            segmentControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            segmentControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.pagePadding),
            segmentControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.pagePadding),

            overviewScrollView.topAnchor.constraint(equalTo: segmentControl.bottomAnchor, constant: 10),
            overviewScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overviewScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overviewScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            overviewStack.topAnchor.constraint(equalTo: overviewScrollView.contentLayoutGuide.topAnchor, constant: 4),
            overviewStack.leadingAnchor.constraint(equalTo: overviewScrollView.frameLayoutGuide.leadingAnchor, constant: Theme.pagePadding),
            overviewStack.trailingAnchor.constraint(equalTo: overviewScrollView.frameLayoutGuide.trailingAnchor, constant: -Theme.pagePadding),
            overviewStack.bottomAnchor.constraint(equalTo: overviewScrollView.contentLayoutGuide.bottomAnchor, constant: -24)
        ])

        statusLineLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        statusLineLabel.textColor = .label
        statusLineLabel.numberOfLines = 0

        metricsRowLabel.font = Theme.monoFont(size: 12.5, weight: .medium)
        metricsRowLabel.textColor = .secondaryLabel
        metricsRowLabel.numberOfLines = 0

        configurePillButton(startButton, title: "启动", systemImage: "play.fill", tint: Theme.online, filled: true)
        configurePillButton(restartButton, title: "重启", systemImage: "arrow.clockwise", tint: Theme.cpu, filled: false)
        configurePillButton(stopButton, title: "停止", systemImage: "stop.fill", tint: Theme.danger, filled: false)

        startButton.addTarget(self, action: #selector(handleStartTap), for: .touchUpInside)
        restartButton.addTarget(self, action: #selector(handleRestartTap), for: .touchUpInside)
        stopButton.addTarget(self, action: #selector(handleStopTap), for: .touchUpInside)

        actionSpinner.hidesWhenStopped = true

        actionsRow.axis = .horizontal
        actionsRow.spacing = 10
        actionsRow.distribution = .fillEqually
        actionsRow.addArrangedSubview(startButton)
        actionsRow.addArrangedSubview(restartButton)
        actionsRow.addArrangedSubview(stopButton)

        headerCard.contentStack.addArrangedSubview(statusLineLabel)
        headerCard.contentStack.addArrangedSubview(metricsRowLabel)
        headerCard.contentStack.addArrangedSubview(actionsRow)
        headerCard.contentStack.addArrangedSubview(actionSpinner)

        inspectStatusLabel.font = .systemFont(ofSize: 13)
        inspectStatusLabel.textColor = .secondaryLabel
        inspectStatusLabel.textAlignment = .center
        inspectStatusLabel.numberOfLines = 0
        inspectStatusLabel.text = "正在拉取容器完整配置…"

        [headerCard, inspectStatusLabel, basicCard, networkCard, mountsCard, envCard].forEach {
            overviewStack.addArrangedSubview($0)
        }
        basicCard.isHidden = true
        networkCard.isHidden = true
        mountsCard.isHidden = true
        envCard.isHidden = true
    }

    private func configurePillButton(_ btn: UIButton, title: String, systemImage: String, tint: UIColor, filled: Bool) {
        var cfg = filled ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
        cfg.title = title
        cfg.image = UIImage(systemName: systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = tint
        cfg.baseForegroundColor = filled ? .white : tint
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .medium
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        btn.configuration = cfg
    }

    // MARK: - Header & Inspect Rendering

    private func updateHeaderState(server: ServerRuntimeState, inFlight: ContainerAction?) {
        let entry = fallbackEntry
        let state = entry?.state ?? inspectInfo?.state ?? .unknown
        let runtime = inspectInfo?.runtime
            ?? server.latestContainers.runtime
            ?? server.staticInfo?.containerRuntime
            ?? .docker

        title = entry?.name ?? inspectInfo?.name ?? containerId
        headerCard.setTitle("\(server.config.name) · \(runtime.displayName)")
        headerCard.setTrailingText(
            entry?.isUnhealthy == true ? "不健康" : state.label,
            color: Theme.colorForContainerState(state, isUnhealthy: entry?.isUnhealthy == true)
        )

        statusLineLabel.text = entry?.statusText.isEmpty == false ? entry?.statusText : state.label

        var metrics: [String] = []
        if let cpu = entry?.cpuPercent {
            metrics.append("CPU \(MetricFormatters.formatPercent(cpu, decimals: 1))")
        }
        if let mem = entry?.memoryUsedBytes {
            if let limit = entry?.memoryLimitBytes, limit > 0 {
                metrics.append("内存 \(MetricFormatters.formatBytes(mem)) / \(MetricFormatters.formatBytes(limit))")
            } else {
                metrics.append("内存 \(MetricFormatters.formatBytes(mem))")
            }
        }
        if let pid = inspectInfo?.pid {
            metrics.append("PID \(pid)")
        }
        if let restarts = inspectInfo?.restartCount {
            metrics.append("重启 \(restarts) 次")
        }
        metricsRowLabel.text = metrics.isEmpty ? "暂无实时资源统计" : metrics.joined(separator: "  ·  ")

        let connected = server.connectionState.isConnected
        if inFlight != nil {
            actionsRow.isHidden = true
            actionSpinner.startAnimating()
        } else {
            actionSpinner.stopAnimating()
            actionsRow.isHidden = false
            startButton.isHidden = state.isRunning
            restartButton.isHidden = !state.isRunning
            stopButton.isHidden = !state.isRunning
            startButton.isEnabled = connected
            restartButton.isEnabled = connected
            stopButton.isEnabled = connected
        }
    }

    private func startInspectLoad(forceRefresh: Bool) {
        if !forceRefresh, inspectInfo != nil { return }
        inspectTask?.cancel()
        inspectTask = Task { [weak self] in
            await self?.loadInspect(forceRefresh: forceRefresh)
        }
    }

    private func loadInspect(forceRefresh: Bool) async {
        if inspectInfo == nil {
            inspectStatusLabel.isHidden = false
            inspectStatusLabel.text = "正在拉取容器完整配置…"
            inspectStatusLabel.textColor = .secondaryLabel
        }
        do {
            let info = try await container.store.inspectContainer(
                containerId: containerId,
                on: serverId,
                forceRefresh: forceRefresh
            )
            guard !Task.isCancelled else { return }
            inspectInfo = info
            inspectStatusLabel.isHidden = true
            renderInspectCards(info)
            if let server = container.store.servers.first(where: { $0.id == serverId }) {
                updateHeaderState(
                    server: server,
                    inFlight: container.store.containerInFlightAction(serverId: serverId, containerId: containerId)
                )
            }
        } catch {
            if !Task.isCancelled && inspectInfo == nil {
                inspectStatusLabel.isHidden = false
                inspectStatusLabel.text = "获取详情失败：\(error.localizedDescription)"
                inspectStatusLabel.textColor = Theme.warning
            }
        }
        refreshControl.endRefreshing()
    }

    private func renderInspectCards(_ info: ContainerInspectInfo) {
        // Basic card
        clearStack(basicCard.contentStack)
        basicCard.isHidden = false
        addKeyValueRow(to: basicCard.contentStack, key: "容器 ID", value: info.shortId, copyValue: info.id)
        addKeyValueRow(to: basicCard.contentStack, key: "镜像", value: info.image, copyValue: info.image)
        addKeyValueRow(to: basicCard.contentStack, key: "重启策略", value: "\(info.restartPolicy)（已重启 \(info.restartCount) 次）")
        if !info.createdAt.isEmpty {
            addKeyValueRow(to: basicCard.contentStack, key: "创建时间", value: compactTime(info.createdAt))
        }
        if !info.startedAt.isEmpty {
            addKeyValueRow(to: basicCard.contentStack, key: "启动时间", value: compactTime(info.startedAt))
        }
        if !info.workingDir.isEmpty {
            addKeyValueRow(to: basicCard.contentStack, key: "工作目录", value: info.workingDir)
        }
        if let project = info.composeProject {
            addKeyValueRow(to: basicCard.contentStack, key: "Compose", value: [project, info.composeService].compactMap { $0 }.joined(separator: " / "))
        }
        addKeyValueRow(to: basicCard.contentStack, key: "启动命令", value: info.fullCommandLine, copyValue: info.fullCommandLine)

        // Network & Ports card
        clearStack(networkCard.contentStack)
        if !info.ports.isEmpty || !info.networks.isEmpty || !info.networkMode.isEmpty {
            networkCard.isHidden = false
            networkCard.setTrailingText(info.networkMode.isEmpty ? nil : info.networkMode)
            if !info.ports.isEmpty {
                addKeyValueRow(to: networkCard.contentStack, key: "端口映射", value: info.ports.map(\.displayString).joined(separator: "\n"))
            }
            for net in info.networks {
                let val = [net.ipAddress.isEmpty ? nil : "IP \(net.ipAddress)", net.gateway.isEmpty ? nil : "GW \(net.gateway)"]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                addKeyValueRow(to: networkCard.contentStack, key: net.name, value: val.isEmpty ? "--" : val, copyValue: net.ipAddress.isEmpty ? nil : net.ipAddress)
            }
        } else {
            networkCard.isHidden = true
        }

        // Mounts card
        clearStack(mountsCard.contentStack)
        if !info.mounts.isEmpty {
            mountsCard.isHidden = false
            mountsCard.setTrailingText("\(info.mounts.count) 项")
            for m in info.mounts {
                let badge = "[\(m.type.uppercased()) · \(m.readOnly ? "RO" : "RW")]"
                addKeyValueRow(to: mountsCard.contentStack, key: m.destination, value: "\(badge) \(m.source)")
            }
        } else {
            mountsCard.isHidden = true
        }

        // Environment variables card
        renderEnvironmentCard(info.environment)
    }

    private func renderEnvironmentCard(_ envVars: [ContainerEnvVar]) {
        clearStack(envCard.contentStack)
        guard !envVars.isEmpty else {
            envCard.isHidden = true
            return
        }
        envCard.isHidden = false
        envCard.setTrailingText("\(envVars.count) 项")

        let collapsedLimit = 12
        let visibleItems = (!showAllEnvVars && envVars.count > collapsedLimit)
            ? Array(envVars.prefix(collapsedLimit))
            : envVars

        for item in visibleItems {
            let hidden = item.isSensitive && !revealedSecrets.contains(item.key)
            let displayVal = hidden ? "••••••••••••（点按显示）" : item.value
            let row = makeInteractiveKeyValueRow(
                key: item.key,
                value: displayVal,
                isMuted: hidden
            ) { [weak self] in
                guard let self else { return }
                Haptics.light()
                if item.isSensitive {
                    if self.revealedSecrets.contains(item.key) {
                        self.revealedSecrets.remove(item.key)
                    } else {
                        self.revealedSecrets.insert(item.key)
                    }
                    self.renderEnvironmentCard(envVars)
                } else {
                    UIPasteboard.general.string = "\(item.key)=\(item.value)"
                    Haptics.success()
                }
            }
            envCard.contentStack.addArrangedSubview(row)
        }

        if envVars.count > collapsedLimit {
            let toggleBtn = UIButton(type: .system)
            var cfg = UIButton.Configuration.tinted()
            cfg.title = showAllEnvVars ? "收起环境变量" : "展开全部 \(envVars.count) 项环境变量"
            cfg.image = UIImage(systemName: showAllEnvVars ? "chevron.up" : "chevron.down")
            cfg.imagePadding = 5
            cfg.cornerStyle = .capsule
            cfg.buttonSize = .small
            toggleBtn.configuration = cfg
            toggleBtn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                Haptics.light()
                self.showAllEnvVars.toggle()
                self.renderEnvironmentCard(envVars)
            }, for: .touchUpInside)
            envCard.contentStack.addArrangedSubview(toggleBtn)
        }
    }

    private func clearStack(_ stack: UIStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func addKeyValueRow(to stack: UIStackView, key: String, value: String, copyValue: String? = nil) {
        let row = makeInteractiveKeyValueRow(key: key, value: value, isMuted: false) {
            guard let copyValue, !copyValue.isEmpty else { return }
            UIPasteboard.general.string = copyValue
            Haptics.success()
        }
        stack.addArrangedSubview(row)
    }

    private func makeInteractiveKeyValueRow(
        key: String,
        value: String,
        isMuted: Bool,
        onTap: @escaping () -> Void
    ) -> UIView {
        let button = ClosureTapView(onTap: onTap)
        button.backgroundColor = Theme.elevatedBackground
        button.layer.cornerRadius = 8
        button.layer.cornerCurve = .continuous

        let keyLbl = UILabel()
        keyLbl.text = key
        keyLbl.font = .systemFont(ofSize: 11.5, weight: .semibold)
        keyLbl.textColor = .secondaryLabel
        keyLbl.numberOfLines = 1

        let valLbl = UILabel()
        valLbl.text = value
        valLbl.font = Theme.codeFont(size: 12)
        valLbl.textColor = isMuted ? .tertiaryLabel : .label
        valLbl.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [keyLbl, valLbl])
        stack.axis = .vertical
        stack.spacing = 2
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: button.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -7),
            stack.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -10)
        ])
        return button
    }

    private func compactTime(_ raw: String) -> String {
        let clean = raw.replacingOccurrences(of: "T", with: " ")
        if let dot = clean.firstIndex(of: ".") {
            return String(clean[..<dot])
        }
        return clean.replacingOccurrences(of: "Z", with: "")
    }

    // MARK: - Actions & Segment Switching

    @objc private func handleSegmentChanged() {
        Haptics.light()
        let showLogs = (segmentControl.selectedSegmentIndex == 1)
        overviewScrollView.isHidden = showLogs

        if showLogs {
            inspectTask?.cancel()
            inspectTask = nil
            if !isLogChildAttached {
                isLogChildAttached = true
                addChild(logVC)
                logVC.view.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(logVC.view)
                NSLayoutConstraint.activate([
                    logVC.view.topAnchor.constraint(equalTo: segmentControl.bottomAnchor, constant: 10),
                    logVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    logVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    logVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
                ])
                logVC.didMove(toParent: self)
            }
            logVC.view.isHidden = false
            logVC.startStreamingIfNeeded()
        } else {
            logVC.view.isHidden = true
            logVC.stopAndClear()
            if inspectInfo == nil {
                startInspectLoad(forceRefresh: false)
            }
        }
    }

    @objc private func handlePullToRefresh() {
        startInspectLoad(forceRefresh: true)
    }

    @objc private func handleStartTap() {
        executeAction(.start)
    }

    @objc private func handleRestartTap() {
        confirmAndExecute(.restart)
    }

    @objc private func handleStopTap() {
        confirmAndExecute(.stop)
    }

    private func confirmAndExecute(_ action: ContainerAction) {
        let name = fallbackEntry?.name ?? inspectInfo?.name ?? containerId
        let serverName = container.store.servers.first(where: { $0.id == serverId })?.config.name ?? "服务器"
        let alert = UIAlertController(
            title: action.confirmationTitle(containerName: name),
            message: action.confirmationMessage(containerName: name, serverName: serverName),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(
            title: action.label,
            style: action.isDestructive ? .destructive : .default
        ) { [weak self] _ in
            self?.executeAction(action)
        })
        present(alert, animated: true)
    }

    private func executeAction(_ action: ContainerAction) {
        Haptics.light()
        Task {
            let result = await container.store.performContainerAction(action, containerId: containerId, on: serverId)
            switch result {
            case .success:
                Haptics.success()
                await loadInspect(forceRefresh: true)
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
}

private final class ClosureTapView: UIControl {
    private let onTap: () -> Void

    init(onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleTap() {
        onTap()
    }
}
