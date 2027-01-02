import AppKit
import ServerMonitorCore
import SwiftUI

/// High-performance virtualized macOS log viewer backed by AppKit `NSTableView`.
/// Only instantiates visible row cells (~25 rows), guaranteeing 120Hz scrolling even with 3,000+ lines.
struct ContainerLogTableView: NSViewRepresentable {
    let lines: [ContainerLogLine]
    let showTimestamps: Bool
    let autoScroll: Bool
    let scrollToBottomToken: UInt64
    let onUserScrolledAway: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onUserScrolledAway: onUserScrolledAway)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor

        let tableView = NSTableView()
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.rowHeight = 19
        tableView.backgroundColor = NSColor.textBackgroundColor
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let column = NSTableColumn(identifier: Coordinator.columnID)
        column.resizingMask = .autoresizingMask
        column.minWidth = 400
        tableView.addTableColumn(column)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator

        let menu = NSMenu()
        let copySelected = NSMenuItem(title: "复制选中行", action: #selector(Coordinator.copySelectedRows(_:)), keyEquivalent: "c")
        copySelected.target = context.coordinator
        menu.addItem(copySelected)
        let copyAll = NSMenuItem(title: "复制当前全部日志", action: #selector(Coordinator.copyAllRows(_:)), keyEquivalent: "")
        copyAll.target = context.coordinator
        menu.addItem(copyAll)
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.attach(scrollView: scrollView, tableView: tableView)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.onUserScrolledAway = onUserScrolledAway
        context.coordinator.update(
            lines: lines,
            showTimestamps: showTimestamps,
            autoScroll: autoScroll,
            scrollToBottomToken: scrollToBottomToken
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static let columnID = NSUserInterfaceItemIdentifier("logLineColumn")
        static let cellID = NSUserInterfaceItemIdentifier("logLineCell")

        var onUserScrolledAway: () -> Void
        private weak var scrollView: NSScrollView?
        private weak var tableView: NSTableView?

        private var lines: [ContainerLogLine] = []
        private var showTimestamps: Bool = true
        private var lastRenderedFirstID: UInt64?
        private var lastRenderedLastID: UInt64?
        private var lastRenderedCount: Int = 0
        private var lastScrollToken: UInt64 = 0
        private var isProgrammaticScroll: Bool = false
        private var autoScrollEnabled: Bool = true
        private nonisolated(unsafe) var boundsObserver: NSObjectProtocol?

        private let codeFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        private let tsFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .regular)

        init(onUserScrolledAway: @escaping () -> Void) {
            self.onUserScrolledAway = onUserScrolledAway
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
        }

        func attach(scrollView: NSScrollView, tableView: NSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScrollBoundsDidChange()
                }
            }
        }

        func update(
            lines newLines: [ContainerLogLine],
            showTimestamps: Bool,
            autoScroll: Bool,
            scrollToBottomToken: UInt64
        ) {
            self.autoScrollEnabled = autoScroll
            let tsChanged = self.showTimestamps != showTimestamps
            self.showTimestamps = showTimestamps

            let firstID = newLines.first?.id
            let lastID = newLines.last?.id
            let dataChanged = (newLines.count != lastRenderedCount)
                || (firstID != lastRenderedFirstID)
                || (lastID != lastRenderedLastID)

            let forceScroll = scrollToBottomToken != lastScrollToken
            lastScrollToken = scrollToBottomToken

            if dataChanged || tsChanged {
                let isPureAppend = !tsChanged
                    && lastRenderedCount > 0
                    && newLines.count > lastRenderedCount
                    && firstID == lastRenderedFirstID

                let oldCount = lastRenderedCount
                self.lines = newLines
                self.lastRenderedCount = newLines.count
                self.lastRenderedFirstID = firstID
                self.lastRenderedLastID = lastID

                if isPureAppend, let tableView {
                    tableView.insertRows(
                        at: IndexSet(integersIn: oldCount..<newLines.count),
                        withAnimation: []
                    )
                } else {
                    tableView?.reloadData()
                }
            }

            if (autoScroll && dataChanged) || forceScroll {
                scrollToBottom()
            }
        }

        func teardown() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            lines.removeAll(keepingCapacity: false)
            tableView?.dataSource = nil
            tableView?.delegate = nil
        }

        private func scrollToBottom() {
            guard let tableView, !lines.isEmpty else { return }
            isProgrammaticScroll = true
            tableView.scrollRowToVisible(lines.count - 1)
            DispatchQueue.main.async { [weak self] in
                self?.isProgrammaticScroll = false
            }
        }

        private func handleScrollBoundsDidChange() {
            guard !isProgrammaticScroll, autoScrollEnabled, let scrollView, let docView = scrollView.documentView else {
                return
            }
            let visibleMaxY = scrollView.contentView.bounds.maxY
            let docHeight = docView.bounds.height
            // If user scrolled more than 44pt above the bottom, pause auto-scroll.
            if docHeight > scrollView.contentView.bounds.height + 24 && (docHeight - visibleMaxY) > 44 {
                autoScrollEnabled = false
                onUserScrolledAway()
            }
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            lines.count
        }

        // MARK: - NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < lines.count else { return nil }
            let line = lines[row]

            let cell: LogLineCellView
            if let reused = tableView.makeView(withIdentifier: Self.cellID, owner: self) as? LogLineCellView {
                cell = reused
            } else {
                cell = LogLineCellView(identifier: Self.cellID, codeFont: codeFont, tsFont: tsFont)
            }
            cell.configure(with: line, showTimestamps: showTimestamps)
            return cell
        }

        // MARK: - Copy Actions

        @objc func copySelectedRows(_ sender: Any?) {
            guard let tableView else { return }
            let selected = tableView.selectedRowIndexes
            let targetIndices = selected.isEmpty ? IndexSet(integersIn: 0..<lines.count) : selected
            let text = targetIndices.compactMap { idx -> String? in
                guard idx >= 0 && idx < lines.count else { return nil }
                return lines[idx].formattedLine(showTimestamps: showTimestamps)
            }.joined(separator: "\n")
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        @objc func copyAllRows(_ sender: Any?) {
            let text = lines.map { $0.formattedLine(showTimestamps: showTimestamps) }.joined(separator: "\n")
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// Reusable single-line AppKit cell with manual frame layout (zero Auto Layout solver overhead).
@MainActor
private final class LogLineCellView: NSTableCellView {
    private let tsField = NSTextField(labelWithString: "")
    private let msgField = NSTextField(labelWithString: "")
    private var showingTimestamp = false

    init(identifier: NSUserInterfaceItemIdentifier, codeFont: NSFont, tsFont: NSFont) {
        super.init(frame: .zero)
        self.identifier = identifier

        tsField.font = tsFont
        tsField.textColor = .tertiaryLabelColor
        tsField.lineBreakMode = .byClipping
        tsField.maximumNumberOfLines = 1

        msgField.font = codeFont
        msgField.textColor = .labelColor
        msgField.lineBreakMode = .byTruncatingTail
        msgField.maximumNumberOfLines = 1

        addSubview(tsField)
        addSubview(msgField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let padX: CGFloat = 10
        if showingTimestamp {
            let tsW: CGFloat = 86
            tsField.frame = NSRect(x: padX, y: 1, width: tsW, height: h - 2)
            msgField.frame = NSRect(x: padX + tsW + 6, y: 1, width: max(0, w - padX * 2 - tsW - 6), height: h - 2)
        } else {
            msgField.frame = NSRect(x: padX, y: 1, width: max(0, w - padX * 2), height: h - 2)
        }
    }

    func configure(with line: ContainerLogLine, showTimestamps: Bool) {
        let hasTS = showTimestamps && (line.shortTimestamp?.isEmpty == false)
        if showingTimestamp != hasTS {
            showingTimestamp = hasTS
            tsField.isHidden = !hasTS
            needsLayout = true
        }
        if hasTS, let ts = line.shortTimestamp {
            if tsField.stringValue != ts {
                tsField.stringValue = ts
            }
        }
        if msgField.stringValue != line.message {
            msgField.stringValue = line.message
        }
        switch line.level {
        case .error:
            msgField.textColor = .systemRed
        case .warning:
            msgField.textColor = .systemOrange
        case .debug:
            msgField.textColor = .secondaryLabelColor
        case .normal:
            msgField.textColor = .labelColor
        }
    }
}
