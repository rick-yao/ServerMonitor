import ServerMonitorCore
import UIKit

/// Server detail dashboard pushed from Tab 1.
/// Uses native iOS 27 `updateProperties()` Observation tracking, lazy segment loading,
/// and dirty-stamp gating so identical ticks do zero work.
final class ServerDetailViewController: UIViewController {
    private struct RenderStamp: Equatable {
        let segment: Int
        let lastUpdated: Date?
        let connectionState: ServerConnectionState
        let staticInfo: StaticSystemInfo?
        let configName: String
        let chartRange: ChartTimeRange
        let speedUnit: SpeedUnit
        let includeVirtual: Bool
        let showAllMounts: Bool
    }

    private let runtime: ServerRuntimeState
    private let container: AppContainer

    private let segmentContainer = UIView()
    private let segmentedControl = UISegmentedControl(items: ["概览监控", "进程与容器"])

    private lazy var overviewScrollView = UIScrollView()
    private lazy var overviewDashboardView = ServerOverviewDashboardView()

    private var procScrollView: UIScrollView?
    private var procContainersView: ServerProcessesContainersView?

    private var rangeBarButton: UIBarButtonItem!
    private var lastMenuChartRange: ChartTimeRange?
    private var lastRenderStamp: RenderStamp?
    private var isViewVisible = false

    init(runtime: ServerRuntimeState, container: AppContainer) {
        self.runtime = runtime
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.pageBackground
        navigationItem.largeTitleDisplayMode = .never
        title = runtime.config.name

        setupNavigationBar()
        setupSegmentedControl()
        setupOverviewScrollContainer()
        bindCallbacks()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        runtime.isVisibleInDetail = true
        setNeedsUpdateProperties()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
        runtime.isVisibleInDetail = false
    }

    // MARK: - Native iOS 26/27 Observation Update

    override func updateProperties() {
        super.updateProperties()
        guard isViewVisible else { return }

        let settings = container.settings
        let config = runtime.config
        let connectionState = runtime.connectionState
        let staticInfo = runtime.staticInfo
        let lastUpdated = runtime.lastUpdated
        let chartRange = settings.chartTimeRange
        let speedUnit = settings.speedUnit
        let includeVirtual = settings.showVirtualNetworkInterfaces
        let showAllMounts = settings.showAllDiskMounts
        let seg = segmentedControl.selectedSegmentIndex

        if title != config.name {
            title = config.name
        }
        refreshNavMenusIfNeeded(current: chartRange)

        let stamp = RenderStamp(
            segment: seg,
            lastUpdated: lastUpdated,
            connectionState: connectionState,
            staticInfo: staticInfo,
            configName: config.name,
            chartRange: chartRange,
            speedUnit: speedUnit,
            includeVirtual: includeVirtual,
            showAllMounts: showAllMounts
        )
        guard stamp != lastRenderStamp else { return }
        lastRenderStamp = stamp

        renderActiveSegment(
            segment: seg,
            config: config,
            connectionState: connectionState,
            staticInfo: staticInfo,
            snapshot: runtime.latestSnapshot,
            lastUpdated: lastUpdated,
            chartRange: chartRange,
            speedUnit: speedUnit,
            includeVirtual: includeVirtual,
            showAllMounts: showAllMounts
        )
    }

    // MARK: - Setup

