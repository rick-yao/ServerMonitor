import ServerMonitorCore
import UIKit

/// Extreme-performance virtualized real-time container log viewer for iOS.
/// - ZERO `UITableView.automaticDimension` (O(1) deterministic cached row heights using monospaced advance)
/// - ZERO `NSLayoutConstraint` inside log cells (100% manual frame layout)
/// - ZERO `NSMutableAttributedString` per-row allocations (dual `UILabel` with dirty checks)
/// - Incremental `insertRows` on append (no full-table `reloadData()` on live log ticks)
/// - Event-driven 100ms coalescing (ZERO idle polling timers) + bounded 1,500-line ring buffer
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

    private let coordinator = ContainerLogStreamCoordinator(capacity: 1_500, coalesceMilliseconds: 100)
    private var streamTask: Task<Void, Never>?
    private var pendingFlushTask: Task<Void, Never>?
    private nonisolated(unsafe) var bgObserver: NSObjectProtocol?

    private var visibleLines: [ContainerLogLine] = []
    private var rowHeights: [CGFloat] = []
    private var lastRenderedFirstID: UInt64?
    private var lastTableWidth: CGFloat = 0

    private var searchQuery: String = ""
    private var showTimestamps: Bool = true
    private var autoScroll: Bool = true
    private var tailLines: Int = 200
    private var isStreamingActive: Bool = false

    private static let codeFont = Theme.codeFont(size: 11)
    private static let charWidth: CGFloat = {
        max(6.0, ("M" as NSString).size(withAttributes: [.font: Theme.codeFont(size: 11)]).width)
    }()
    private static let lineHeight: CGFloat = ceil(Theme.codeFont(size: 11).lineHeight)
    private static let tsColumnWidth: CGFloat = 76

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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = tableView.bounds.width
        if w > 40 && abs(w - lastTableWidth) > 1.0 {
            lastTableWidth = w
            if !visibleLines.isEmpty {
                recomputeAllRowHeights(tableWidth: w)
                tableView.reloadData()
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
        visibleLines.removeAll(keepingCapacity: false)
        rowHeights.removeAll(keepingCapacity: false)
        lastRenderedFirstID = nil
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
        tableView.estimatedRowHeight = 20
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
                self?.visibleLines.removeAll(keepingCapacity: true)
                self?.rowHeights.removeAll(keepingCapacity: true)
                self?.lastRenderedFirstID = nil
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
            try? await Task.sleep(for: .milliseconds(105))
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

        let effectiveW = tableView.bounds.width > 40 ? tableView.bounds.width : max(280, view.bounds.width - Theme.pagePadding * 2)
        lastTableWidth = effectiveW

        let oldCount = visibleLines.count
        let newCount = nextVisible.count
        let newFirstID = nextVisible.first?.id

        let isPureAppend = oldCount > 0
            && newCount > oldCount
            && newFirstID == lastRenderedFirstID

        visibleLines = nextVisible
        lastRenderedFirstID = newFirstID

        if isPureAppend {
            rowHeights.reserveCapacity(newCount)
            var indexPaths: [IndexPath] = []
            indexPaths.reserveCapacity(newCount - oldCount)
            for idx in oldCount..<newCount {
                rowHeights.append(computeRowHeight(for: nextVisible[idx], tableWidth: effectiveW))
                indexPaths.append(IndexPath(row: idx, section: 0))
            }
            UIView.performWithoutAnimation {
                tableView.insertRows(at: indexPaths, with: .none)
            }
        } else {
            recomputeAllRowHeights(tableWidth: effectiveW)
            tableView.reloadData()
        }

        updateStatusHeader(
            text: "\(isStreamingActive ? "实时" : "已结束") · \(visibleLines.count) 行",
            color: isStreamingActive ? Theme.online : Theme.offline
        )
        if autoScroll && !visibleLines.isEmpty {
            let lastRow = IndexPath(row: visibleLines.count - 1, section: 0)
            tableView.scrollToRow(at: lastRow, at: .bottom, animated: false)
        }
    }

    private func recomputeAllRowHeights(tableWidth: CGFloat) {
        rowHeights.removeAll(keepingCapacity: true)
        rowHeights.reserveCapacity(visibleLines.count)
        for line in visibleLines {
            rowHeights.append(computeRowHeight(for: line, tableWidth: tableWidth))
        }
    }

    /// O(1)-style monospaced height estimation (zero CoreText `boundingRect`, zero Auto Layout solver).
    private func computeRowHeight(for line: ContainerLogLine, tableWidth: CGFloat) -> CGFloat {
        let showTS = showTimestamps && (line.shortTimestamp?.isEmpty == false)
        let msgWidth = max(80, tableWidth - 20 - (showTS ? Self.tsColumnWidth : 0))
        let charsPerLine = max(12, Int(floor(msgWidth / Self.charWidth)))

        // Approximate display width in monospace columns (non-ASCII/CJK counts as 2 columns)
        var cols = 0
        for scalar in line.message.unicodeScalars {
            cols &+= (scalar.value > 0x7F) ? 2 : 1
        }
        let wrappedLines = max(1, (cols + charsPerLine - 1) / charsPerLine)
        return ceil(CGFloat(wrappedLines) * Self.lineHeight) + 5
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
        let w = tableView.bounds.width > 40 ? tableView.bounds.width : max(280, view.bounds.width - Theme.pagePadding * 2)
        recomputeAllRowHeights(tableWidth: w)
        tableView.reloadData()
    }

    @objc private func handleClearLogs() {
        Haptics.light()
        Task {
            await coordinator.clear()
            visibleLines.removeAll(keepingCapacity: true)
            rowHeights.removeAll(keepingCapacity: true)
            lastRenderedFirstID = nil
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
            let next: [ContainerLogLine]
            if query.isEmpty {
                next = await coordinator.currentLines()
            } else {
                next = await coordinator.filteredLines(matching: query)
            }
            visibleLines = next
            lastRenderedFirstID = next.first?.id
            let w = tableView.bounds.width > 40 ? tableView.bounds.width : max(280, view.bounds.width - Theme.pagePadding * 2)
            recomputeAllRowHeights(tableWidth: w)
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

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row < rowHeights.count else { return 20 }
        return rowHeights[indexPath.row]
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

/// Pure manual-frame log cell: ZERO Auto Layout constraints, ZERO `NSAttributedString` allocations.
private final class LogLineCell: UITableViewCell {
    static let reuseID = "ContainerLogLineCell"

    private static let codeFont = Theme.codeFont(size: 11)
    private static let tsFont = Theme.monoFont(size: 10.5)
    private static let tsWidth: CGFloat = 72

    private let tsLabel = UILabel()
    private let msgLabel = UILabel()
    private var showingTS = false
    private var lastTS: String = ""
    private var lastMsg: String = ""
    private var lastLevel: ContainerLogLevel?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        tsLabel.font = Self.tsFont
        tsLabel.textColor = .tertiaryLabel
        tsLabel.lineBreakMode = .byClipping

        msgLabel.font = Self.codeFont
        msgLabel.numberOfLines = 0
        msgLabel.lineBreakMode = .byCharWrapping

        contentView.addSubview(tsLabel)
        contentView.addSubview(msgLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let h = contentView.bounds.height
        let padX: CGFloat = 10
        if showingTS {
            tsLabel.frame = CGRect(x: padX, y: 2, width: Self.tsWidth, height: 15)
            msgLabel.frame = CGRect(x: padX + Self.tsWidth + 4, y: 2, width: max(40, w - padX * 2 - Self.tsWidth - 4), height: max(15, h - 4))
        } else {
            msgLabel.frame = CGRect(x: padX, y: 2, width: max(40, w - padX * 2), height: max(15, h - 4))
        }
    }

    func configure(with line: ContainerLogLine, showTimestamps: Bool) {
        let hasTS = showTimestamps && (line.shortTimestamp?.isEmpty == false)
        if showingTS != hasTS {
            showingTS = hasTS
            tsLabel.isHidden = !hasTS
            setNeedsLayout()
        }
        if hasTS, let ts = line.shortTimestamp, lastTS != ts {
            lastTS = ts
            tsLabel.text = ts
        }
        if lastMsg != line.message {
            lastMsg = line.message
            msgLabel.text = line.message
        }
        if lastLevel != line.level {
            lastLevel = line.level
            switch line.level {
            case .error: msgLabel.textColor = Theme.danger
            case .warning: msgLabel.textColor = Theme.warning
            case .debug: msgLabel.textColor = .secondaryLabel
            case .normal: msgLabel.textColor = .label
            }
        }
    }
}
