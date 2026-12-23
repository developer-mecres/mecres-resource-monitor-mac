// The Network screen uses the same list, under its graph: every program with
// open connections, how fast it sends and receives, and who it talks to.
//
// The Memory and CPU screens (Arif, 21 Dec): the number and graph on the
// left, and every process on the right using the whole height.
//
// Memory: processes grouped by app (a browser's helpers are one row that
// opens to show them), macOS's own as one "Mac operating system" row, and
// an X on the graph that hides it so the list gets the room.
// CPU: every process on its own row, biggest first; "Show all processes"
// (off by default) also lists those at 1% or less.
//
// Both: End task, Kill process (Delete) and Kill process tree (Shift-Delete)
// on the selected row, from buttons or the right-click menu, after a
// warning that lists the windows that may lose unsaved work.
//
// Processes are read only while the screen shows, at the app's refresh
// rate. Names stay on screen; they are never logged or sent.

import AppKit
import Darwin
import MonitorCore

/// A row of the Memory list. Kept by key between refreshes, so the outline
/// keeps its selection and the groups the user opened.
@MainActor
final class ProcItem: NSObject {
    let key: String
    var group: ProcGroup?
    var proc: ProcInfo?
    var children: [ProcItem] = []
    init(key: String) { self.key = key }
}

/// A table that reports Delete / Shift-Delete and builds its right-click menu.
@MainActor
final class ProcTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    var onMenu: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard r >= 0 else { return nil }
        if !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        return onMenu?()
    }
}

@MainActor
final class ProcOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?
    var onMenu: (() -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard r >= 0 else { return nil }
        if !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        return onMenu?()
    }
}