    private func setupNavigationBar() {
        let current = container.settings.chartTimeRange
        lastMenuChartRange = current
        rangeBarButton = UIBarButtonItem(
            title: current.shortLabel,
            menu: makeTimeRangeMenu(current: current)
        )

        let moreButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: makeActionsMenu()
        )
        navigationItem.rightBarButtonItems = [moreButton, rangeBarButton]
    }

    private func makeTimeRangeMenu(current: ChartTimeRange) -> UIMenu {
        let actions = ChartTimeRange.allCases.map { range in
            UIAction(
                title: range.label,
                state: range == current ? .on : .off
            ) { [weak self] _ in
                Haptics.light()
                self?.container.settings.chartTimeRange = range
            }
        }
        return UIMenu(title: "图表时间窗口", children: actions)
    }

    private func makeActionsMenu() -> UIMenu {
        let isDemo = container.settings.demoModeEnabled
        var items: [UIMenuElement] = [
            UIAction(
                title: "重新连接",
                image: UIImage(systemName: "arrow.clockwise")
            ) { [weak self] _ in
                guard let self else { return }
                Haptics.light()
                self.container.store.reconnectServer(id: self.runtime.id)
            },
            UIAction(
                title: "断开连接",
                image: UIImage(systemName: "bolt.slash")
            ) { [weak self] _ in
                guard let self else { return }
                Haptics.light()
                self.container.store.disconnectServer(id: self.runtime.id)
            }
        ]

        if !isDemo {
            items.append(
                UIAction(
                    title: "编辑服务器",
                    image: UIImage(systemName: "pencil")
                ) { [weak self] _ in
                    guard let self else { return }
                    let formVC = ServerFormViewController(container: self.container, editingConfig: self.runtime.config)
                    let nav = UINavigationController(rootViewController: formVC)
                    nav.modalPresentationStyle = .pageSheet
                    self.present(nav, animated: true)
                }
            )
        }
        return UIMenu(children: items)
    }

    private func refreshNavMenusIfNeeded(current: ChartTimeRange) {
        guard current != lastMenuChartRange else { return }
        lastMenuChartRange = current
        rangeBarButton.title = current.shortLabel
        rangeBarButton.menu = makeTimeRangeMenu(current: current)
    }

    private func setupSegmentedControl() {
        segmentContainer.backgroundColor = Theme.pageBackground
        segmentContainer.translatesAutoresizingMaskIntoConstraints = false

        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.accessibilityIdentifier = "detail.segment"
        segmentedControl.addTarget(self, action: #selector(handleSegmentChanged), for: .valueChanged)
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        segmentContainer.addSubview(segmentedControl)

        view.addSubview(segmentContainer)
        NSLayoutConstraint.activate([
            segmentContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            segmentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            segmentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            segmentedControl.topAnchor.constraint(equalTo: segmentContainer.topAnchor, constant: 8),
            segmentedControl.bottomAnchor.constraint(equalTo: segmentContainer.bottomAnchor, constant: -8),
            segmentedControl.leadingAnchor.constraint(equalTo: segmentContainer.leadingAnchor, constant: 16),
            segmentedControl.trailingAnchor.constraint(equalTo: segmentContainer.trailingAnchor, constant: -16)
        ])
    }

    private func setupOverviewScrollContainer() {
        overviewScrollView.accessibilityIdentifier = "detail.overview.scroll"
        attachScrollView(overviewScrollView, contentView: overviewDashboardView)
    }

    private func ensureProcessContainerLoaded() {
        guard procScrollView == nil else { return }
        let scroll = UIScrollView()
        scroll.accessibilityIdentifier = "detail.proc.scroll"
        let content = ServerProcessesContainersView()
        attachScrollView(scroll, contentView: content)
        procScrollView = scroll
        procContainersView = content
    }

    private func attachScrollView(_ scrollView: UIScrollView, contentView: UIView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = Theme.pageBackground
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: segmentContainer.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    private func bindCallbacks() {
        overviewDashboardView.onReconnectTapped = { [weak self] in
            guard let self else { return }
            Haptics.light()
            self.container.store.reconnectServer(id: self.runtime.id)
        }
    }

    @objc private func handleSegmentChanged() {
        Haptics.light()
        let showOverview = segmentedControl.selectedSegmentIndex == 0
        if !showOverview {
            ensureProcessContainerLoaded()
        }
        overviewScrollView.isHidden = !showOverview
        procScrollView?.isHidden = showOverview
        setNeedsUpdateProperties()
    }

    private func renderActiveSegment(
        segment: Int,
        config: ServerConfig,
        connectionState: ServerConnectionState,
        staticInfo: StaticSystemInfo?,
        snapshot: MetricSnapshot?,
        lastUpdated: Date?,
        chartRange: ChartTimeRange,
        speedUnit: SpeedUnit,
        includeVirtual: Bool,
        showAllMounts: Bool
    ) {
        if segment == 0 {
            let points = runtime.history.suffix(
                for: chartRange,
                relativeTo: lastUpdated ?? Date()
            )
            overviewDashboardView.update(
                config: config,
                connectionState: connectionState,
                staticInfo: staticInfo,
                snapshot: snapshot,
                historyPoints: points,
                speedUnit: speedUnit,
                includeVirtualNetwork: includeVirtual,
                showAllDiskMounts: showAllMounts
            )
        } else {
            ensureProcessContainerLoaded()
            procContainersView?.update(snapshot: snapshot)
        }
    }
}
