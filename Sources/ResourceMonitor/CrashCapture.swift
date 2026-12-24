// Writes a small crash file when the app dies, for TelemetrySender to send
// on the next launch (see docs/TELEMETRY.md). Nothing is sent at crash time.
//
// Two ways in:
// - Uncaught Objective-C exceptions: the handler runs as normal code, so it
//   uses Foundation, scrubs the message and writes JSON.
// - Fatal signals (SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE; Swift
//   runtime traps arrive as SIGTRAP or SIGILL): the handler may only use
//   async-signal-safe calls. It allocates nothing, takes no lock and uses no
//   Swift strings or arrays: every buffer is made once in install(), and
//   the file is built byte by byte with FixedWriter, then written with
//   open/write/close/rename. Then the default action is restored and the
//   signal raised again, so macOS's own crash report still happens.
//
// Thread safety: the state below is written once in install(), on the main
// thread, before any handler is installed. After that, handlers only read
// it, except for two aligned Int32 flags.

import Darwin
import Foundation
import MachO
import MonitorCore

final class CrashState: @unchecked Sendable {
    static let shared = CrashState()

    static let pathCap = 1024
    static let fileCap = 4096
    static let identCap = 48
    static let frameCap = 34

    /// 1 while sharing is on and a Sentry key is built in.
    let enabled = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    /// 0 idle; 1 a signal handler is writing; 2 the exception handler
    /// already wrote this crash.
    let busy = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    /// crashes/ folder with a trailing slash, as bytes, and its length.
    let dir = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.pathCap)
    let dirLen = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let release = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.identCap)
    let releaseLen = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let osVersion = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.identCap)
    let osVersionLen = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// Start and size of the app binary's __TEXT, for frame offsets.
    let image = UnsafeMutablePointer<UInt>.allocate(capacity: 2)
    let tmpPath = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.pathCap + 64)
    let finalPath = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.pathCap + 64)
    let file = UnsafeMutablePointer<UInt8>.allocate(capacity: CrashState.fileCap)
    let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: CrashState.frameCap)

    private init() {
        enabled.pointee = 0
        busy.pointee = 0
        dirLen.pointee = 0
        releaseLen.pointee = 0
        osVersionLen.pointee = 0
        image[0] = 0
        image[1] = 0
    }
}

enum CrashCapture {
    static let signals: [Int32] = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE]

    static func crashDir(_ dataDir: URL?) -> URL? {
        dataDir?.appendingPathComponent("crashes", isDirectory: true)
    }

    /// Call once, early, on the main thread. Writing stays off until
    /// setEnabled(true).
    static func install(dataDir: URL?, app: AppInfo) {
        let s = CrashState.shared
        guard s.dirLen.pointee == 0 else { return } // Already installed.
        if let d = crashDir(dataDir) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let bytes = Array(d.path.utf8) + [UInt8(ascii: "/")]
            if bytes.count < CrashState.pathCap, !bytes.contains(0) {
                copy(bytes, to: s.dir)
                s.dirLen.pointee = bytes.count
            }
        }
        let rel = Array(app.version.utf8.prefix(CrashState.identCap))
        copy(rel, to: s.release)
        s.releaseLen.pointee = rel.count
        let os = Array(app.osVersion.utf8.prefix(CrashState.identCap))
        copy(os, to: s.osVersion)
        s.osVersionLen.pointee = os.count
        let (base, size) = mainImageText()
        s.image[0] = base
        s.image[1] = size

        NSSetUncaughtExceptionHandler(mrmUncaughtException)
        for sig in signals {
            var sa = sigaction()
            sa.__sigaction_u.__sa_handler = mrmCrashSignal
            sa.sa_mask = 0
            sa.sa_flags = 0
            sigaction(sig, &sa, nil)
        }
    }

    /// The main thread hangs. Written for the next start to send. Runs on the
    /// guard's thread, whose own calls say nothing, so there are no frames.
    static func writeHang() {
        write(kind: "hang", message: "The window stopped responding", frames: [], name: "hang")
    }

    /// An exception AppKit caught: the app goes on, and it is reported at the
    /// next start like one it didn't survive. Main thread only.
    static func writeCaught(_ e: NSException) {
        write(kind: "objc_exception", message: Scrub.text("\(e.name.rawValue): \(e.reason ?? "")"),
              frames: frameStrings(e.callStackReturnAddresses.map { $0.uintValue }), name: "caught")
    }

    /// Writes one crash file with ordinary code. True when it was written.
    @discardableResult
    static func write(kind: String, message: String, frames: [String], name: String) -> Bool {
        let s = CrashState.shared
        guard s.enabled.pointee != 0, s.dirLen.pointee > 0 else { return false }
        func text(_ p: UnsafeMutablePointer<UInt8>, _ n: Int) -> String { String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self) }
        let at = Int64(max(Date().timeIntervalSince1970, 0))
        let report = CrashReport(kind: kind, message: message, frames: frames, release: text(s.release, s.releaseLen.pointee),
                                 osVersion: text(s.osVersion, s.osVersionLen.pointee), at: at)
        let url = URL(fileURLWithPath: text(s.dir, s.dirLen.pointee) + "crash-\(at)-\(name).json")
        return (try? report.toJSON().write(to: url, options: .atomic)) != nil
    }

    static func setEnabled(_ on: Bool) {
        CrashState.shared.enabled.pointee = on ? 1 : 0
    }

    private static func copy(_ bytes: [UInt8], to p: UnsafeMutablePointer<UInt8>) {
        for (i, b) in bytes.enumerated() { p[i] = b }
    }

    /// Where the app binary is loaded and how big its code is, read from
    /// its Mach-O load commands.
    static func mainImageText() -> (UInt, UInt) {
        guard let h = _dyld_get_image_header(0) else { return (0, 0) }
        let raw = UnsafeRawPointer(h)
        let header = raw.load(as: mach_header_64.self)
        guard header.magic == UInt32(MH_MAGIC_64) else { return (0, 0) }
        var p = raw + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.ncmds {
            let lc = p.load(as: load_command.self)
            if lc.cmd == UInt32(LC_SEGMENT_64) {
                var seg = p.load(as: segment_command_64.self)
                let isText = withUnsafeBytes(of: &seg.segname) { b in
                    b.starts(with: "__TEXT".utf8) && b[6] == 0
                }
                if isText { return (UInt(bitPattern: raw), UInt(seg.vmsize)) }
            }
            guard lc.cmdsize > 0 else { break }
            p += Int(lc.cmdsize)
        }
        return (0, 0)
    }

    /// Return addresses as "0x.." offsets in the app binary, "other" outside it.
    static func frameStrings(_ addrs: [UInt]) -> [String] {
        let s = CrashState.shared
        return addrs.prefix(CrashReport.maxFrames).map { a in
            FixedWriter.offset(of: a, base: s.image[0], size: s.image[1]).map { "0x" + String($0, radix: 16) } ?? "other"
        }
    }
}

