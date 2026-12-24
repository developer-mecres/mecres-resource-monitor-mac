// The Disks screen (Arif, 21 Dec): every drive with its monitor switch
// (moved here from Settings, where people didn't find it), and the drive's
// folders by size when you click it. Double-click a folder to open it; Back
// goes up.
//
// Folder sizes are added up on a background queue (DiskScanner), cancelled
// when you pick another drive or folder or leave the screen. Paths stay on
// screen; they are never logged or sent.

import AppKit
import Darwin
import MonitorCore

/// A thin bar for a share of a whole.
@MainActor
final class BarView: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var color: NSColor = Mock.disk { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
        Mock.rowLine.setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        let f = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        guard f > 0 else { return }
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: max(r.width * CGFloat(f), 3), height: r.height), xRadius: 3, yRadius: 3).fill()
    }
}

/// The one flag shared between the main actor and a scan's queue.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Reads one folder with readdir and lstat: never follows a link, and gives
/// the space each file takes on disk (allocated blocks).
enum DiskLister {
    static func device(_ path: String) -> UInt64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return UInt64(bitPattern: Int64(st.st_dev))
    }

    /// `beat` is called now and then, for the watchdog.
    static func list(_ path: String, _ isRoot: Bool, beat: () -> Void = {}) throws -> [FSNode] {
        guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        var out: [FSNode] = []
        // Files are added into one entry; only folders are kept one by one.
        var fileBytes: UInt64 = 0
        var files = 0
        var read = 0
        beat()
        while let ent = readdir(dir) {
            read += 1
            if read % 256 == 0 { beat() }
            let len = Int(ent.pointee.d_namlen)
            let name = withUnsafeBytes(of: ent.pointee.d_name) { String(decoding: $0.prefix(len), as: UTF8.self) }
            if name == "." || name == ".." || name.isEmpty { continue }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK { continue } // Never followed, never counted.
            let isDir = type == S_IFDIR
            let bytes = UInt64(max(st.st_blocks, 0)) &* 512
            guard isDir else {
                fileBytes &+= bytes
                files += 1
                continue
            }
            var pkg = false
            if isRoot {
                // Only the rows shown need it: an .app is one item there.
                let u = URL(fileURLWithPath: FolderSizer.join(path, name), isDirectory: true)
                pkg = (try? u.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            }
            out.append(FSNode(name: name, isDir: true, isPackage: pkg, device: UInt64(bitPattern: Int64(st.st_dev)), bytes: bytes))
        }
        if files > 0 { out.append(FSNode(name: "", bytes: fileBytes, count: files)) }
        return out
    }
}

/// Runs one folder-size scan at a time on a background queue. One that hangs
/// (a drive that stopped answering) ends with what it had counted.
@MainActor
final class DiskScanner {
    private var flag: CancelFlag?
    private var generation = 0
    private let work = Worker("folder size", limit: 60)
    private var last: FolderScan?

    func cancel() {
        work.pulse.retire()
        flag?.cancel()
        flag = nil
        generation += 1
    }

    /// `update` gets partial results about three times a second, then the
    /// final one. A cancelled or replaced scan delivers nothing more.
    /// With a gate (the preload) it runs at background priority within the
    /// gate's limit, until the limit is lifted.
    func start(folder: String, mount: String, gate: PreloadGate? = nil, update: @escaping @MainActor @Sendable (FolderScan) -> Void) {
        cancel()
        let f = CancelFlag()
        flag = f
        let gen = generation
        last = FolderScan(path: folder)
        work.replace = { [weak self] in
            guard let self, self.generation == gen, var s = self.last else { return }
            self.cancel()
            s.done = true
            s.current = nil
            s.rootError = s.rows.isEmpty
            update(s)
        }
        let pulse = work.renew()
        pulse.begin()
        // Holds the scanner (a main-actor object, so safe to hand over)
        // only until the scan ends.
        let deliver: @Sendable (FolderScan) -> Void = { scan in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.generation == gen, !f.isCancelled else { return }
                    self.last = scan
                    update(scan)
                }
            }
        }
        DispatchQueue.global(qos: gate == nil ? .utility : .background).async {
            // On the startup disk, "/" and the Data volume are one drive.
            var devices = Set<UInt64>()
            if let d = DiskLister.device(mount) { devices.insert(d) }
            if mount == "/", let d = DiskLister.device("/System/Volumes/Data") { devices.insert(d) }
            let sizer = FolderSizer(root: folder, devices: devices, skip: FolderSizer.skipPaths(mount: mount))
            var last = Date.distantPast
            var duty = DutyCycle()
            var mark = Date()
            var background = gate != nil
            let list: (String, Bool) throws -> [FSNode] = { path, isRoot in
                if let gate {
                    // The time since `mark` was work: rest in proportion.
                    gate.pause(duty.worked(Date().timeIntervalSince(mark)), cancelled: {
                        pulse.beat() // Resting on purpose isn't stuck.
                        return f.isCancelled
                    })
                    if gate.isLimited != background {
                        background = gate.isLimited
                        _ = pthread_set_qos_class_self_np(background ? QOS_CLASS_BACKGROUND : QOS_CLASS_UTILITY, 0)
                    }
                    mark = Date()
                }
                return try DiskLister.list(path, isRoot, beat: pulse.beat)
            }
            let result = sizer.run(list: list, cancelled: { f.isCancelled }, progress: { scan in
                let now = Date()
                guard now.timeIntervalSince(last) >= 0.33 else { return }
                last = now
                deliver(scan)
            })
            pulse.rest()
            deliver(result)
        }
    }
}

