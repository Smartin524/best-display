import AppKit
import CoreGraphics

/// Rotation as System Settings does it, through the framework behind its Displays page. macOS
/// remembers the direction for each monitor, so the app doesn't store it.
enum DisplayRotation {
    static let angles = [0, 90, 180, 270]
    /// Which way to turn the monitor itself. At 90° the bottom of the picture is on the panel's right.
    static func label(_ angle: Int) -> String {
        switch angle {
        case 0: "标准"
        case 90: "90°（显示器顺时针转）"
        case 270: "270°（显示器逆时针转）"
        default: "\(angle)°"
        }
    }

    static func angle(of id: CGDirectDisplayID) -> Int { Int(CGDisplayRotation(id).rounded()) % 360 }

    private static func display(_ id: CGDirectDisplayID) -> NSObject? {
        guard dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY) != nil,
              let type = NSClassFromString("MPDisplayMgr") as? NSObject.Type else { return nil }
        let manager = type.init()
        guard manager.responds(to: Selector(("displays"))),
              let list = manager.value(forKey: "displays") as? [NSObject] else { return nil }
        return list.first {
            $0.responds(to: Selector(("displayID"))) && ($0.value(forKey: "displayID") as? NSNumber)?.uint32Value == id
        }
    }

    static func available(_ id: CGDirectDisplayID) -> Bool {
        guard let display = display(id), display.responds(to: Selector(("setOrientation:"))),
              display.responds(to: Selector(("canChangeOrientation"))) else { return false }
        return (display.value(forKey: "canChangeOrientation") as? NSNumber)?.boolValue == true
    }

    static func set(_ angle: Int, on id: CGDirectDisplayID) -> Bool {
        let selector = Selector(("setOrientation:"))
        guard angles.contains(angle), let display = display(id), display.responds(to: selector) else { return false }
        typealias Setter = @convention(c) (NSObject, Selector, Int32) -> Void
        unsafeBitCast(display.method(for: selector), to: Setter.self)(display, selector, Int32(angle))
        return true
    }
}

extension DisplayManager {
    func canRotate(_ info: DisplayInfo) -> Bool { info.canRotate && !info.usesVirtualHiDPI }

    /// Turn the picture, then ask: a sideways screen is hard to use, so no answer means turn it back.
    func rotate(_ info: DisplayInfo, to angle: Int) {
        let previous = info.rotation
        guard angle != previous, canRotate(info) else { return }
        turn(info, to: angle) { [weak self] turned in
            guard let self else { return }
            guard turned else {
                self.message = "macOS 未能旋转 \(info.title)。"
                return
            }
            guard !Self.confirmRotation(info.title) else { return }
            guard let now = self.displays.first(where: { $0.uuid == info.uuid }) else { return }
            self.turn(now, to: previous) { back in
                if !back { self.message = "未能恢复方向，请在系统设置的“显示器”里调整。" }
            }
        }
    }

    /// macOS may pick another size after turning, so put the chosen scale back before finishing.
    private func turn(_ info: DisplayInfo, to angle: Int, then done: @escaping (Bool) -> Void) {
        guard change == nil, canChange(info.id, uuid: info.uuid) else { return done(false) }
        let layout = desktopLayout()
        let wanted = info.hiDPIActive ? info.current : nil
        guard DisplayRotation.set(angle, on: info.id) else { return done(false) }
        let operation = ScalingChange(info.uuid)
        change = operation
        Task { @MainActor [weak self, weak operation] in
            var last: Int32?
            var switches = 0
            var turned = false
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, let operation, self.change === operation else { return done(false) }
                guard self.canChange(info.id, uuid: info.uuid) else { break }
                let current = DisplaySystem.current(info.id)
                defer { last = current?.id }
                turned = DisplayRotation.angle(of: info.id) == angle
                guard turned, let current, current.id == last else { continue }
                self.invalidate()
                if let wanted, switches < 3 {
                    let now = self.catalog.info(id: info.id, uuid: info.uuid, virtualID: nil, aspect: .panel)
                    let size = DisplayPolicy.oriented((wanted.width, wanted.height), like: (now.nativeWidth, now.nativeHeight))
                    if let mode = self.nativeMode(for: now, size: size, refresh: wanted.refresh), mode.id != current.id {
                        switches += 1
                        _ = DisplaySystem.apply(mode, to: info.id)
                        continue
                    }
                }
                break
            }
            guard let self, let operation, self.change === operation else { return done(false) }
            self.change = nil
            self.restoreDesktopLayout(layout, excludingModesOf: [info.id])
            self.refreshAfterChange()
            // Leave this task first: a modal question inside it would hold up the main queue.
            RunLoop.main.perform { [turned] in done(turned) }
        }
    }

    private static func confirmRotation(_ name: String, seconds: Int = 15) -> Bool {
        let alert = NSAlert()
        alert.messageText = "保留 \(name) 的新方向吗？"
        var left = seconds
        let text = { "\(left) 秒后自动恢复。" }
        alert.informativeText = text()
        alert.addButton(withTitle: "保留")
        alert.addButton(withTitle: "恢复").keyEquivalent = "\u{1b}"
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            left -= 1
            alert.informativeText = text()
            if left <= 0 { NSApp.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate(); alert.window.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
