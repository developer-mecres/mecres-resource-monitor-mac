// The Activity screen: every alert, newest first, a filter, and a details
// pane. Clicking a notification opens it on that alert.
//
// 21 Dec (Arif): rows in colour (a tag per kind, every other row tinted),
// a drive drop-down when Storage is picked and alerts name more than one
// drive, and a suggestion under the details that fits the alert.

import AppKit
import MonitorCore

/// The coloured tag at the start of an Activity row.
@MainActor
final class KindTag: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var color = Mock.cpu { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let pill = NSRect(x: 2, y: bounds.midY - 9, width: min(size.width + 16, bounds.width - 4), height: 18)
        color.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 8, y: pill.midY - size.height / 2), withAttributes: attrs)
    }
}

@MainActor
final class ActivityPane: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let filters = [("all", "All"), ("storage", "Storage"), ("memory", "Memory"), ("cpu", "CPU")]
    let view = NSView()
    /// A suggestion's button was pressed.
    var onAction: ((SuggestionAction) -> Void)?
    var hasFullDiskAccess: () -> Bool = { false }
    private let segment = NSSegmentedControl()
    private let drivePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let table = NSTableView()
    private let details = NSTextView()
    private let tipBox = NSView()
    private let tipText = NSTextField(wrappingLabelWithString: "")
    private var tipButton = NSButton()
    private var tipAction: SuggestionAction?
    private var tipTop: NSLayoutConstraint?
    private var tipBottom: NSLayoutConstraint?
    private var drives: [String] = []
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
        drivePopup.target = self
        drivePopup.action = #selector(filterChanged)
        drivePopup.isHidden = true
        drivePopup.setAccessibilityLabel("Drive")
        let top = NSStackView(views: [segment, drivePopup])
        top.orientation = .horizontal
        top.spacing = 12
        top.translatesAutoresizingMaskIntoConstraints = false

        let cols: [(String, String, CGFloat)] = [("kind", "Type", 96), ("when", "When", 150), ("title", "Alert", 300)]
        for (id, title, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = id == "title" ? 140 : width
            col.resizingMask = id == "title" ? .autoresizingMask : []
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.rowHeight = 28
        // Every other row tinted, and a coloured tag per kind.
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Alerts")
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        details.isEditable = false
        details.isSelectable = true
        details.font = NSFont.systemFont(ofSize: 13)
        details.textContainerInset = NSSize(width: 10, height: 10)
        details.autoresizingMask = [.width]
        details.isVerticallyResizable = true
        let detScroll = NSScrollView()
        detScroll.documentView = details
        detScroll.hasVerticalScroller = true
        detScroll.borderType = .bezelBorder
        detScroll.translatesAutoresizingMaskIntoConstraints = false

        // The suggestion: a light panel with its text and button.
        tipBox.wantsLayer = true
        tipBox.layer?.backgroundColor = Mock.noteBG.cgColor
        tipBox.layer?.cornerRadius = 8
        tipBox.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "lightbulb", accessibilityDescription: nil)
        icon.contentTintColor = Mock.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        tipText.font = .systemFont(ofSize: 12)
        tipText.textColor = Mock.text
        tipText.translatesAutoresizingMaskIntoConstraints = false
        tipText.setContentCompressionResistancePriority(.required, for: .vertical)
        tipButton = NSButton(title: "", target: self, action: #selector(tipPressed))
        tipButton.translatesAutoresizingMaskIntoConstraints = false
        for v in [icon, tipText, tipButton] as [NSView] { tipBox.addSubview(v) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: tipBox.leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: tipBox.topAnchor, constant: 12),
            icon.widthAnchor.constraint(equalToConstant: 16),
            tipText.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            tipText.trailingAnchor.constraint(equalTo: tipBox.trailingAnchor, constant: -12),
            tipText.topAnchor.constraint(equalTo: tipBox.topAnchor, constant: 12),
            tipButton.leadingAnchor.constraint(equalTo: tipText.leadingAnchor),
            tipButton.topAnchor.constraint(equalTo: tipText.bottomAnchor, constant: 8),
            tipButton.bottomAnchor.constraint(equalTo: tipBox.bottomAnchor, constant: -12),
        ])

        for v in [top, listScroll, detScroll, tipBox] as [NSView] { view.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.topAnchor),
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listScroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            listScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            listScroll.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.55),
            detScroll.topAnchor.constraint(equalTo: listScroll.topAnchor),
            detScroll.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 12),
            detScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            tipBox.leadingAnchor.constraint(equalTo: detScroll.leadingAnchor),
            tipBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // With no suggestion the details take the whole height.
        let full = detScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        full.priority = .defaultLow
        full.isActive = true
        tipTop = tipBox.topAnchor.constraint(equalTo: detScroll.bottomAnchor, constant: 12)
        tipBottom = tipBox.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        setTip(nil)
    }

    var filterKey: String { ActivityPane.filters[max(0, min(segment.selectedSegment, ActivityPane.filters.count - 1))].0 }

    /// nil is "All drives".
    private var driveKey: String? {
        guard filterKey == "storage", !drivePopup.isHidden else { return nil }
        let i = drivePopup.indexOfSelectedItem
        return i > 0 && i - 1 < drives.count ? drives[i - 1] : nil
    }

    /// Refill, keeping the selection by alert id rather than row number, so
    /// a new alert arriving doesn't move the selection to another alert.
    func show(_ entries: [Entry], select: UInt64? = nil) {
        all = entries
        if let id = select, let e = entries.first(where: { $0.id == id }), filterKey != "all", e.kind.filter != filterKey {
            segment.selectedSegment = 0 // The alert is hidden by the filter: show All.
        }
        syncDrives()
        if let id = select, let d = driveKey, let e = entries.first(where: { $0.id == id }), ActivityLog.drive(of: e) != d {
            drivePopup.selectItem(at: 0) // Hidden by the drive drop-down: all drives.
        }
        let keep = select ?? (table.selectedRow >= 0 && table.selectedRow < shown.count ? shown[table.selectedRow].id : nil)
        shown = ActivityLog.filter(entries, filterKey, drive: driveKey)
        table.reloadData()
        if let id = keep, let row = shown.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        updateDetails()
    }

    /// The drive drop-down: only for Storage, and only with two drives or more.
    private func syncDrives() {
        let now = ActivityLog.drives(all)
        if now != drives {
            let was = driveKey
            drives = now
            drivePopup.removeAllItems()
            drivePopup.addItems(withTitles: ["All drives"] + now)
            drivePopup.selectItem(at: was.flatMap { now.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        drivePopup.isHidden = filterKey != "storage" || drives.count < 2
    }

    @objc private func filterChanged() { show(all) }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    static func kindName(_ k: AlertKind) -> (String, NSColor) {
        switch k {
        case .storage, .storageSpike: return ("Storage", Mock.disk)
        case .memory, .memorySpike: return ("Memory", Mock.ram)
        case .cpu, .cpuSpike: return ("CPU", Mock.cpu)
        case .network: return ("Network", Mock.net)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < shown.count, let col = tableColumn?.identifier.rawValue else { return nil }
        let e = shown[row]
        if col == "kind" {
            let ident = NSUserInterfaceItemIdentifier("activity.kind")
            let tag = (tableView.makeView(withIdentifier: ident, owner: nil) as? KindTag) ?? KindTag()
            tag.identifier = ident
            let (name, color) = ActivityPane.kindName(e.kind)
            tag.text = name
            tag.color = color
            return tag
        }
        let ident = NSUserInterfaceItemIdentifier("activity." + col)
        let c: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView {
            c = reused
        } else {
            c = NSTableCellView()
            c.identifier = ident
            let f = NSTextField(labelWithString: "")
            f.translatesAutoresizingMaskIntoConstraints = false
            f.lineBreakMode = .byTruncatingTail
            c.addSubview(f)
            c.textField = f
            NSLayoutConstraint.activate([
                f.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                f.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                f.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
        }
        if col == "when" {
            c.textField?.stringValue = dateFormat.string(from: Date(timeIntervalSince1970: TimeInterval(e.at)))
            c.textField?.textColor = Mock.muted
            c.textField?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        } else {
            c.textField?.stringValue = e.title
            c.textField?.textColor = Mock.text
            c.textField?.font = .systemFont(ofSize: 13, weight: .medium)
        }
        return c
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateDetails() }

    private func updateDetails() {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else {
            details.textStorage?.setAttributedString(NSAttributedString(
                string: shown.isEmpty ? "No alerts yet. Alerts you get show up here." : "Pick an alert to see its details.",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Mock.muted]))
            setTip(nil)
            return
        }
        let e = shown[row]
        let (kind, color) = ActivityPane.kindName(e.kind)
        let s = NSMutableAttributedString()
        func add(_ text: String, _ font: NSFont, _ c: NSColor) {
            s.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: c]))
        }
        add(kind.uppercased() + "\n", .systemFont(ofSize: 11, weight: .bold), color)
        add(e.title + "\n", .systemFont(ofSize: 15, weight: .semibold), Mock.text)
        add(dateFormat.string(from: Date(timeIntervalSince1970: TimeInterval(e.at))) + "\n\n", .systemFont(ofSize: 12), Mock.muted)
        for d in e.details {
            add(d.label + "\n", .systemFont(ofSize: 11, weight: .semibold), Mock.muted)
            add(d.value + "\n\n", .systemFont(ofSize: 13), Mock.text)
        }
        details.textStorage?.setAttributedString(s)
        setTip(Suggestions.forEntry(e, hasFullDiskAccess: hasFullDiskAccess()))
    }

    private func setTip(_ t: Suggestion?) {
        tipAction = t?.action
        tipText.stringValue = t?.text ?? ""
        tipButton.title = t?.button ?? ""
        tipButton.isHidden = t?.button == nil
        tipBox.isHidden = t == nil
        tipTop?.isActive = t != nil
        tipBottom?.isActive = t != nil
    }

    @objc private func tipPressed() {
        if let a = tipAction { onAction?(a) }
    }
}