@MainActor
final class ProcessPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    enum Mode { case memory, cpu, network }

    /// One row of the Network list.
    private struct NetRow {
        var pid: Int32
        var name: String
        var uid: UInt32?
        var address: String
        var down: Double?
        var up: Double?
    }
    private var netRows: [NetRow] = []
    private var netLayout: [NSLayoutConstraint] = []

    let view = NSView()
    private let mode: Mode
    private weak var host: MainWindowHost?
    private let metrics = MetricsView()
    private let listBox = NSView()
    private let heading = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let table = ProcTableView()
    private let outline = ProcOutlineView()
    private var showAll = NSButton()
    private var closeGraph = NSButton()
    private var showGraph = NSButton()
    private var actionButtons: [NSButton] = []
    private var graphOn: [NSLayoutConstraint] = []
    private var graphOff: [NSLayoutConstraint] = []

    private var running = false
    private var procs: [ProcInfo] = []
    private var hidden = 0
    private var prev: (Date, [ProcInfo])?
    private var rows: [CPURow] = []
    private var groupItems: [ProcItem] = []
    private var items: [String: ProcItem] = [:]
    private var expanded: Set<String> = []
    private var quick: Timer?

    private var list: NSTableView { mode == .memory ? outline : table }

    init(mode: Mode, host: MainWindowHost) {
        self.mode = mode
        self.host = host
        super.init()
        build()
    }

    // MARK: Layout

    private func column(_ id: String, _ title: String, width: CGFloat, right: Bool = false, flexible: Bool = false) -> NSTableColumn {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.title = title
        c.width = width
        c.minWidth = flexible ? 120 : width
        c.resizingMask = flexible ? .autoresizingMask : []
        if right { c.headerCell.alignment = .right }
        return c
    }

    private func build() {
        metrics.page = mode == .memory ? .memory : (mode == .cpu ? .cpu : .network)
        let t = list
        if mode == .network {
            t.addTableColumn(column("name", "Name", width: 180, flexible: true))
            t.addTableColumn(column("address", "Address", width: 230))
            t.addTableColumn(column("user", "User", width: 90))
            t.addTableColumn(column("down", "Down", width: 84, right: true))
            t.addTableColumn(column("up", "Up", width: 84, right: true))
        } else {
            t.addTableColumn(column("name", "Name", width: 260, flexible: true))
            t.addTableColumn(column("pid", "PID", width: 64, right: true))
            t.addTableColumn(column("user", "User", width: 90))
            t.addTableColumn(column("value", mode == .memory ? "Memory" : "CPU", width: 96, right: true))
        }
        t.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("user"))?.isHidden = true
        t.usesAlternatingRowBackgroundColors = true
        t.allowsMultipleSelection = false
        t.allowsEmptySelection = true
        t.rowHeight = 24
        t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        t.dataSource = self
        t.delegate = self
        t.setAccessibilityLabel(mode == .memory ? "Processes by memory" : (mode == .cpu ? "Processes by CPU" : "Programs using the network"))
        if mode == .memory {
            outline.outlineTableColumn = outline.tableColumns.first
            outline.indentationPerLevel = 14
            outline.onKey = { [weak self] e in self?.handleKey(e) ?? false }
            outline.onMenu = { [weak self] in self?.contextMenu() }
        } else {
            table.onKey = { [weak self] e in self?.handleKey(e) ?? false }
            table.onMenu = { [weak self] in self?.contextMenu() }
        }
        scroll.documentView = t
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        switch mode {
        case .memory: heading.stringValue = "Every app by memory, biggest first"
        case .cpu: heading.stringValue = "Every process by CPU, busiest first"
        case .network: heading.stringValue = "Programs with open connections, their speed and who they talk to"
        }
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.textColor = Mock.text
        note.font = .systemFont(ofSize: 13)
        note.textColor = Mock.muted
        note.lineBreakMode = .byWordWrapping
        for v in [heading, note] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.required, for: .vertical)
        }

        // The actions on the selected row.
        let titles: [(KillAction, String)] = [(.endTask, "xmark.circle"), (.kill, "stop.circle"), (.killTree, "stop.circle.fill")]
        for (a, symbol) in titles {
            let b = NSButton(title: a.title, target: self, action: #selector(actionPressed(_:)))
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.tag = KillAction.allCases.firstIndex(of: a) ?? 0
            b.toolTip = a == .kill ? "Delete" : (a == .killTree ? "Shift-Delete" : "Asks the app to quit")
            actionButtons.append(b)
        }
        var barViews: [NSView] = []
        if mode == .cpu {
            showAll = NSButton(checkboxWithTitle: "Show all processes", target: self, action: #selector(showAllChanged(_:)))
            barViews.append(showAll)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        barViews.append(spacer)
        barViews += actionButtons as [NSView]
        let bar = NSStackView(views: barViews)
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.alignment = .centerY
        bar.translatesAutoresizingMaskIntoConstraints = false

        listBox.translatesAutoresizingMaskIntoConstraints = false
        for v in [heading, note, scroll, bar] as [NSView] { listBox.addSubview(v) }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: listBox.topAnchor),
            heading.leadingAnchor.constraint(equalTo: listBox.leadingAnchor),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: listBox.trailingAnchor),
            note.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            note.leadingAnchor.constraint(equalTo: listBox.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: listBox.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: listBox.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: listBox.trailingAnchor),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: listBox.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: listBox.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: listBox.bottomAnchor),
        ])

        metrics.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metrics)
        view.addSubview(listBox)

        // The memory graph's X (top right, top left in right-to-left
        // languages), and the button that brings the graph back.
        closeGraph = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide the graph") ?? NSImage(),
                              target: self, action: #selector(hideGraph))
        closeGraph.isBordered = false
        closeGraph.contentTintColor = Mock.muted
        closeGraph.toolTip = "Hide the graph, so the list gets the room"
        closeGraph.setAccessibilityLabel("Hide the graph")
        showGraph = NSButton(title: "Show graph", target: self, action: #selector(unhideGraph))
        showGraph.image = NSImage(systemSymbolName: "chart.xyaxis.line", accessibilityDescription: nil)
        showGraph.imagePosition = .imageLeading
        for b in [closeGraph, showGraph] {
            b.translatesAutoresizingMaskIntoConstraints = false
            metrics.addSubview(b)
            b.isHidden = true
        }
        let rtl = NSApp.userInterfaceLayoutDirection == .rightToLeft
        NSLayoutConstraint.activate([
            closeGraph.topAnchor.constraint(equalTo: metrics.topAnchor, constant: MetricsView.graphTop + 12),
            rtl ? closeGraph.leadingAnchor.constraint(equalTo: metrics.leadingAnchor, constant: 14)
                : closeGraph.trailingAnchor.constraint(equalTo: metrics.trailingAnchor, constant: -14),
            closeGraph.widthAnchor.constraint(equalToConstant: 20),
            closeGraph.heightAnchor.constraint(equalToConstant: 20),
            showGraph.topAnchor.constraint(equalTo: metrics.topAnchor, constant: 14),
            showGraph.trailingAnchor.constraint(equalTo: metrics.trailingAnchor, constant: -16),
            metrics.topAnchor.constraint(equalTo: view.topAnchor),
            metrics.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listBox.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let w = metrics.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.4)
        w.priority = .defaultHigh
        graphOn = [
            w, metrics.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            metrics.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            listBox.leadingAnchor.constraint(equalTo: metrics.trailingAnchor, constant: 16),
            listBox.topAnchor.constraint(equalTo: view.topAnchor),
        ]
        graphOff = [
            metrics.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metrics.heightAnchor.constraint(equalToConstant: 120),
            listBox.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listBox.topAnchor.constraint(equalTo: metrics.bottomAnchor, constant: 16),
        ]
        netLayout = [
            metrics.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metrics.heightAnchor.constraint(equalToConstant: 290),
            listBox.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listBox.topAnchor.constraint(equalTo: metrics.bottomAnchor, constant: 12),
        ]
        sync()
        updateButtons()
    }

    /// Settings changed: the graph, "Show all processes".
    func sync() {
        guard let c = host?.settings else { return }
        if mode == .network {
            NSLayoutConstraint.activate(netLayout)
            metrics.graphShown = true
            closeGraph.isHidden = true
            showGraph.isHidden = true
            return
        }
        let graph = mode == .cpu || c.memGraphShown
        NSLayoutConstraint.deactivate(graph ? graphOff : graphOn)
        NSLayoutConstraint.activate(graph ? graphOn : graphOff)
        metrics.graphShown = graph
        closeGraph.isHidden = mode != .memory || !graph
        showGraph.isHidden = mode != .memory || graph
        if mode == .cpu {
            let on = c.cpuShowAll
            if (showAll.state == .on) != on {
                showAll.state = on ? .on : .off
                if running { recomputeCPU() }
            }
        }
    }

    func update(_ data: ViewData) { metrics.data = data }

    // MARK: Sampling, only while showing

    func start() {
        running = true
        refresh()
        if (mode == .cpu && !cpuReady) || mode == .network {
            // CPU needs two readings: take the second one in a second, not
            // at the next refresh.
            quick?.invalidate()
            let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(t, forMode: .common)
            quick = t
        }
    }

    /// Forgets every reading, so nothing is kept while the screen is hidden.
    func stop() {
        running = false
        quick?.invalidate()
        quick = nil
        prev = nil
        cpuReady = false
        procs = []
        rows = []
        shownRowsBefore = []
        groupItems = []
        items = [:]
        netRows = []
        list.reloadData()
        updateButtons()
    }

    func refresh() {
        guard running else { return }
        if mode == .network {
            NetReader.shared.refresh { [weak self] in self?.showNetwork() }
            return
        }
        let (all, hid) = ProcReader.read(paths: mode == .memory)
        procs = all
        hidden = hid
        if mode == .memory {
            rebuildGroups()
        } else {
            let now = Date()
            let before = prev
            prev = (now, all)
            rows = CPUList.rows(before: before?.1, now: all, elapsed: before.map { now.timeIntervalSince($0.0) } ?? 0,
                                cores: ProcessInfo.processInfo.activeProcessorCount, showAll: host?.settings.cpuShowAll ?? false)
            cpuReady = before != nil
            reloadCPU()
        }
        showUsers()
        updateNote()
    }

    private func showNetwork() {
        guard running, let latest = NetReader.shared.latest else { return }
        procs = ProcReader.read(paths: false).procs
        var byPid: [Int32: ProcInfo] = [:]
        for p in procs where byPid[p.pid] == nil { byPid[p.pid] = p }
        let keep = table.selectedRow >= 0 && table.selectedRow < netRows.count ? netRows[table.selectedRow].pid : nil
        netRows = latest.map { u in
            NetRow(pid: u.pid, name: byPid[u.pid]?.name ?? u.name, uid: byPid[u.pid]?.uid,
                   address: NetProcs.address(u.remotes, NetReader.shared.names), down: u.down, up: u.up)
        }
        table.reloadData()
        if let pid = keep, let i = netRows.firstIndex(where: { $0.pid == pid }) {
            table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        showUsers()
        updateNote()
        updateButtons()
    }

    /// The User column shows only when the list has more than one user.
    private func showUsers() {
        let uids: [UInt32?]
        switch mode {
        case .memory: uids = groupItems.flatMap { $0.group?.members.map(\.uid) ?? [] }
        case .cpu: uids = rows.map(\.uid)
        case .network: uids = netRows.map(\.uid)
        }
        let hide = Set(uids.compactMap { $0 }).count < 2
        guard let c = list.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("user")), c.isHidden != hide else { return }
        c.isHidden = hide
        list.sizeToFit()
    }

    private var cpuReady = false

    /// "Show all processes" changed: take a fresh reading.
    private func recomputeCPU() { refresh() }

    private func reloadCPU() {
        let keep = table.selectedRow >= 0 && table.selectedRow < shownRowsBefore.count ? shownRowsBefore[table.selectedRow].pid : nil
        shownRowsBefore = rows
        table.reloadData()
        if let pid = keep, let i = rows.firstIndex(where: { $0.pid == pid }) {
            table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        updateButtons()
    }
    private var shownRowsBefore: [CPURow] = []

    private func rebuildGroups() {
        let selectedKey = (outline.item(atRow: outline.selectedRow) as? ProcItem)?.key
        var fresh: [String: ProcItem] = [:]
        func item(_ key: String) -> ProcItem {
            let i = items[key] ?? ProcItem(key: key)
            fresh[key] = i
            return i
        }
        let groups = ProcessGroups.group(procs)
        groupItems = groups.map { g in
            let gi = item("g:" + g.key)
            gi.group = g
            gi.proc = g.count == 1 ? g.members[0] : nil
            gi.children = g.count > 1 ? g.members.map { p in
                let pi = item("p:\(p.pid):\(p.start)")
                pi.group = nil
                pi.proc = p
                return pi
            } : []
            return gi
        }
        items = fresh
        expanded = expanded.filter { fresh[$0] != nil }
        outline.reloadData()
        for k in expanded { if let i = items[k] { outline.expandItem(i) } }
        if let k = selectedKey, let i = items[k] {
            let r = outline.row(forItem: i)
            if r >= 0 { outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) } else { outline.deselectAll(nil) }
        } else {
            outline.deselectAll(nil)
        }
        updateButtons()
    }

    private func updateNote() {
        if mode == .network {
            note.stringValue = netRows.isEmpty
                ? "No program is using the network right now."
                : "Speeds need two readings. +2 means two more addresses."
        } else if mode == .memory {
            note.stringValue = hidden > 0
                ? "A row with a number in brackets opens to show its processes. \(hidden) processes belong to macOS or other users; "
                    + "macOS shows their memory only to admin rights, so they have no number."
                : "A row with a number in brackets opens to show its processes."
        } else if !cpuReady {
            note.stringValue = "Measuring... CPU use needs two readings."
        } else {
            let all = host?.settings.cpuShowAll ?? false
            note.stringValue = (all ? "Every process. " : "Processes using more than 1% of the CPU. Tick Show all processes to see every one. ")
                + "100% is the whole Mac, all cores together."
        }
    }

    // MARK: Data source

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === table ? (mode == .network ? netRows.count : rows.count) : 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === table, row >= 0, let col = tableColumn?.identifier.rawValue else { return nil }
        if mode == .network {
            guard row < netRows.count else { return nil }
            let n = netRows[row]
            switch col {
            case "name": return cell(tableView, col, n.name, tip: tip(n.pid))
            case "address": return cell(tableView, col, n.address, muted: true, tip: n.address)
            case "user": return cell(tableView, col, ProcReader.userName(n.uid), muted: true)
            case "down": return cell(tableView, col, n.down.map(Format.mbps) ?? "-", right: true)
            default: return cell(tableView, col, n.up.map(Format.mbps) ?? "-", right: true)
            }
        }
        guard row < rows.count else { return nil }
        let r = rows[row]
        switch col {
        case "name": return cell(tableView, col, r.name, tip: tip(r.pid))
        case "pid": return cell(tableView, col, String(r.pid), right: true, muted: true)
        case "user": return cell(tableView, col, ProcReader.userName(r.uid), muted: true)
        default: return cell(tableView, col, CPUList.text(r.percent), right: true)
        }
    }

    /// Where a program is and who signed it, for the pointer resting on it.
    private func tip(_ pid: Int32) -> String? {
        guard let path = ProcReader.path(pid) else { return nil }
        var by: String?
        if path.hasPrefix("/System/") || (path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/")) {
            by = "Part of macOS"
        } else if let facts = CodeReader.shared.facts(path, start: ProcReader.bsd(pid)?.start ?? 0) {
            if facts.apple == true { by = "Signed by Apple" } else if let team = facts.team { by = "Signed by developer team \(team)" }
        }
        return by.map { "\($0)\n\(path)" } ?? path
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let i = item as? ProcItem else { return groupItems.count }
        return i.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let list = (item as? ProcItem)?.children ?? groupItems
        return index < list.count ? list[index] : ProcItem(key: "gone")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? ProcItem)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let i = item as? ProcItem, let col = tableColumn?.identifier.rawValue else { return nil }
        if let g = i.group {
            switch col {
            case "name":
                return cell(outlineView, col, g.count > 1 ? "\(g.name) (\(g.count))" : g.name, bold: g.count > 1,
                            tip: g.count == 1 ? tip(g.members[0].pid) : nil)
            case "user":
                let users = Set(g.members.compactMap(\.uid))
                return cell(outlineView, col, users.count > 1 ? "Several" : ProcReader.userName(users.first), muted: true)
            case "pid": return cell(outlineView, col, g.count == 1 ? String(g.members[0].pid) : "", right: true, muted: true)
            default:
                let text = g.mem > 0 ? Format.bytes(g.mem) : "No number"
                return cell(outlineView, col, text, right: true, muted: g.mem == 0)
            }
        }
        guard let p = i.proc else { return nil }
        switch col {
        case "name": return cell(outlineView, col, p.name, tip: tip(p.pid))
        case "user": return cell(outlineView, col, ProcReader.userName(p.uid), muted: true)
        case "pid": return cell(outlineView, col, String(p.pid), right: true, muted: true)
        default: return cell(outlineView, col, p.mem.map(Format.bytes) ?? "No number", right: true, muted: p.mem == nil)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let i = notification.userInfo?["NSObject"] as? ProcItem { expanded.insert(i.key) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let i = notification.userInfo?["NSObject"] as? ProcItem { expanded.remove(i.key) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
    func outlineViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    private func cell(_ tv: NSTableView, _ id: String, _ text: String, right: Bool = false, muted: Bool = false, bold: Bool = false, tip: String? = nil) -> NSView {
        let ident = NSUserInterfaceItemIdentifier("cell." + id)
        let c: NSTableCellView
        if let reused = tv.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView {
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
        c.textField?.stringValue = text
        c.toolTip = tip
        c.textField?.alignment = right ? .right : .natural
        c.textField?.textColor = muted ? Mock.muted : Mock.text
        c.textField?.font = right ? .monospacedDigitSystemFont(ofSize: 13, weight: bold ? .semibold : .regular)
            : .systemFont(ofSize: 13, weight: bold ? .semibold : .regular)
        return c
    }

    // MARK: Ending processes

    private enum Target {
        case group(ProcGroup)
        case proc(ProcInfo)
        case cpu(CPURow)
    }

    private func selection() -> Target? {
        if mode == .network {
            let r = table.selectedRow
            guard r >= 0, r < netRows.count else { return nil }
            return .cpu(CPURow(pid: netRows[r].pid, name: netRows[r].name, percent: nil))
        }
        if mode == .cpu {
            let r = table.selectedRow
            return r >= 0 && r < rows.count ? .cpu(rows[r]) : nil
        }
        guard let i = outline.item(atRow: outline.selectedRow) as? ProcItem else { return nil }
        if let g = i.group { return .group(g) }
        return i.proc.map { .proc($0) }
    }

    /// Whether the selection is part of macOS, which this app never ends.
    private func systemSelected() -> Bool {
        let pid: Int32
        switch selection() {
        case .none: return false
        case .group(let g): return g.kind == .system
        case .proc(let p): pid = p.pid
        case .cpu(let r): pid = r.pid
        }
        return ProcessGroups.group(procs).contains { $0.kind == .system && $0.pids.contains(pid) }
    }

    private func updateButtons() {
        let on = selection() != nil
        let system = systemSelected()
        for b in actionButtons {
            b.isEnabled = on
            b.isHidden = system
        }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        let all = KillAction.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        perform(all[sender.tag])
    }

    /// Delete kills the selected process; Shift-Delete kills its tree. Only
    /// while this screen shows and a row is selected (the list has focus).
    private func handleKey(_ e: NSEvent) -> Bool {
        guard e.keyCode == 51 || e.keyCode == 117 else { return false } // Delete, Forward Delete
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad, .capsLock])
        guard mods.isSubset(of: [.shift]), running, selection() != nil else { return false }
        perform(mods.contains(.shift) ? .killTree : .kill)
        return true
    }

    private func contextMenu() -> NSMenu? {
        guard selection() != nil, !systemSelected() else { return nil }
        let m = NSMenu()
        m.autoenablesItems = false
        for a in KillAction.allCases {
            let i = ClosureMenuItem(title: a.title) { [weak self] in self?.perform(a) }
            if a == .kill { i.keyEquivalent = "\u{8}"; i.keyEquivalentModifierMask = [] }
            if a == .killTree { i.keyEquivalent = "\u{8}"; i.keyEquivalentModifierMask = [.shift] }
            m.addItem(i)
        }
        return m
    }

    private func perform(_ action: KillAction) {
        guard let t = selection() else { return }
        if systemSelected() {
            _ = ProcessKiller.run(.failure(.system), host: host, window: view.window)
            return
        }
        let me = getpid()
        let plan: Result<KillPlan, KillRefusal>
        switch t {
        case .group(let g) where g.count > 1 || g.kind == .system:
            plan = KillPlanner.plan(action, group: g, procs: procs, selfPID: me)
        case .group(let g):
            plan = KillPlanner.plan(action, pids: g.pids, procs: procs, selfPID: me)
        case .proc(let p):
            plan = KillPlanner.plan(action, pids: [p.pid], procs: procs, selfPID: me)
        case .cpu(let r):
            plan = KillPlanner.plan(action, pids: [r.pid], procs: procs, selfPID: me)
        }
        if ProcessKiller.run(plan, host: host, window: view.window) { refresh() }
    }

    // MARK: The graph's X

    @objc private func hideGraph() { host?.change { $0.memGraphShown = false } }
    @objc private func unhideGraph() { host?.change { $0.memGraphShown = true } }

    @objc private func showAllChanged(_ sender: NSButton) {
        let on = sender.state == .on
        host?.change { $0.cpuShowAll = on }
        if running { refresh() }
    }
}

/// Asks, then sends the signals. Every pid is checked again right before
/// its signal, so a pid that was reused by a new process is never hit.
@MainActor
enum ProcessKiller {
    @discardableResult
    static func run(_ result: Result<KillPlan, KillRefusal>, host: MainWindowHost?, window: NSWindow?) -> Bool {
        let plan: KillPlan
        switch result {
        case .failure(let r):
            tell(KillPlanner.message(r))
            return false
        case .success(let p):
            plan = p
        }
        if host?.settings.killWarning ?? true {
            let w = KillPlanner.warning(plan, windows: ProcReader.windows(of: Set(plan.targets.map(\.pid))))
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = w.title
            a.informativeText = w.body
            a.addButton(withTitle: plan.action.title)
            a.addButton(withTitle: "Cancel")
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Don't show this again"
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            if a.suppressionButton?.state == .on { host?.change { $0.killWarning = false } }
        }
        let r = send(plan)
        var messages = r.messages
        if r.done == 0 && messages.isEmpty && r.changed > 0 {
            messages.append("The process had already ended or restarted, so nothing was done.")
        }
        if !messages.isEmpty { tell(messages.joined(separator: "\n")) }
        return r.done > 0
    }

    /// Sends the plan's signals, children first. Returns how many were
    /// sent, the error messages, and how many were skipped because the pid
    /// is now another process (or gone).
    static func send(_ plan: KillPlan) -> (done: Int, messages: [String], changed: Int) {
        let me = getpid()
        var messages: [String] = []
        var done = 0, changed = 0
        for t in plan.targets {
            // Never pid 0 or 1, never a negative pid (kill() takes that as a
            // whole process group), never this app.
            guard t.pid > 1, t.pid != me else { continue }
            guard KillPlanner.stillSame(t, ProcReader.identity(t.pid)) else {
                changed += 1
                continue
            }
            if plan.action == .endTask, let app = NSRunningApplication(processIdentifier: t.pid), app.terminate() {
                // Asked to quit like Quit in its menu, so it can offer to save.
                done += 1
                continue
            }
            if kill(t.pid, plan.action.signal) == 0 {
                done += 1
            } else if let m = KillPlanner.errorMessage(errno: errno), !messages.contains(m) {
                // EPERM: not ours. No retry, and no asking for admin rights.
                messages.append(m)
            }
        }
        return (done, messages, changed)
    }

    private static func tell(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}
