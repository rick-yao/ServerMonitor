import ServerMonitorCore
import UIKit

/// High-performance virtualized real-time container log viewer for iOS.
/// Uses `UITableView` cell reuse + 60ms coalesced 3,000-line background `ContainerLogStreamCoordinator`.
final class ContainerLogViewController: UIViewController {
    private let container: AppContainer
    private let serverId: UUID
    private let containerId: String

    private let toolbarView = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let tailButton = UIButton(type: .system)
    private let tsButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private let searchField = UITextField()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let jumpToBottomButton = UIButton(type: .system)

    private let coordinator = ContainerLogStreamCoordinator(capacity: 3_000, coalesceMilliseconds: 65)
    private var streamTask: Task<Void, Never>?
    private var pendingFlushTask: Task<Void, Never>?
    private nonisolated(unsafe) var bgObserver: NSObjectProtocol?

    private var allLines: [ContainerLogLine] = []
    private var visibleLines: [ContainerLogLine] = []
    private var searchQuery: String = ""
    private var showTimestamps: Bool = true
    private var autoScroll: Bool = true
    private var tailLines: Int = 200
    private var isStreamingActive: Bool = false

    init(container: AppContainer, serverId: UUID, containerId: String) {
        self.container = container
        self.serverId = serverId
        self.containerId = containerId
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        streamTask?.cancel()
        pendingFlushTask?.cancel()
        if let bgObserver {
            NotificationCenter.default.removeObserver(bgObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.pageBackground
        setupUI()

        bgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stopStreaming()
            }
        }
    }

    func startStreamingIfNeeded() {
        guard streamTask == nil else { return }
        startStreaming()
    }

