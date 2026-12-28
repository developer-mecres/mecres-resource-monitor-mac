// GPU use and CPU temperature, read only while the user has turned them on
// in Settings and they are on screen (owner, 21 Dec). Both fail soft: when a
// Mac doesn't report a number, the reader returns nil and the app hides the
// option and says so in Settings.
//
// GPU: public IOKit, the IOAccelerator's "PerformanceStatistics". No admin
// rights needed.
//
// Temperature: macOS has no public API. On Apple silicon the die sensors are
// read through IOKit's HID event system, whose functions are private, so
// they are looked up by name with dlsym and every lookup is checked. On
// Intel, the SMC is asked for TC0P / TC0D. None of this has been seen on a
// real Mac yet (CI machines are virtual and have no sensors).

import Darwin
import Foundation
import IOKit
import MonitorCore

@MainActor
final class GPUReader {
    /// GPU busy percent of the busiest GPU; nil if none says.
    func read() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var values: [Double] = []
        var service = IOIteratorNext(it)
        while service != 0 {
            if let ref = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0),
               let stats = ref.takeRetainedValue() as? [String: Any],
               let u = GPUStats.utilization(stats) {
                values.append(u)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(it)
        }
        return GPUStats.combine(values)
    }
}

@MainActor
final class TempReader {
    // The private HID functions, as C function pointers. Every CF object
    // goes through raw pointers so nothing is retained or released twice.
    private typealias CreateFn = @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Int32
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias CopyPropertyFn = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UnsafeMutableRawPointer?
    private typealias CopyEventFn = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias FloatValueFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    private struct HID {
        let copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn
        let copyEvent: CopyEventFn
        let floatValue: FloatValueFn
        let client: UnsafeMutableRawPointer
    }

    private static let temperatureEvent: Int64 = 15 // kIOHIDEventTypeTemperature
    private static let temperatureField: Int32 = 15 << 16
    private var hid: HID?
    private var hidTried = false
    private var smc: io_connect_t = 0
    private var smcTried = false

    /// Average CPU temperature in degrees Celsius; nil if the Mac doesn't say.
    func read() -> Double? {
        if let t = readHID() { return t }
        return readSMC()
    }

    private func setUpHID() -> HID? {
        if hidTried { return hid }
        hidTried = true
        guard let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        // The library stays loaded (IOKit is linked anyway); no dlclose.
        guard let c = dlsym(lib, "IOHIDEventSystemClientCreate"),
              let m = dlsym(lib, "IOHIDEventSystemClientSetMatching"),
              let s = dlsym(lib, "IOHIDEventSystemClientCopyServices"),
              let p = dlsym(lib, "IOHIDServiceClientCopyProperty"),
              let e = dlsym(lib, "IOHIDServiceClientCopyEvent"),
              let f = dlsym(lib, "IOHIDEventGetFloatValue") else { return nil }
        let create = unsafeBitCast(c, to: CreateFn.self)
        let setMatching = unsafeBitCast(m, to: SetMatchingFn.self)
        guard let client = create(nil) else { return nil }
        // Apple's vendor page 0xff00, usage 5: temperature sensors.
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as NSDictionary
        _ = setMatching(client, Unmanaged.passUnretained(matching).toOpaque())
        // The client lives as long as the app; it is created at most once.
        hid = HID(copyServices: unsafeBitCast(s, to: CopyServicesFn.self), copyProperty: unsafeBitCast(p, to: CopyPropertyFn.self),
                  copyEvent: unsafeBitCast(e, to: CopyEventFn.self), floatValue: unsafeBitCast(f, to: FloatValueFn.self), client: client)
        return hid
    }

    private func readHID() -> Double? {
        guard let h = setUpHID(), let raw = h.copyServices(h.client) else { return nil }
        let services = Unmanaged<CFArray>.fromOpaque(raw).takeRetainedValue()
        let product = "Product" as NSString
        var sensors: [(name: String, celsius: Double)] = []
        for i in 0..<CFArrayGetCount(services) {
            guard let svc = CFArrayGetValueAtIndex(services, i) else { continue }
            var name = ""
            if let p = h.copyProperty(svc, Unmanaged.passUnretained(product).toOpaque()) {
                let obj = Unmanaged<AnyObject>.fromOpaque(p).takeRetainedValue()
                name = (obj as? String) ?? ""
            }
            guard let ev = h.copyEvent(svc, TempReader.temperatureEvent, 0, 0) else { continue }
            let v = h.floatValue(ev, TempReader.temperatureField)
            Unmanaged<AnyObject>.fromOpaque(ev).release()
            sensors.append((name, v))
        }
        return Thermal.cpuAverage(sensors)
    }

    // MARK: Intel: the SMC

    // SMCKeyData_t is 80 bytes: key at 0, keyInfo.dataSize at 28,
    // keyInfo.dataType at 32, result at 40, data8 (the command) at 42,
    // bytes at 48.
    private static let smcSize = 80

    private func readSMC() -> Double? {
        if !smcTried {
            smcTried = true
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            guard service != 0 else { return nil }
            var conn: io_connect_t = 0
            let r = IOServiceOpen(service, mach_task_self_, 0, &conn)
            IOObjectRelease(service)
            guard r == KERN_SUCCESS else { return nil }
            smc = conn
        }
        guard smc != 0 else { return nil }
        for key in ["TC0P", "TC0D", "TC0E", "TC0F"] {
            if let t = smcRead(key), Thermal.plausible(t) { return t }
        }
        return nil
    }

    private func smcCall(_ input: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: TempReader.smcSize)
        var outSize = TempReader.smcSize
        let r = input.withUnsafeBytes { inp in
            out.withUnsafeMutableBytes { o in
                IOConnectCallStructMethod(smc, 2, inp.baseAddress, TempReader.smcSize, o.baseAddress, &outSize)
            }
        }
        guard r == KERN_SUCCESS, outSize == TempReader.smcSize, out[40] == 0 else { return nil }
        return out
    }

    private func smcRead(_ key: String) -> Double? {
        var info = [UInt8](repeating: 0, count: TempReader.smcSize)
        info.withUnsafeMutableBytes { $0.storeBytes(of: Thermal.fourCC(key), toByteOffset: 0, as: UInt32.self) }
        info[42] = 9 // kSMCGetKeyInfo
        guard let ki = smcCall(info) else { return nil }
        let size = ki.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
        let type = ki.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: UInt32.self) }
        guard type == Thermal.fourCC("sp78"), size == 2 else { return nil }
        var read = [UInt8](repeating: 0, count: TempReader.smcSize)
        read.withUnsafeMutableBytes {
            $0.storeBytes(of: Thermal.fourCC(key), toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
        }
        read[42] = 5 // kSMCReadKey
        guard let v = smcCall(read) else { return nil }
        return Thermal.sp78(v[48], v[49])
    }
}
