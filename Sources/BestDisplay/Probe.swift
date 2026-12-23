import AppKit

/// Create a temporary source without mirroring a physical display.
enum Probe {
    // A CLI process has no application event loop to deliver WindowServer changes.
    @MainActor static func drainEvents() {
        guard let app = NSApp else { return }
        while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
    }

    @MainActor static func run() {
        let env = ProcessInfo.processInfo.environment
        let sizes = env["BD_PRESETS"] != nil ? HiDPIPresets.sizes(nativeWidth: 2560, nativeHeight: 1440)
            : [(1280, 720), (1704, 960), (1920, 1080)]
        if env["BD_APP"] != nil { _ = NSApplication.shared }
        if env["BD_MGR"] != nil { _ = DisplayManager.shared }
        print("sizes:", sizes)
        guard let serial = UInt32(env["BD_SERIAL"] ?? "1"),
              let v = VirtualFactory.make(name: env["BD_NAME"] ?? "Best Display Probe", uiSizes: sizes,
                                          refreshRates: [60, 120], serial: serial) else {
            print("FAILED to create virtual display")
            return
        }
        defer { withExtendedLifetime(v) {} }
        let id = v.displayID
        func wait(_ seconds: Double) {
            let deadline = Date().addingTimeInterval(seconds)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                drainEvents()
            } while Date() < deadline
        }
        if env["BD_EARLY"] != nil {
            wait(0.7)
            print("early query:", DisplaySystem.modes(of: id).count)
        }
        wait(1)
        var modes = DisplaySystem.modes(of: id)
        for _ in 0..<10 where modes.isEmpty {
            wait(0.4)
            modes = DisplaySystem.modes(of: id)
        }
        print("virtual display id:", id, "total modes:", modes.count)
        for m in modes where m.isHiDPI && m.usable {
            print(String(format: "  looks-like %dx%d  pixels %dx%d  %.0fHz  hidpi=yes usable=yes",
                         m.width, m.height, m.pixelWidth, m.pixelHeight, m.refresh))
        }
        if let c = DisplaySystem.current(id) { print("current:", c.width, "x", c.height, "pixels", c.pixelWidth, "x", c.pixelHeight) }
    }
}