    func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        isStreamingActive = false
        updateStatusHeader(text: "已暂停", color: Theme.offline)
    }

    /// Stops live streaming AND immediately frees buffered log rows when hidden.
    func stopAndClear() {
        stopStreaming()
        allLines.removeAll(keepingCapacity: false)
        visibleLines.removeAll(keepingCapacity: false)
        tableView.reloadData()
        let coord = coordinator
        Task { await coord.clear() }
    }

    // MARK: - UI Setup

    private func setupUI() {
        toolbarView.applyCardChrome()
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbarView)

        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = Theme.offline
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = Theme.monoFont(size: 11.5, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "准备连接…"

        var tailCfg = UIButton.Configuration.tinted()
        tailCfg.title = "Tail 200"
        tailCfg.cornerStyle = .capsule
        tailCfg.buttonSize = .mini
        tailCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        tailButton.configuration = tailCfg
        tailButton.showsMenuAsPrimaryAction = true
        tailButton.menu = makeTailMenu()

        configureToolbarIconButton(tsButton, symbol: "clock.fill", tint: Theme.cpu, active: true, label: "切换时间戳")
        tsButton.addTarget(self, action: #selector(handleToggleTimestamps), for: .touchUpInside)

        configureToolbarIconButton(clearButton, symbol: "trash", tint: .secondaryLabel, active: false, label: "清空日志")
        clearButton.addTarget(self, action: #selector(handleClearLogs), for: .touchUpInside)

        configureToolbarIconButton(copyButton, symbol: "doc.on.doc", tint: .secondaryLabel, active: false, label: "复制日志")
        copyButton.addTarget(self, action: #selector(handleCopyLogs), for: .touchUpInside)

        let topRow = UIStackView(arrangedSubviews: [
            statusDot, statusLabel, UIView(), tailButton, tsButton, clearButton, copyButton
        ])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 7
        topRow.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholder = "过滤日志关键字…"
        searchField.font = .systemFont(ofSize: 13)
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.backgroundColor = Theme.elevatedBackground
        searchField.layer.cornerRadius = 16
        searchField.layer.cornerCurve = .continuous
        searchField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        searchField.leftViewMode = .always
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.addTarget(self, action: #selector(handleSearchChanged), for: .editingChanged)
        searchField.addTarget(self, action: #selector(handleSearchReturn), for: .editingDidEndOnExit)

        toolbarView.addSubview(topRow)
        toolbarView.addSubview(searchField)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.applyCardChrome()
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(LogLineCell.self, forCellReuseIdentifier: LogLineCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 22
        tableView.keyboardDismissMode = .onDrag
        view.addSubview(tableView)

        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "回到底部"
        btnCfg.image = UIImage(systemName: "arrow.down")
        btnCfg.imagePadding = 5
        btnCfg.cornerStyle = .capsule
        btnCfg.buttonSize = .small
        jumpToBottomButton.configuration = btnCfg
        jumpToBottomButton.translatesAutoresizingMaskIntoConstraints = false
        jumpToBottomButton.isHidden = true
        jumpToBottomButton.addTarget(self, action: #selector(handleJumpToBottom), for: .touchUpInside)
        view.addSubview(jumpToBottomButton)

        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            toolbarView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.pagePadding),
            toolbarView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.pagePadding),

            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),

            topRow.topAnchor.constraint(equalTo: toolbarView.topAnchor, constant: 10),
            topRow.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 12),
            topRow.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -12),

            searchField.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -12),
            searchField.heightAnchor.constraint(equalToConstant: 32),
            searchField.bottomAnchor.constraint(equalTo: toolbarView.bottomAnchor, constant: -10),

            tableView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.pagePadding),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.pagePadding),
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            jumpToBottomButton.trailingAnchor.constraint(equalTo: tableView.trailingAnchor, constant: -12),
            jumpToBottomButton.bottomAnchor.constraint(equalTo: tableView.bottomAnchor, constant: -12)
        ])
    }

    private func configureToolbarIconButton(
        _ button: UIButton,
        symbol: String,
        tint: UIColor,
        active: Bool,
        label: String
    ) {
        var cfg = active ? UIButton.Configuration.tinted() : UIButton.Configuration.gray()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.cornerStyle = .capsule
        cfg.baseForegroundColor = tint
        if active {
            cfg.baseBackgroundColor = tint
        }
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        button.configuration = cfg
        button.accessibilityLabel = label
    }

    private func makeTailMenu() -> UIMenu {
        let items = [100, 200, 500, 1000].map { count in
            UIAction(
                title: "最近 \(count) 行",
                state: count == tailLines ? .on : .off
            ) { [weak self] _ in
                guard let self, self.tailLines != count else { return }
                Haptics.light()
                self.tailLines = count
                var cfg = self.tailButton.configuration
                cfg?.title = "Tail \(count)"
                self.tailButton.configuration = cfg
                self.tailButton.menu = self.makeTailMenu()
                self.startStreaming()
            }
        }
        return UIMenu(title: "初始日志行数", children: items)
    }

    // MARK: - Streaming Engine

    private func startStreaming() {
        streamTask?.cancel()
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        isStreamingActive = true
        updateStatusHeader(text: "连接日志流…", color: Theme.warning)

        let store = container.store
        let targetServer = serverId
        let targetContainer = containerId
        let tail = tailLines
        let coord = coordinator

        streamTask = Task { [weak self] in
            await coord.clear()
            await MainActor.run {
                self?.allLines = []
                self?.visibleLines = []
                self?.tableView.reloadData()
            }

            do {
                let stream = try await store.streamContainerLogs(
                    containerId: targetContainer,
                    on: targetServer,
                    tailLines: tail,
                    timestamps: true
                )
                await MainActor.run {
                    self?.updateStatusHeader(text: "实时推送中 · 0 行", color: Theme.online)
                }
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    if let batch = await coord.ingest(chunk) {
                        await MainActor.run {
                            self?.pendingFlushTask?.cancel()
                            self?.pendingFlushTask = nil
                        }
                        await self?.applyBatch(batch)
                    } else {
                        await MainActor.run {
                            self?.scheduleEventDrivenFlush()
                        }
                    }
                }
                if !Task.isCancelled, let finalBatch = await coord.finish() {
                    await self?.applyBatch(finalBatch)
                }
                if !Task.isCancelled {
                    await MainActor.run {
                        self?.isStreamingActive = false
                        self?.updateStatusHeader(text: "日志流已结束", color: Theme.offline)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    await MainActor.run {
                        self?.isStreamingActive = false
                        self?.updateStatusHeader(text: "错误: \(error.localizedDescription)", color: Theme.danger)
                    }
                }
            }
        }
    }

    private func scheduleEventDrivenFlush() {
        guard pendingFlushTask == nil else { return }
        let coord = coordinator
        pendingFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard let self else { return }
            self.pendingFlushTask = nil
            guard !Task.isCancelled else { return }
            if let batch = await coord.flushPendingIfNeeded() {
                await self.applyBatch(batch)
            }
        }
    }

    private func applyBatch(_ batch: ContainerLogBatch) async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextVisible: [ContainerLogLine]
        if query.isEmpty {
            nextVisible = batch.lines
        } else {
            nextVisible = await coordinator.filteredLines(matching: query)
        }
        allLines = batch.lines
        visibleLines = nextVisible
        tableView.reloadData()
        updateStatusHeader(
            text: "\(isStreamingActive ? "实时" : "已结束") · \(visibleLines.count) 行",
            color: isStreamingActive ? Theme.online : Theme.offline
        )
        if autoScroll && !visibleLines.isEmpty {
            let lastRow = IndexPath(row: visibleLines.count - 1, section: 0)
            tableView.scrollToRow(at: lastRow, at: .bottom, animated: false)
        }
    }

    private func updateStatusHeader(text: String, color: UIColor) {
        statusDot.backgroundColor = color
        if statusLabel.text != text {
            statusLabel.text = text
        }
    }

    // MARK: - Actions

    @objc private func handleToggleTimestamps() {
        Haptics.light()
        showTimestamps.toggle()
        configureToolbarIconButton(
            tsButton,
            symbol: showTimestamps ? "clock.fill" : "clock",
            tint: showTimestamps ? Theme.cpu : .secondaryLabel,
            active: showTimestamps,
            label: "切换时间戳"
        )
        tableView.reloadData()
    }

    @objc private func handleClearLogs() {
        Haptics.light()
        Task {
            await coordinator.clear()
            allLines = []
            visibleLines = []
            tableView.reloadData()
            updateStatusHeader(text: "实时 · 0 行", color: isStreamingActive ? Theme.online : Theme.offline)
        }
    }

    @objc private func handleCopyLogs() {
        let text = visibleLines.map { $0.formattedLine(showTimestamps: showTimestamps) }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        Haptics.success()
    }

    @objc private func handleSearchChanged() {
        searchQuery = searchField.text ?? ""
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if query.isEmpty {
                visibleLines = allLines
            } else {
                visibleLines = await coordinator.filteredLines(matching: query)
            }
            tableView.reloadData()
            updateStatusHeader(
                text: "\(isStreamingActive ? "实时" : "已结束") · \(visibleLines.count) 行",
                color: isStreamingActive ? Theme.online : Theme.offline
            )
        }
    }

    @objc private func handleSearchReturn() {
        searchField.resignFirstResponder()
    }

    @objc private func handleJumpToBottom() {
        Haptics.light()
        autoScroll = true
        jumpToBottomButton.isHidden = true
        guard !visibleLines.isEmpty else { return }
        tableView.scrollToRow(at: IndexPath(row: visibleLines.count - 1, section: 0), at: .bottom, animated: true)
    }
}