// MARK: Uncaught Objective-C exceptions

private func mrmUncaughtException(_ e: NSException) {
    let s = CrashState.shared
    guard s.busy.pointee == 0 else { return }
    let frames = CrashCapture.frameStrings(e.callStackReturnAddresses.map { $0.uintValue })
    if CrashCapture.write(kind: "objc_exception", message: Scrub.text("\(e.name.rawValue): \(e.reason ?? "")"), frames: frames, name: "exception") {
        // The abort() that follows must not write a second file.
        s.busy.pointee = 2
    }
}

// MARK: Fatal signals (async-signal-safe only)

private func mrmCrashSignal(_ sig: Int32) {
    let s = CrashState.shared
    let state = s.busy.pointee
    if state == 1 {
        // Another thread is writing its file. Returning re-runs the fault
        // (or abort raises again) until that thread restores the default
        // action and the process ends.
        return
    }
    if state == 0 {
        s.busy.pointee = 1
        if s.enabled.pointee != 0, s.dirLen.pointee > 0 { mrmWriteSignalFile(sig, s) }
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

private func mrmSignalName(_ sig: Int32) -> StaticString {
    switch sig {
    case SIGSEGV: return "SIGSEGV"
    case SIGBUS: return "SIGBUS"
    case SIGILL: return "SIGILL"
    case SIGTRAP: return "SIGTRAP"
    case SIGABRT: return "SIGABRT"
    case SIGFPE: return "SIGFPE"
    default: return "SIGNAL"
    }
}

private func mrmWriteSignalFile(_ sig: Int32, _ s: CrashState) {
    let at = Int64(time(nil))

    // crashes/crash-<at>-<sig>.tmp, renamed to .json once complete.
    var tmp = FixedWriter(s.tmpPath, cap: CrashState.pathCap + 63)
    tmp.put(s.dir, s.dirLen.pointee)
    tmp.put("crash-")
    tmp.decimal(at)
    tmp.put("-")
    tmp.decimal(Int64(sig))
    tmp.put(".tmp")
    tmp.byte(0)
    var fin = FixedWriter(s.finalPath, cap: CrashState.pathCap + 63)
    fin.put(s.dir, s.dirLen.pointee)
    fin.put("crash-")
    fin.decimal(at)
    fin.put("-")
    fin.decimal(Int64(sig))
    fin.put(".json")
    fin.byte(0)
    guard !tmp.overflowed, !fin.overflowed else { return }

    var w = FixedWriter(s.file, cap: CrashState.fileCap)
    w.put("{\"kind\":\"signal\",\"message\":\"")
    w.put(mrmSignalName(sig))
    w.put("\",\"location\":null,\"code\":")
    w.decimal(Int64(sig))
    w.put(",\"offset\":null,\"frames\":[")
    let n = Int(backtrace(s.frames, Int32(CrashState.frameCap)))
    var written = 0
    var i = 1 // Frame 0 is this handler.
    while i < n && written < CrashReport.maxFrames {
        let a = UInt(bitPattern: s.frames[i])
        if written > 0 { w.put(",") }
        w.put("\"")
        if let off = FixedWriter.offset(of: a, base: s.image[0], size: s.image[1]) {
            w.hex(UInt64(off))
        } else {
            w.put("other")
        }
        w.put("\"")
        written += 1
        i += 1
    }
    w.put("],\"release\":\"")
    w.put(s.release, s.releaseLen.pointee)
    w.put("\",\"os_version\":\"")
    w.put(s.osVersion, s.osVersionLen.pointee)
    w.put("\",\"at\":")
    w.decimal(at)
    w.put("}")
    guard !w.overflowed else { return }

    let tmpC = UnsafeMutableRawPointer(s.tmpPath).assumingMemoryBound(to: CChar.self)
    let finC = UnsafeMutableRawPointer(s.finalPath).assumingMemoryBound(to: CChar.self)
    let fd = open(tmpC, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { return }
    var off = 0
    var ok = true
    while off < w.count {
        let r = write(fd, s.file + off, w.count - off)
        if r <= 0 {
            ok = false
            break
        }
        off += r
    }
    close(fd)
    if ok {
        rename(tmpC, finC)
    } else {
        unlink(tmpC)
    }
}
