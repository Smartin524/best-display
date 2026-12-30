import AppKit
import CoreGraphics
import IOKit

/// All WindowServer changes are session-only. Cancel incomplete transactions.
enum DisplaySystem {
    static func commit(_ body: (CGDisplayConfigRef) -> CGError) -> CGError {
        var config: CGDisplayConfigRef?
        let result = CGBeginDisplayConfiguration(&config)
        guard result == .success, let config else { return result == .success ? .failure : result }
        let status = body(config)
        guard status == .success else {
            CGCancelDisplayConfiguration(config)
            return status
        }
        return CGCompleteDisplayConfiguration(config, .forSession)
    }

    private typealias SetEnabled = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError
    /// Private CoreGraphics call; the only way to detach a display without unplugging it.
    private static let configureEnabled: SetEnabled? = {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        return dlsym(handle, "CGSConfigureDisplayEnabled").map { unsafeBitCast($0, to: SetEnabled.self) }
    }()

    static func setEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) -> CGError {
        guard let configureEnabled else { return .notImplemented }
        return commit { configureEnabled($0, id, enabled) }
    }

    /// How each monitor is connected. Entries that can't be told apart are left out.
    static func connections() -> [MonitorPort: Connection] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateDisplayPort"),
                                           &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var found: [MonitorPort: Set<Connection>] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard property("Active") as? Bool == true,
                  let port = property("ParentPortTypeDescription") as? String,
                  let data = property("Metadata") as? [String: Any],
                  let model = data["ProductID"] as? NSNumber,
                  let serial = data["SerialNumber"] as? NSNumber else { continue }
            found[MonitorPort(model: model.uint32Value, serial: serial.uint32Value), default: []]
                .insert(Connection(type: port, product: data["ProductName"] as? String))
        }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    struct Connection: Hashable {
        var type: String       // "HDMI", "USB-C"
        var product: String?
    }

    struct MonitorPort: Hashable {
        var model: UInt32
        var serial: UInt32
    }

    static func setOrigins(_ origins: [CGDirectDisplayID: CGPoint]) -> CGError {
        commit { config in
            for (id, point) in origins {
                let result = CGConfigureDisplayOrigin(config, id, Int32(point.x), Int32(point.y))
                if result != .success { return result }
            }
            return .success
        }
    }

    static func mirror(_ panel: CGDirectDisplayID, to source: CGDirectDisplayID, mode: DisplayMode? = nil) -> Bool {
        commit { config in
            if let mode {
                let status = configure(config, source, mode)
                guard status == .success else { return status }
            }
            return CGConfigureDisplayMirrorOfDisplay(config, panel, source)
        } == .success && CGDisplayMirrorsDisplay(panel) == source
    }

    /// CGDisplayIsOnline returns -1, not 0, for a display that no longer exists.
    static func isOnline(_ id: CGDirectDisplayID) -> Bool { CGDisplayIsOnline(id) == 1 }

    static func current(_ id: CGDirectDisplayID) -> DisplayMode? {
        CGDisplayCopyDisplayMode(id).map(DisplayMode.init)
    }

    static func apply(_ mode: DisplayMode, to id: CGDirectDisplayID) -> Bool {
        let old = CGDisplayCopyDisplayMode(id)
        if old?.ioDisplayModeID == mode.id { return true }
        guard commit({ configure($0, id, mode) }) == .success else { return false }
        if current(id)?.id == mode.id { return true }
        if let old { _ = commit { CGConfigureDisplayWithDisplayMode($0, id, old, nil) } }
        return false
    }

    static func modes(of id: CGDirectDisplayID) -> [DisplayMode] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let raw = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
        let listed = raw.map { DisplayMode(cg: $0) }
        return listed.isEmpty ? [] : listed + hiddenModes(of: id, excluding: Set(listed.map(\.id)))
    }

    private typealias ModeCount = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> CGError
    private typealias DescribeMode = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutableRawPointer, Int32) -> CGError
    private typealias ConfigureMode = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Int32) -> CGError
    private static let modeCalls: (ModeCount, DescribeMode, ConfigureMode)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let count = dlsym(library, "CGSGetNumberOfDisplayModes"),
              let describe = dlsym(library, "CGSGetDisplayModeDescriptionOfLength"),
              let configure = dlsym(library, "SLSConfigureDisplayMode") else { return nil }
        return (unsafeBitCast(count, to: ModeCount.self), unsafeBitCast(describe, to: DescribeMode.self),
                unsafeBitCast(configure, to: ConfigureMode.self))
    }()

    /// Extra Retina sizes of external monitors. Built-in and our own virtual displays already list all of theirs.
    private static func hiddenModes(of id: CGDirectDisplayID, excluding listed: Set<Int32>) -> [DisplayMode] {
        guard CGDisplayIsBuiltin(id) == 0, CGDisplayVendorNumber(id) != VirtualFactory.vendor,
              let (count, describe, _) = modeCalls else { return [] }
        var total: Int32 = 0
        guard count(id, &total) == .success, total > 0 else { return [] }
        return (0..<min(total, 2000)).compactMap { number in
            guard !listed.contains(number) else { return nil }
            var bytes = [UInt8](repeating: 0, count: DisplayMode.descriptionLength)
            guard describe(id, number, &bytes, Int32(bytes.count)) == .success else { return nil }
            return DisplayMode(hidden: bytes, number: number)
        }
    }

    private static func configure(_ config: CGDisplayConfigRef, _ id: CGDirectDisplayID, _ mode: DisplayMode) -> CGError {
        if let cg = mode.cg { return CGConfigureDisplayWithDisplayMode(config, id, cg, nil) }
        guard let (_, _, configure) = modeCalls else { return .notImplemented }
        return configure(config, id, mode.id)
    }

    static func uuid(of id: CGDirectDisplayID) -> String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let s = CFUUIDCreateString(nil, u) as String? else { return "display-\(id)" }
        return s
    }

    /// Move the source of a mirror group as a unit. Moving the mirrored panel detaches it.
    static func desktopDisplay(for id: CGDirectDisplayID) -> CGDirectDisplayID {
        let source = CGDisplayMirrorsDisplay(id)
        return source == kCGNullDirectDisplay ? id : source
    }

    static func onlineDisplays() -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    static func moveDesktopOrigin(to target: CGDirectDisplayID) -> CGError {
        var count: UInt32 = 0
        var result = CGGetActiveDisplayList(0, nil, &count)
        guard result == .success else { return result }
        var active = [CGDirectDisplayID](repeating: 0, count: Int(count))
        result = CGGetActiveDisplayList(count, &active, &count)
        guard result == .success else { return result }
        let desktops = active.prefix(Int(count)).filter { desktopDisplay(for: $0) == $0 }
        guard desktops.contains(target) else { return .invalidOperation }

        let offset = CGDisplayBounds(target).origin
        return setOrigins(Dictionary(uniqueKeysWithValues: desktops.map { id in
            let origin = CGDisplayBounds(id).origin
            return (id, CGPoint(x: origin.x - offset.x, y: origin.y - offset.y))
        }))
    }
}
