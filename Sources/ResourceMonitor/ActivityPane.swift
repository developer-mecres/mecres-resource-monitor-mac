// The Activity screen: a tab each for Disk, Memory, CPU and Network. On top
// a graph of what each app took, below it that tab's alerts, newest first,
// and the picked alert's details. Clicking a notification opens it on that alert.
// Network has no alerts: a short text stands there, and the graph is taller.
//
// The suggestion's button stands under the details, outside their scroll
// view, so it is visible at every window size.

import AppKit
import MonitorCore

/// One of the tabs: plain text with a purple line under the chosen one.
@MainActor
final class TabButton: NSButton {
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? 1 : 0)
            needsDisplay = true
        }
    }

    init(_ metric: ChartMetric) {
        super.init(frame: .zero)
        title = metric.label
        tag = metric.rawValue
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(0)
        let wide = LineText.width(title, NSFont.systemFont(ofSize: 15, weight: .semibold))
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 32), widthAnchor.constraint(equalToConstant: wide + 20)])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: isChosen ? .semibold : .regular),
            .foregroundColor: isChosen ? Mock.text : Mock.muted,
        ]
        let s = title as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
        if isChosen {
            Mock.accent.setFill()
            NSRect(x: 0, y: isFlipped ? bounds.maxY - 3 : bounds.minY, width: bounds.width, height: 3).fill()
        }
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 4), xRadius: 5, yRadius: 5).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
}

/// An alert in the list: when, what, who was behind it and how much.
@MainActor
final class AlertCell: NSView {
    var entry: Entry? {
        didSet {
            if let e = entry {
                let parts = [GraphView.text(e.at, GraphView.dayAndClock), AlertText.title(e.kind, e.title), ActivityLog.reason(e)]
                setAccessibilityLabel(parts.filter { !$0.isEmpty }.joined(separator: ", "))
            }
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let e = entry else { return }
        let small = NSFont.systemFont(ofSize: 11), strong = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let r = bounds.insetBy(dx: 6, dy: 0)
        // Right to left: the time on the right, the amount on the left.
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func mx(_ b: NSRect) -> NSRect { rtl ? NSRect(x: r.minX + r.maxX - b.maxX, y: b.minY, width: b.width, height: b.height) : b }
        let lead: NSTextAlignment = rtl ? .right : .left
        let first = NSRect(x: r.minX, y: r.minY + 6, width: r.width, height: 18)
        let when = GraphView.text(e.at, GraphView.dayAndClock)
        let tw = max(LineText.width(when, small), 84)
        LineText.draw(when, small, Mock.muted, in: mx(NSRect(x: r.minX, y: first.minY, width: tw, height: 18)), lead)
        let amount = ActivityLog.amount(e) ?? ""
        let aw = LineText.width(amount, strong)
        LineText.draw(amount, strong, Mock.text, in: first, rtl ? .left : .right)
        let x = r.minX + tw + 10
        LineText.draw(ActivityLog.shortTitle(e), strong, Mock.text,
                      in: mx(NSRect(x: x, y: first.minY, width: r.maxX - x - aw - 8, height: 18)), lead)
        LineText.draw(ActivityLog.reason(e), small, Mock.muted, in: mx(NSRect(x: x, y: first.maxY + 1, width: r.maxX - x, height: 16)), lead)
    }
}

/// The picked alert's row is lilac, as the picked screen on the left.
@MainActor
final class AlertRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        Mock.selected.setFill()
        bounds.fill()
    }
}

