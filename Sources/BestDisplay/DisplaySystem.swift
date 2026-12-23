import AppKit
import CoreGraphics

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
                let status = CGConfigureDisplayWithDisplayMode(config, source, mode.cg, nil)
                guard status == .success else { return status }
            }
            return CGConfigureDisplayMirrorOfDisplay(config, panel, source)
        } == .success && CGDisplayMirrorsDisplay(panel) == source
    }

    static func current(_ id: CGDirectDisplayID) -> DisplayMode? {
        CGDisplayCopyDisplayMode(id).map(DisplayMode.init)
    }

    static func apply(_ mode: DisplayMode, to id: CGDirectDisplayID) -> Bool {
        let old = CGDisplayCopyDisplayMode(id)
        if old?.ioDisplayModeID == mode.id { return true }
        guard commit({ CGConfigureDisplayWithDisplayMode($0, id, mode.cg, nil) }) == .success else { return false }
        if current(id)?.id == mode.id { return true }
        if let old { _ = commit { CGConfigureDisplayWithDisplayMode($0, id, old, nil) } }
        return false
    }

    static func modes(of id: CGDirectDisplayID) -> [DisplayMode] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let raw = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
        return raw.map { DisplayMode(cg: $0) }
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