@MainActor
final class DisksPane: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()
    private weak var host: MainWindowHost?
    private let drives = NSTableView()
    private let folders = NSTableView()
    private var drivesHeight: NSLayoutConstraint?
    private let folderHead = NSTextField(labelWithString: "Click a drive to see its folders by size.")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let spikeNote = NSTextField(wrappingLabelWithString: "")
    private var back = NSButton()
    private var finder = NSButton()
    private let scanner = DiskScanner()

    private var vols: [Volume] = []
    private var drive: Volume?
    private var folder: String?
    private var scan: FolderScan?
    private var rows: [FolderRow] = []
    private var active = false
    private var scannedAt = Date.distantPast
    /// The sizes shown were read ahead of time (kept longer).
    private var fromPreload = false
    /// The last sizes of each folder looked at, kept in a local file.
    private var cache = FolderCache()
    /// When the rows shown come from that file, until the new scan is done.
    private var cachedAt: Date?
    private static var cacheURL: URL? { Store.dir?.appendingPathComponent("folder-sizes.json") }

    init(host: MainWindowHost) {
        self.host = host
        super.init()
        if let u = DisksPane.cacheURL, let data = try? Data(contentsOf: u),
           let kept = try? JSONDecoder().decode(FolderCache.self, from: data) { cache = kept }
        build()
    }

    private func column(_ t: NSTableView, _ id: String, _ title: String, _ width: CGFloat, flexible: Bool = false) {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.title = title
        c.width = width
        c.minWidth = flexible ? 120 : width
        c.resizingMask = flexible ? .autoresizingMask : []
        t.addTableColumn(c)
    }

    private func label(_ s: String, size: CGFloat = 15, weight: NSFont.Weight = .semibold) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: size, weight: weight)
        t.textColor = Mock.text
        return t
    }

    private func build() {
        column(drives, "on", "Monitor", 64)
        column(drives, "name", "Drive", 220, flexible: true)
        column(drives, "bar", "Used", 180)
        column(drives, "size", "Free", 190)
        drives.rowHeight = 28
        drives.usesAlternatingRowBackgroundColors = true
        drives.dataSource = self
        drives.delegate = self
        drives.allowsEmptySelection = true
        drives.setAccessibilityLabel("Drives")

        column(folders, "name", "Folder", 300, flexible: true)
        column(folders, "size", "Size", 96)
        column(folders, "bar", "Share", 140)
        column(folders, "note", "", 240)
        folders.rowHeight = 24
        // Every other row tinted, so each row is easy to tell apart.
        folders.usesAlternatingRowBackgroundColors = true
        folders.dataSource = self
        folders.delegate = self
        folders.target = self
        folders.doubleAction = #selector(openFolder)
        folders.setAccessibilityLabel("Folders by size")

        func scroll(_ t: NSTableView) -> NSScrollView {
            let s = NSScrollView()
            s.documentView = t
            s.hasVerticalScroller = true
            s.borderType = .bezelBorder
            s.translatesAutoresizingMaskIntoConstraints = false
            return s
        }
        let ds = scroll(drives), fs = scroll(folders)
        let drivesHead = label("Drives")
        let drivesNote = NSTextField(wrappingLabelWithString: "Tick a drive to monitor it: turned-off drives leave the screens, the readouts and the alerts. New drives start on.")
        back = NSButton(title: "Back", target: self, action: #selector(goBack))
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        finder = NSButton(title: "Show in Finder", target: self, action: #selector(showInFinder))
        finder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        finder.imagePosition = .imageLeading
        folderHead.font = .systemFont(ofSize: 15, weight: .semibold)
        folderHead.lineBreakMode = .byTruncatingMiddle
        folderHead.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for t in [drivesNote, status, spikeNote] {
            t.font = .systemFont(ofSize: 13)
            t.textColor = Mock.muted
        }
        let headRow = NSStackView(views: [back, folderHead, NSView(), finder])
        headRow.orientation = .horizontal
        headRow.spacing = 8
        headRow.alignment = .centerY
        headRow.views[2].setContentHuggingPriority(.init(1), for: .horizontal)
        for v in [drivesHead, drivesNote, ds, headRow, status, fs, spikeNote] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let dh = ds.heightAnchor.constraint(equalToConstant: 90)
        drivesHeight = dh
        NSLayoutConstraint.activate([
            drivesHead.topAnchor.constraint(equalTo: view.topAnchor),
            drivesHead.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drivesNote.topAnchor.constraint(equalTo: drivesHead.bottomAnchor, constant: 4),
            drivesNote.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drivesNote.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ds.topAnchor.constraint(equalTo: drivesNote.bottomAnchor, constant: 8),
            ds.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ds.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dh,
            headRow.topAnchor.constraint(equalTo: ds.bottomAnchor, constant: 18),
            headRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            status.topAnchor.constraint(equalTo: headRow.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fs.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            fs.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fs.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fs.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            spikeNote.topAnchor.constraint(equalTo: fs.bottomAnchor, constant: 10),
            spikeNote.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            spikeNote.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            spikeNote.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        updateHead()
    }

    // MARK: Showing and leaving

    func start() {
        active = true
        DiskPreloader.shared.paneShown()
        sync()
        // Nothing picked yet, or a drive's top level: take what was read
        // ahead of time.
        if folder == nil || folder == drive?.id,
           let v = vols.first(where: { $0.id == DiskPreloader.shared.mount }),
           drive == nil || drive?.id == v.id, adopt(v) { return }
        // Back to a scan that was stopped when the screen was left, or one
        // finished more than two minutes ago (an hour if read ahead).
        let keep = fromPreload ? PreloadRules.maxAge : 120
        if let d = drive, let f = folder, !(scan?.done ?? false) || Date().timeIntervalSince(scannedAt) > keep { startScan(d, f) }
        pickFirstDrive()
    }

    /// The first drive is picked for you, so folders show at once.
    private func pickFirstDrive() {
        guard active, drive == nil, !vols.isEmpty else { return }
        let i = vols.firstIndex { $0.id == "/" } ?? 0
        drives.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
    }

    /// Shows the preload's sizes for `v`, and takes it over at full speed if
    /// it is still running. False if there is nothing newer to use.
    private func adopt(_ v: Volume) -> Bool {
        let p = DiskPreloader.shared
        guard p.mount == v.id, let s = p.scan, s.done ? p.isFresh : p.running else { return false }
        if folder == v.id, scan?.done == true, (p.finishedAt ?? .distantPast) <= scannedAt, !fromPreload { return false }
        scanner.cancel()
        drive = v
        folder = v.id
        fromPreload = true
        scannedAt = p.finishedAt ?? Date()
        rows = []
        scan = s
        show(s.rows)
        if !s.done { p.lift { [weak self] s in self?.received(s) } }
        if let i = vols.firstIndex(where: { $0.id == v.id }) { drives.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        return true
    }

    /// Leaving the screen stops the scan. Finished results are kept (one
    /// list of rows), so coming back is instant.
    func stop() {
        active = false
        scanner.cancel()
        DiskPreloader.shared.paneHidden() // A preload goes back within its limit.
        if !(scan?.done ?? false) { scan = nil }
        updateHead()
    }

    func update(_ data: ViewData) {
        spikeNote.stringValue = "Sudden growth alerts: \(data.spikeText) A drive fuller than \(data.diskLimit)% also alerts. Change these in Settings."
        if active { sync() }
    }

    /// The drive list, from every drive found (turned-off ones too).
    func sync() {
        let now = host?.allVolumes ?? []
        guard now != vols else {
            drives.reloadData(forRowIndexes: IndexSet(integersIn: 0..<drives.numberOfRows), columnIndexes: IndexSet(integer: 0))
            return
        }
        let keep = drive?.id
        vols = now
        drives.reloadData()
        drivesHeight?.constant = CGFloat(min(max(vols.count, 1), 5)) * (drives.rowHeight + drives.intercellSpacing.height) + 30
        if let id = keep, let i = vols.firstIndex(where: { $0.id == id }) {
            drives.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            drive = vols[i]
        } else if keep != nil {
            // The drive went away (unplugged).
            drive = nil
            folder = nil
            scan = nil
            rows = []
            scanner.cancel()
            folders.reloadData()
            updateHead()
        }
        pickFirstDrive()
    }

    // MARK: Scanning

    private func startScan(_ v: Volume, _ path: String) {
        DiskPreloader.shared.cancel()
        fromPreload = false
        drive = v
        folder = path
        scan = FolderScan(path: path)
        rows = []
        cachedAt = nil
        if let kept = cache.scans[path] {
            cachedAt = Date(timeIntervalSince1970: kept.at)
            rows = kept.rows
        }
        folders.reloadData()
        updateHead()
        scanner.start(folder: path, mount: v.id) { [weak self] s in self?.received(s) }
    }

    private func received(_ s: FolderScan) {
        guard folder == s.path else { return }
        scan = s
        if s.done {
            scannedAt = Date()
            cachedAt = nil
            keep(s)
        }
        // The kept sizes stay on screen until the new ones are complete.
        if cachedAt == nil || s.rootError { show(s.rows) }
        updateHead()
    }

    private func keep(_ s: FolderScan) {
        cache.store(s, at: Date().timeIntervalSince1970)
        if let u = DisksPane.cacheURL, let data = try? JSONEncoder().encode(cache) {
            _ = Report.attempt("The folder sizes couldn't be saved") { try data.write(to: u, options: .atomic) }
        }
    }

    /// "Up 1.2 GB since 3 Jan at 10:12", when the folder changed.
    private func changeNote(_ r: FolderRow) -> String? {
        guard let f = folder, cachedAt == nil, let c = cache.change(in: f, r) else { return nil }
        let when = Date(timeIntervalSince1970: c.since).formatted(date: .abbreviated, time: .shortened)
        return "\(c.bytes > 0 ? "Up" : "Down") \(Format.bytes(UInt64(c.bytes.magnitude))) since \(when)"
    }

    private func show(_ new: [FolderRow]) {
        let keep = folders.selectedRow >= 0 && folders.selectedRow < rows.count ? rows[folders.selectedRow].path : nil
        rows = new
        folders.reloadData()
        if let k = keep, let i = rows.firstIndex(where: { $0.path == k }) {
            folders.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        }
        updateHead()
    }

    private func updateHead() {
        guard let d = drive, let f = folder else {
            folderHead.stringValue = vols.isEmpty ? "Reading your drives..." : "Click a drive to see its folders by size."
            status.stringValue = ""
            back.isEnabled = false
            finder.isEnabled = false
            return
        }
        folderHead.stringValue = f == d.id ? "\(d.label): folders by size" : "\(d.label): \(f)"
        back.isEnabled = FolderSizer.parent(f, root: d.id) != nil
        finder.isEnabled = true
        guard let s = scan else {
            status.stringValue = "Stopped when you left this screen."
            return
        }
        var parts: [String] = []
        if let at = cachedAt, !s.done {
            parts.append("Sizes from \(at.formatted(date: .abbreviated, time: .shortened)). Checking again...")
        } else if s.rootError {
            parts.append("This folder can't be read. macOS asks for Full Disk Access to show some folders.")
        } else if s.done {
            parts.append("\(Format.bytes(s.total)) in \(s.items.formatted()) items.")
            if fromPreload { parts.append("Read at \(scannedAt.formatted(date: .omitted, time: .shortened)).") }
            if s.stoppedEarly { parts.append("Stopped after \(s.items.formatted()) items, so the sizes are a lower bound.") }
        } else {
            parts.append("Adding up... \(Format.bytes(s.total)) in \(s.items.formatted()) items so far" + (s.current.map { ", now \($0)" } ?? "") + ".")
        }
        if s.unreadable > 0 {
            parts.append("Some folders couldn't be read; their sizes count only what could be. Full Disk Access lets the app read them.")
        }
        parts.append("Double-click a folder to open it.")
        status.stringValue = parts.joined(separator: " ")
    }

    @objc private func openFolder() {
        let r = folders.clickedRow >= 0 ? folders.clickedRow : folders.selectedRow
        guard r >= 0, r < rows.count, rows[r].canOpen, let d = drive else { return }
        startScan(d, rows[r].path)
    }

    @objc private func goBack() {
        guard let d = drive, let f = folder, let up = FolderSizer.parent(f, root: d.id) else { return }
        startScan(d, up)
    }

    @objc private func showInFinder() {
        let r = folders.selectedRow
        let path = r >= 0 && r < rows.count && rows[r].kind != .files ? rows[r].path : folder
        guard let p = path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }

    @objc private func toggleDrive(_ sender: NSButton) {
        let r = sender.tag
        guard r >= 0, r < vols.count else { return }
        let id = vols[r].id
        let on = sender.state == .on
        host?.change { $0.setVolumeMonitored(id, on) }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === drives ? vols.count : rows.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === drives else { return }
        let r = drives.selectedRow
        guard r >= 0, r < vols.count else { return }
        let v = vols[r]
        if drive?.id != v.id || folder == nil, !adopt(v) { startScan(v, v.id) }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn?.identifier.rawValue else { return nil }
        if tableView === drives {
            guard row >= 0, row < vols.count else { return nil }
            let v = vols[row]
            switch col {
            case "on":
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleDrive(_:)))
                b.tag = row
                b.state = (host?.settings.monitorsVolume(v.id) ?? true) ? .on : .off
                b.setAccessibilityLabel("Monitor \(v.label)")
                return b
            case "name": return text(tableView, col, v.label, bold: true)
            case "bar": return bar(tableView, v.usedPercent / 100, color: Mock.disk)
            default: return text(tableView, col, "\(Format.bytes(v.free)) free of \(Format.bytes(v.total))", right: true, muted: true)
            }
        }
        guard row >= 0, row < rows.count else { return nil }
        let r = rows[row]
        switch col {
        case "name":
            let name = r.kind == .package ? "\(r.name) (app or package)" : r.name
            return text(tableView, col, name, muted: r.kind == .files, bold: r.kind == .folder)
        case "size": return text(tableView, col, Format.bytes(r.bytes), right: true)
        case "bar":
            let total = Double(max(scan?.total ?? 0, 1))
            return bar(tableView, Double(r.bytes) / total, color: Mock.cpu)
        default:
            let note = changeNote(r) ?? (r.unreadable > 0 ? "Some folders couldn't be read" : "")
            return text(tableView, col, note, muted: true)
        }
    }

    private func text(_ tv: NSTableView, _ id: String, _ s: String, right: Bool = false, muted: Bool = false, bold: Bool = false) -> NSView {
        let ident = NSUserInterfaceItemIdentifier("disk." + id)
        let c: NSTableCellView
        if let reused = tv.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView {
            c = reused
        } else {
            c = NSTableCellView()
            c.identifier = ident
            let f = NSTextField(labelWithString: "")
            f.translatesAutoresizingMaskIntoConstraints = false
            f.lineBreakMode = .byTruncatingMiddle
            c.addSubview(f)
            c.textField = f
            NSLayoutConstraint.activate([
                f.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                f.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                f.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
        }
        c.textField?.stringValue = s
        c.textField?.alignment = right ? .right : .natural
        c.textField?.textColor = muted ? Mock.muted : Mock.text
        c.textField?.font = right ? .monospacedDigitSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13, weight: bold ? .semibold : .regular)
        return c
    }

    private func bar(_ tv: NSTableView, _ fraction: Double, color: NSColor) -> NSView {
        let ident = NSUserInterfaceItemIdentifier("disk.bar")
        let b = (tv.makeView(withIdentifier: ident, owner: nil) as? BarView) ?? BarView()
        b.identifier = ident
        b.fraction = fraction
        b.color = color
        return b
    }
}