extension ContainerLogViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleLines.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: LogLineCell.reuseID, for: indexPath) as? LogLineCell else {
            return UITableViewCell()
        }
        cell.configure(with: visibleLines[indexPath.row], showTimestamps: showTimestamps)
        return cell
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if autoScroll {
            autoScroll = false
            jumpToBottomButton.isHidden = visibleLines.isEmpty
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        checkIfScrolledToBottom(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            checkIfScrolledToBottom(scrollView)
        }
    }

    private func checkIfScrolledToBottom(_ scrollView: UIScrollView) {
        let bottomGap = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        if bottomGap < 36 {
            autoScroll = true
            jumpToBottomButton.isHidden = true
        }
    }
}

private final class LogLineCell: UITableViewCell {
    static let reuseID = "ContainerLogLineCell"
    private let textViewLabel = UILabel()

    private static let codeFont = Theme.codeFont(size: 11)
    private static let tsAttrs: [NSAttributedString.Key: Any] = [
        .font: Theme.monoFont(size: 10.5),
        .foregroundColor: UIColor.tertiaryLabel
    ]

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        textViewLabel.font = Self.codeFont
        textViewLabel.numberOfLines = 0
        textViewLabel.lineBreakMode = .byCharWrapping
        textViewLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(textViewLabel)

        NSLayoutConstraint.activate([
            textViewLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            textViewLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            textViewLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            textViewLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with line: ContainerLogLine, showTimestamps: Bool) {
        let msgColor: UIColor
        switch line.level {
        case .error: msgColor = Theme.danger
        case .warning: msgColor = Theme.warning
        case .debug: msgColor = .secondaryLabel
        case .normal: msgColor = .label
        }

        if showTimestamps, let ts = line.shortTimestamp, !ts.isEmpty {
            let attr = NSMutableAttributedString(string: "\(ts)  ", attributes: Self.tsAttrs)
            attr.append(NSAttributedString(string: line.message, attributes: [
                .font: Self.codeFont,
                .foregroundColor: msgColor
            ]))
            textViewLabel.attributedText = attr
        } else {
            textViewLabel.attributedText = nil
            textViewLabel.text = line.message
            textViewLabel.textColor = msgColor
        }
    }
}
