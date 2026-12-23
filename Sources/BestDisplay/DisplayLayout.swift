import AppKit
import CoreGraphics

/// Persist by physical UUID, since virtual display IDs change after reconnect.
final class LayoutHistory {
    private let defaults: UserDefaults
    private let key = "BestDisplay.layouts"
    private var saved: [String: [String: SavedRect]] = [:]
    var online: Set<String> = []
    var pendingSince: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
           let layouts = try? JSONDecoder().decode([String: [String: SavedRect]].self, from: data) {
            saved = layouts
        }
    }

    private var layoutID: String { online.sorted().joined(separator: "|") }
    var frames: [String: CGRect]? { saved[layoutID]?.mapValues(\.rect) }

    func record(_ frames: [String: CGRect]) {
        let rects = frames.mapValues(SavedRect.init)
        guard Set(rects.keys) == online, saved[layoutID] != rects else { return }
        saved[layoutID] = rects
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: key) }
    }
}

/// A display's desktop rect in global coordinates, stored with the remembered arrangement.
struct SavedRect: Codable, Equatable {
    var x, y, width, height: Double
    init(_ r: CGRect) { x = r.minX; y = r.minY; width = r.width; height = r.height }
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

extension DisplayManager {
    func setMainDisplay(_ display: DisplayInfo) {
        guard change == nil else { return }
        guard CGDisplayIsOnline(display.id) != 0, DisplaySystem.uuid(of: display.id) == display.uuid else {
            reload()
            message = "显示器已断开。"
            return
        }
        let target = DisplaySystem.desktopDisplay(for: display.id)
        guard target != CGMainDisplayID() else { return }

        let result = DisplaySystem.moveDesktopOrigin(to: target)
        reload()
        if result != .success {
            message = "无法设为主显示器（错误 \(result.rawValue)）。"
        } else if CGMainDisplayID() == target {
            changedMain = true
            sleepLayout = nil
        } else {
            message = "macOS 未切换主显示器。"
        }
    }

    struct DesktopState {
        var uuid: String
        var source: CGDirectDisplayID
        var bounds: CGRect
        var mode: DisplayMode?
    }

    typealias DesktopLayout = [CGDirectDisplayID: DesktopState]

    func desktopLayout() -> DesktopLayout {
        Dictionary(uniqueKeysWithValues: displays.filter { CGDisplayIsOnline($0.id) != 0 }.map {
            let source = DisplaySystem.desktopDisplay(for: $0.id)
            let mode = DisplaySystem.current(source)
            return ($0.id, DesktopState(uuid: $0.uuid, source: source, bounds: CGDisplayBounds(source), mode: mode))
        })
    }

    func restoreDesktopLayout(_ layout: DesktopLayout, excludingModesOf changing: Set<CGDirectDisplayID>) {
        let changedSources = Set(changing.map(DisplaySystem.desktopDisplay(for:)))
        var desktops: [CGDirectDisplayID: CGRect] = [:]
        for (physical, state) in layout where canChange(physical, uuid: state.uuid) {
            let source = DisplaySystem.desktopDisplay(for: physical)
            desktops[source] = state.bounds
            // WindowServer can select a different mode on an unrelated display when a mirror is attached or removed.
            if !changedSources.contains(source), !changing.contains(physical), source == state.source,
               let previous = state.mode, CGDisplayCopyDisplayMode(source)?.ioDisplayModeID != previous.id,
               let mode = DisplaySystem.modes(of: source).first(where: { $0.id == previous.id }) {
                _ = DisplaySystem.apply(mode, to: source)
            }
        }
        restoreOrigins(desktops)
    }

    /// Record the arrangement while things are stable; when displays are (re)connected, wait for
    /// HiDPI to be set up again and then put the remembered arrangement back.
    func trackLayout(_ list: [DisplayInfo]) {
        guard autoAllowed else { return }
        let set = Set(list.map(\.uuid))
        if set != layouts.online {
            layouts.online = set
            layouts.pendingSince = set.count > 1 ? Date() : nil
            if set.count > 1 {
                // Don't wait for the low-frequency fallback poll after a replug.
                for delay in [2.0, 6.0, 16.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, self.layouts.online == set, self.layouts.pendingSince != nil else { return }
                        self.refresh()
                    }
                }
            }
            return
        }
        guard set.count > 1, set.count == list.count,
              list.allSatisfy({ canChange($0.id, uuid: $0.uuid) }) else { return }
        let settled = change == nil && scheduledEnables.isEmpty
            && list.allSatisfy { virtuals[$0.uuid] == nil || $0.usesVirtualHiDPI }
        if let since = layouts.pendingSince {
            let waited = Date().timeIntervalSince(since)
            guard settled, waited > 1.5 else { return }
            layouts.pendingSince = nil
            if let saved = layouts.frames {
                restoreFrames(saved)
                refreshSoon()
                return   // record on a later pass, once the move has landed
            }
        }
        if settled { layouts.record(currentFrames()) }
    }

    func currentFrames() -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for d in displays where canChange(d.id, uuid: d.uuid) {
            frames[d.uuid] = CGDisplayBounds(DisplaySystem.desktopDisplay(for: d.id))
        }
        return frames
    }

    func restoreFrames(_ frames: [String: CGRect]?) {
        guard let frames, !frames.isEmpty, Set(frames.keys) == Set(displays.map(\.uuid)) else { return }
        var bounds: [CGDirectDisplayID: CGRect] = [:]
        for d in displays {
            guard canChange(d.id, uuid: d.uuid) else { return }
            bounds[DisplaySystem.desktopDisplay(for: d.id)] = frames[d.uuid]
        }
        restoreOrigins(bounds)
    }

    private func restoreOrigins(_ desktops: [CGDirectDisplayID: CGRect]) {
        let sizes = Dictionary(uniqueKeysWithValues: desktops.keys.map { ($0, CGDisplayBounds($0).size) })
        let origins = DesktopGeometry.origins(before: desktops, sizes: sizes)
        if origins.isEmpty && !desktops.isEmpty {
            message = "屏幕布局可能重叠，已保留系统排列。"
            return
        }
        guard origins.contains(where: { CGDisplayBounds($0.key).origin != $0.value }) else { return }
        if DisplaySystem.setOrigins(origins) != .success {
            message = "macOS 未能恢复显示器排列。"
        }
    }
}
