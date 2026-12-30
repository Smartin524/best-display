import CoreGraphics
import Foundation
import IOKit

/// The monitor's own backlight setting, in the monitor's units.
struct HardwareBrightness: Equatable {
    var current: Int
    var maximum: Int
    var fraction: Double { min(max(Double(current) / Double(max(maximum, 1)), 0), 1) }
    func level(_ fraction: Double) -> Int { Int((min(max(fraction, 0), 1) * Double(maximum)).rounded()) }
}

protocol MonitorControl {
    /// Nil when the monitor gives no valid answer. Both calls block; keep them off the main thread.
    func readBrightness(_ identity: DisplayIdentity) -> HardwareBrightness?
    func writeBrightness(_ level: Int, to identity: DisplayIdentity) -> Bool
    func readInput(_ identity: DisplayIdentity) -> Int?
    func readInputList(_ identity: DisplayIdentity) -> [Int]
    func writeInput(_ input: Int, to identity: DisplayIdentity) -> Bool
}

/// DDC/CI messages.
enum DDC {
    static let address: UInt32 = 0x37
    static let host: UInt32 = 0x51
    static let replyLength = 11
    static let brightness: UInt8 = 0x10

    static func sealed(_ body: [UInt8]) -> [UInt8] {
        body + [body.reduce(UInt8(address << 1) ^ UInt8(host), ^)]
    }
    static func query(_ control: UInt8) -> [UInt8] { sealed([0x82, 0x01, control]) }
    static func command(_ control: UInt8, _ value: Int) -> [UInt8] {
        let value = UInt16(clamping: value)
        return sealed([0x84, 0x03, control, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// A monitor that isn't ready sends an empty message padded with an old one, so check everything.
    static func parse(_ reply: [UInt8], _ control: UInt8) -> (maximum: Int, current: Int)? {
        guard reply.count == replyLength, reply[0] == 0x6E, reply[1] == 0x88, reply[2] == 0x02,
              reply[3] == 0, reply[4] == control,
              reply.dropLast().reduce(UInt8(0x50), ^) == reply[10] else { return nil }
        return (Int(reply[6]) << 8 | Int(reply[7]), Int(reply[8]) << 8 | Int(reply[9]))
    }
}

/// Talks to external monitors over the display cable on Apple silicon.
struct DDCMonitorControl: MonitorControl {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private static let calls: (create: Create, read: Transfer, write: Transfer, edid: CopyEDID)? = {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let create = dlsym(library, "IOAVServiceCreateWithService"),
              let read = dlsym(library, "IOAVServiceReadI2C"),
              let write = dlsym(library, "IOAVServiceWriteI2C"),
              let edid = dlsym(library, "IOAVServiceCopyEDID") else { return nil }
        return (unsafeBitCast(create, to: Create.self), unsafeBitCast(read, to: Transfer.self),
                unsafeBitCast(write, to: Transfer.self), unsafeBitCast(edid, to: CopyEDID.self))
    }()

    /// The cable that leads to exactly this monitor; nil if two inputs can't be told apart.
    private func service(for identity: DisplayIdentity) -> CFTypeRef? {
        guard let calls = Self.calls else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator)
                == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [CFTypeRef] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            guard location as? String == "External",
                  let service = calls.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            var data: Unmanaged<CFData>?
            guard calls.edid(service, &data) == kIOReturnSuccess,
                  let edid = data?.takeRetainedValue() as Data?, Self.matches([UInt8](edid), identity) else { continue }
            found.append(service)
        }
        return found.count == 1 ? found[0] : nil
    }

    static func matches(_ edid: [UInt8], _ identity: DisplayIdentity) -> Bool {
        guard edid.count >= 16 else { return false }
        let vendor = UInt32(edid[8]) << 8 | UInt32(edid[9])
        let model = UInt32(edid[10]) | UInt32(edid[11]) << 8
        let serial = (0..<4).reduce(UInt32(0)) { $0 | UInt32(edid[12 + $1]) << UInt32(8 * $1) }
        return (vendor, model, serial) == (identity.vendor, identity.model, identity.serial)
    }

    /// Monitors miss single messages, so each one is sent twice.
    private func send(_ message: [UInt8], to service: CFTypeRef) -> Bool {
        guard let calls = Self.calls else { return false }
        var ok = false
        for _ in 0..<2 {
            var bytes = message
            ok = calls.write(service, DDC.address, DDC.host, &bytes, UInt32(bytes.count)) == kIOReturnSuccess || ok
            usleep(20_000)
        }
        return ok
    }

    private func ask<T>(_ message: [UInt8], length: Int, service: CFTypeRef, parse: ([UInt8]) -> T?) -> T? {
        guard let calls = Self.calls else { return nil }
        for _ in 0..<3 {
            guard send(message, to: service) else { return nil }
            usleep(30_000)
            var reply = [UInt8](repeating: 0, count: length)
            let status = calls.read(service, DDC.address, DDC.host, &reply, UInt32(reply.count))
            usleep(40_000)
            if status == kIOReturnSuccess, let value = parse(reply) { return value }
        }
        return nil
    }

    private func value(_ control: UInt8, of identity: DisplayIdentity) -> (maximum: Int, current: Int)? {
        guard let service = service(for: identity) else { return nil }
        return ask(DDC.query(control), length: DDC.replyLength, service: service) { DDC.parse($0, control) }
    }

    func readBrightness(_ identity: DisplayIdentity) -> HardwareBrightness? {
        guard let value = value(DDC.brightness, of: identity), value.maximum > 0, value.current <= value.maximum else { return nil }
        return HardwareBrightness(current: value.current, maximum: value.maximum)
    }

    /// Only the low byte counts; some monitors put unrelated data in the high one.
    func readInput(_ identity: DisplayIdentity) -> Int? {
        value(DDC.input, of: identity).map { $0.current & 0xFF }.flatMap { $0 > 0 ? $0 : nil }
    }

    func readInputList(_ identity: DisplayIdentity) -> [Int] {
        guard let service = service(for: identity) else { return [] }
        var text: [UInt8] = []
        while text.count < 2000 {
            let offset = text.count
            guard let part = ask(DDC.capabilitiesQuery(offset), length: 38, service: service, parse: {
                DDC.capabilitiesPart($0, offset: offset)
            }), !part.isEmpty else { break }
            text += part
        }
        return DDC.inputs(in: String(decoding: text, as: UTF8.self))
    }

    func writeInput(_ input: Int, to identity: DisplayIdentity) -> Bool {
        guard let service = service(for: identity) else { return false }
        return send(DDC.command(DDC.input, input), to: service)
    }

    func writeBrightness(_ level: Int, to identity: DisplayIdentity) -> Bool {
        guard let service = service(for: identity) else { return false }
        defer { usleep(30_000) }
        return send(DDC.command(DDC.brightness, level), to: service)
    }
}

/// Keeps slow monitor traffic off the main thread, one message at a time. While a slider moves only
/// the newest level is sent.
final class MonitorLink {
    private let control: MonitorControl
    private let queue = DispatchQueue(label: "BestDisplay.monitor", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: [String: Int] = [:]

    init(_ control: MonitorControl) { self.control = control }

    func read(_ identity: DisplayIdentity, then done: @escaping (HardwareBrightness?) -> Void) {
        queue.async { [control] in
            let value = control.readBrightness(identity)
            DispatchQueue.main.async { done(value) }
        }
    }

    /// The list takes about a second to read, so ask for it only once per monitor.
    func readInputs(_ identity: DisplayIdentity, list: Bool, then done: @escaping (Int?, [Int]) -> Void) {
        queue.async { [control] in
            let current = control.readInput(identity)
            let options = list && current != nil ? control.readInputList(identity) : []
            DispatchQueue.main.async { done(current, options) }
        }
    }

    func writeInput(_ input: Int, identity: DisplayIdentity, then done: @escaping (Bool) -> Void) {
        queue.async { [control] in
            let sent = control.writeInput(input, to: identity)
            DispatchQueue.main.async { done(sent) }
        }
    }

    func write(_ level: Int, uuid: String, identity: DisplayIdentity) {
        lock.withLock { pending[uuid] = level }
        queue.async { [self] in
            guard let level = lock.withLock({ pending.removeValue(forKey: uuid) }) else { return }
            _ = control.writeBrightness(level, to: identity)
        }
    }
}

extension DisplayManager {
    /// Ask each new external monitor whether it takes brightness commands. One that has just woken
    /// may not answer yet, so try a few times.
    func findHardwareBrightness(_ list: [DisplayInfo]) {
        guard let monitorLink else { return }
        let online = Set(list.map(\.uuid))
        hardware = hardware.filter { online.contains($0.key) }
        brightnessProbes = brightnessProbes.filter { online.contains($0.key) }
        for d in list where !d.isBuiltin && hardware[d.uuid] == nil && d.identity.vendor != VirtualFactory.vendor {
            let tries = brightnessProbes[d.uuid] ?? []
            guard tries.count < 3, tries.last.map({ Date().timeIntervalSince($0) > 5 }) ?? true else { continue }
            brightnessProbes[d.uuid] = tries + [Date()]
            monitorLink.read(d.identity) { [weak self] value in
                guard let self, let value, self.displays.contains(where: { $0.uuid == d.uuid }) else { return }
                self.hardware[d.uuid] = value
                self.dropSoftwareDimming(d.uuid)
                self.findInputs(d)
            }
        }
    }

    /// Pick up changes made with the monitor's own buttons.
    func rereadHardwareBrightness() {
        for d in displays where hardware[d.uuid] != nil {
            confirmHardware(d, warn: false)
            findInputs(d)
        }
    }

    func setHardware(_ fraction: Double, for info: DisplayInfo, finished: Bool) {
        guard var value = hardware[info.uuid], let monitorLink else { return }
        let level = value.level(fraction)
        if level != value.current {
            value.current = level
            hardware[info.uuid] = value
            brightnessEdits[info.uuid, default: 0] += 1
            monitorLink.write(level, uuid: info.uuid, identity: info.identity)
        }
        if finished { confirmHardware(info, warn: true) }
    }

    private func confirmHardware(_ info: DisplayInfo, warn: Bool) {
        let edit = brightnessEdits[info.uuid, default: 0]
        monitorLink?.read(info.identity) { [weak self] value in
            guard let self, self.hardware[info.uuid] != nil, self.brightnessEdits[info.uuid, default: 0] == edit else { return }
            if let value { self.hardware[info.uuid] = value }
            else if warn { self.message = "显示器没有响应亮度调节。" }
        }
    }
}
