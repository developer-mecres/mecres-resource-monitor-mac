// The Activity screen: every alert, newest first, a filter, and a details
// pane. Clicking a notification opens it on that alert.

import AppKit
import MonitorCore

@MainActor
final class ActivityPane: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let filters = [("all", "All"), ("storage", "Storage"), ("memory", "Memory"), ("cpu", "CPU")]
    let view = NSView()
    private let segment = NSSegmentedControl()
    private let table = NSTableView()
    private let details = NSTextView()
    private var shown: [Entry] = []
    private var all: [Entry] = []
    private let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    override init() {
        super.init()
        segment.segmentCount = ActivityPane.filters.count
        for (i, f) in ActivityPane.filters.enumerated() { segment.setLabel(f.1, forSegment: i) }
        segment.selectedSegment = 0
        segment.target = self
        segment.action = #selector(filterChanged)
        segment.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("alert"))
        col.title = "Alert"
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        details.isEditable = false
        details.isSelectable = true
        details.font = NSFont.systemFont(ofSize: 13)
        details.textContainerInset = NSSize(width: 8, height: 8)
        details.autoresizingMask = [.width]
        details.isVerticallyResizable = true
        let detScroll = NSScrollView()
        detScroll.documentView = details
        detScroll.hasVerticalScroller = true
        detScroll.borderType = .bezelBorder
        detScroll.translatesAutoresizingMaskIntoConstraints = false

        for v in [segment, listScroll, detScroll] { view.addSubview(v) }
        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: view.topAnchor),
            segment.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listScroll.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 12),
            listScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            listScroll.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.45),
            detScroll.topAnchor.constraint(equalTo: listScroll.topAnchor),
            detScroll.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 12),
            detScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    var filterKey: String { ActivityPane.filters[max(0, min(segment.selectedSegment, ActivityPane.filters.count - 1))].0 }

    /// Refill, keeping the selection by alert id rather than row number, so
    /// a new alert arriving doesn't move the selection to another alert.
    func show(_ entries: [Entry], select: UInt64? = nil) {
        all = entries
        if let id = select, let e = entries.first(where: { $0.id == id }), filterKey != "all", e.kind.filter != filterKey {
            segment.selectedSegment = 0 // The alert is hidden by the filter: show All.
        }
        let keep = select ?? (table.selectedRow >= 0 && table.selectedRow < shown.count ? shown[table.selectedRow].id : nil)
        shown = ActivityLog.filter(entries, filterKey)
        table.reloadData()
        if let id = keep, let row = shown.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        updateDetails()
    }

    @objc private func filterChanged() { show(all) }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < shown.count else { return nil }
        let e = shown[row]
        return "\(dateFormat.string(from: Date(timeIntervalSince1970: TimeInterval(e.at))))   \(e.title)"
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateDetails() }

    private func updateDetails() {
        let row = table.selectedRow
        let text: String
        if row >= 0, row < shown.count {
            let e = shown[row]
            var s = "\(e.title)\n\(dateFormat.string(from: Date(timeIntervalSince1970: TimeInterval(e.at))))\n\n"
            for d in e.details { s += "\(d.label): \(d.value)\n" }
            text = s
        } else {
            text = shown.isEmpty ? "No alerts yet. Alerts you get show up here." : "Pick an alert to see its details."
        }
        details.string = text
    }
}