@MainActor
final class ActivityPane: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()
    /// The drive drop-down, which the window puts beside the screen's title.
    let titleView = NSStackView()
    /// A suggestion's button was pressed.
    var onAction: ((SuggestionAction) -> Void)?
    var hasFullDiskAccess: () -> Bool = { false }
    /// Works out the graph for a tab, a range and a drive (nil: any drive).
    var graph: ((ChartMetric, ChartRange, String?) -> ActivityGraph)?
    /// The user went to another tab.
    var tabViewed: ((ChartMetric) -> Void)?

    private let tabs: [TabButton]
    private let ranges = NSSegmentedControl()
    private let drivePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let graphView = GraphView()
    private let table = NSTableView()
    private let listScroll = NSScrollView()
    private var withList: [NSLayoutConstraint] = []
    private var withoutList: [NSLayoutConstraint] = []
    private let details = NSTextView()
    private let detailsScroll = NSScrollView()
    private let button = PrimaryButton("")
    private var tipAction: SuggestionAction?
    private var withButton: NSLayoutConstraint?
    private var withoutButton: NSLayoutConstraint?
    private(set) var tab = ChartMetric.disk
    private var drives: [String] = []
    private var shown: [Entry] = []
    private var all: [Entry] = []

    override init() {
        tabs = ChartMetric.allCases.map { TabButton($0) }
        super.init()
        for t in tabs {
            t.target = self
            t.action = #selector(tabPressed(_:))
            t.isChosen = t.tag == tab.rawValue
        }
        let tabRow = NSStackView(views: tabs)
        tabRow.orientation = .horizontal
        tabRow.spacing = 4
        tabRow.translatesAutoresizingMaskIntoConstraints = false
        ranges.segmentCount = ChartRange.allCases.count
        for r in ChartRange.allCases { ranges.setLabel(r.label, forSegment: r.rawValue) }
        ranges.selectedSegment = 0
        ranges.target = self
        ranges.action = #selector(rangeChanged)
        ranges.setAccessibilityLabel(L("Time shown"))
        ranges.translatesAutoresizingMaskIntoConstraints = false
        drivePopup.target = self
        drivePopup.action = #selector(driveChanged)
        drivePopup.isHidden = true
        drivePopup.setAccessibilityLabel(L("Drive"))
        titleView.addArrangedSubview(drivePopup)
        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("alert"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.rowHeight = 48
        table.style = .plain
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(L("Alerts"))
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .lineBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        // The details on a card of their own, with the button at its bottom.
        let side = NSView()
        side.wantsLayer = true
        side.layer?.backgroundColor = Mock.panel.cgColor
        side.layer?.borderColor = Mock.cardBorder.cgColor
        side.layer?.borderWidth = 1
        side.layer?.cornerRadius = 8
        side.translatesAutoresizingMaskIntoConstraints = false
        details.isEditable = false
        details.isSelectable = true
        details.drawsBackground = false
        details.textContainerInset = NSSize(width: 6, height: 4)
        details.autoresizingMask = [.width]
        details.isVerticallyResizable = true
        detailsScroll.documentView = details
        detailsScroll.hasVerticalScroller = true
        detailsScroll.drawsBackground = false
        detailsScroll.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(buttonPressed)
        side.addSubview(detailsScroll)
        side.addSubview(button)

        for v in [rule, tabRow, ranges, graphView, listScroll, side] as [NSView] { view.addSubview(v) }
        // The graph gets a bit less than half; the list and details the rest.
        // Without a list, the text under the graph needs only a strip.
        let graphHeight = graphView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.43)
        let tall = graphView.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -44 - 12 - 150)
        for c in [graphHeight, tall] { c.priority = .defaultHigh }
        withList = [
            graphHeight,
            graphView.heightAnchor.constraint(lessThanOrEqualToConstant: 320),
            side.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 12),
        ]
        withoutList = [
            tall,
            graphView.heightAnchor.constraint(lessThanOrEqualToConstant: 480),
            side.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        ]
        NSLayoutConstraint.activate([
            tabRow.topAnchor.constraint(equalTo: view.topAnchor),
            tabRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rule.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            ranges.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ranges.centerYAnchor.constraint(equalTo: tabRow.centerYAnchor, constant: -2),
            ranges.leadingAnchor.constraint(greaterThanOrEqualTo: tabRow.trailingAnchor, constant: 8),
            graphView.topAnchor.constraint(equalTo: tabRow.bottomAnchor, constant: 12),
            graphView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            graphView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            graphView.heightAnchor.constraint(greaterThanOrEqualToConstant: 170),
            listScroll.topAnchor.constraint(equalTo: graphView.bottomAnchor, constant: 12),
            listScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            listScroll.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.56),
            side.topAnchor.constraint(equalTo: listScroll.topAnchor),
            side.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            side.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            detailsScroll.topAnchor.constraint(equalTo: side.topAnchor, constant: 8),
            detailsScroll.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 8),
            detailsScroll.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -4),
            button.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 12),
            button.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -12),
            button.bottomAnchor.constraint(equalTo: side.bottomAnchor, constant: -12),
        ])
        withButton = detailsScroll.bottomAnchor.constraint(equalTo: button.topAnchor, constant: -6)
        withoutButton = detailsScroll.bottomAnchor.constraint(equalTo: side.bottomAnchor, constant: -8)
        setTip(nil)
        syncList()
    }

    /// The list shows on every tab that has alerts: Network only when an old
    /// version left some.
    private func syncList() {
        let list = tab != .network || !shown.isEmpty
        listScroll.isHidden = !list
        // One goes off before the other goes on, so they never conflict.
        NSLayoutConstraint.deactivate(list ? withoutList : withList)
        NSLayoutConstraint.activate(list ? withList : withoutList)
    }

    /// The picked drive's name; nil is "All drives".
    private var driveKey: String? {
        guard tab == .disk, !drivePopup.isHidden else { return nil }
        let i = drivePopup.indexOfSelectedItem
        return i > 0 && i - 1 < drives.count ? drives[i - 1] : nil
    }

    private var picked: Entry? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    /// For the self-test: as if the user pressed a tab.
    func open(_ m: ChartMetric) {
        choose(m)
        show(all)
    }

    /// Refill, keeping the selection by alert id rather than row number, so
    /// a new alert arriving doesn't move the selection to another alert.
    /// `select` goes to the tab that alert is on.
    func show(_ entries: [Entry], select: UInt64? = nil) {
        let before = picked?.id
        all = entries
        let wanted = select.flatMap { id in entries.first { $0.id == id } }
        if let e = wanted, let m = ChartMetric.of(e.kind) { choose(m) }
        syncDrives()
        if let e = wanted, let d = driveKey, ActivityLog.drive(of: e) != d { drivePopup.selectItem(at: 0) }
        shown = ActivityLog.filter(entries, tab.filter, drive: driveKey)
        syncList()
        table.reloadData()
        // The newest is picked at first, so there is always something to do.
        let keep = wanted?.id ?? before
        if let row = shown.firstIndex(where: { $0.id == keep }) ?? (shown.isEmpty ? nil : 0) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        updateDetails()
        refreshGraph()
    }

    /// Works the graph out again. Only while this screen shows.
    func refreshGraph() {
        guard view.window != nil, let graph else { return }
        graphView.graph = graph(tab, ChartRange(rawValue: ranges.selectedSegment) ?? .hour, driveKey)
    }

    private func choose(_ m: ChartMetric) {
        tab = m
        for t in tabs { t.isChosen = t.tag == m.rawValue }
    }

    /// The drive drop-down: only on Disk, and only with two drives or more.
    private func syncDrives() {
        let now = ActivityLog.drives(all)
        if now != drives {
            let was = driveKey
            drives = now
            drivePopup.removeAllItems()
            drivePopup.addItems(withTitles: [L("All drives")] + now)
            drivePopup.selectItem(at: was.flatMap { now.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        drivePopup.isHidden = tab != .disk || drives.count < 2
    }

    @objc private func tabPressed(_ sender: TabButton) {
        guard let m = ChartMetric(rawValue: sender.tag), m != tab else { return }
        choose(m)
        tabViewed?(m)
        show(all)
    }

    @objc private func rangeChanged() { refreshGraph() }
    @objc private func driveChanged() { show(all) }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AlertRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shown.indices.contains(row) else { return nil }
        let ident = NSUserInterfaceItemIdentifier("activity.alert")
        let cell = (tableView.makeView(withIdentifier: ident, owner: nil) as? AlertCell) ?? AlertCell(frame: .zero)
        cell.identifier = ident
        cell.entry = shown[row]
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateDetails() }

    // MARK: Details

    private func updateDetails() {
        graphView.picked = picked?.id
        let body = NSFont.systemFont(ofSize: 13)
        guard let e = picked else {
            if tab == .network, shown.isEmpty {
                details.textStorage?.setAttributedString(NSAttributedString(
                    string: Suggestions.network.text, attributes: [.font: body, .foregroundColor: Mock.text]))
                details.scroll(.zero)
                setTip(Suggestions.network)
                return
            }
            details.textStorage?.setAttributedString(NSAttributedString(
                string: shown.isEmpty ? ActivityPane.noAlerts(tab) : L("Pick an alert to see its details."),
                attributes: [.font: body, .foregroundColor: Mock.muted]))
            setTip(nil)
            return
        }
        let s = NSMutableAttributedString()
        func add(_ text: String, _ font: NSFont, _ c: NSColor) {
            s.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: c]))
        }
        let strong = NSFont.systemFont(ofSize: 13, weight: .semibold)
        add(AlertText.title(e.kind, e.title) + "\n", strong, Mock.text)
        add(GraphView.text(e.at, GraphView.dayAndClock) + "\n\n", body, Mock.muted)
        for d in e.details {
            add(L("{0}:", AlertText.label(d.label)) + " ", body, Mock.muted)
            add(AlertText.value(d.value) + "\n", body, Mock.text)
        }
        let tip = Suggestions.forEntry(e, hasFullDiskAccess: hasFullDiskAccess())
        add("\n" + L("What you can do") + "\n", strong, Mock.text)
        add(tip.text, body, Mock.text)
        details.textStorage?.setAttributedString(s)
        details.scroll(.zero)
        setTip(tip)
    }

    /// One whole sentence per tab, so each language can word it its own way.
    private static func noAlerts(_ m: ChartMetric) -> String {
        switch m {
        case .disk: return L("No Disk alerts yet. Alerts you get show up here.")
        case .memory: return L("No Memory alerts yet. Alerts you get show up here.")
        case .cpu: return L("No CPU alerts yet. Alerts you get show up here.")
        case .network: return L("No Network alerts yet. Alerts you get show up here.")
        }
    }

    private func setTip(_ t: Suggestion?) {
        let on = t?.button != nil
        tipAction = t?.action
        button.title = t?.button ?? ""
        button.isHidden = !on
        // One goes off before the other goes on, so they never conflict.
        (on ? withoutButton : withButton)?.isActive = false
        (on ? withButton : withoutButton)?.isActive = true
    }

    @objc private func buttonPressed() {
        if let a = tipAction { onAction?(a) }
    }

    /// For the self-test: whether everything is inside the pane and the main
    /// button is visible.
    var layoutProblem: String? {
        view.layoutSubtreeIfNeeded()
        let b = button.convert(button.bounds, to: view), d = detailsScroll.convert(detailsScroll.bounds, to: view)
        if !button.isHidden && !view.bounds.contains(b) { return "the button is outside" }
        if !button.isHidden && b.intersects(d) { return "the button covers the details" }
        if d.height < 60 { return "only \(Int(d.height)) points for the details" }
        if let last = tabs.last {
            // Right to left, the tabs are on the right and the ranges on the left.
            let t = last.convert(last.bounds, to: view)
            let overlap = view.userInterfaceLayoutDirection == .rightToLeft ? t.minX < ranges.frame.maxX : t.maxX > ranges.frame.minX
            if overlap { return "the tabs and ranges overlap" }
        }
        return nil
    }
}
