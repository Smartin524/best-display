import AppKit
import CoreGraphics
import Foundation

/// `BestDisplay --selftest`: runs inside the real app run loop. Enables HiDPI on the first
/// display, reports, switches size, then reverts and exits.
enum SelfTest {
    static func dump(_ title: String) {
        let m = DisplayManager.shared
        if ProcessInfo.processInfo.environment["BD_MANUAL"] != nil { m.refresh() }
        print("== \(title)")
        for d in m.displays {
            print("  \(d.name) id=\(d.id) native=\(d.nativeWidth)x\(d.nativeHeight) hidpi=\(d.hiDPIActive) now=\(d.subtitle) slider=\(d.sliderModes.map { $0.label })")
        }
        if let d = m.displays.first, let pm = CGDisplayCopyDisplayMode(d.id) { print("  physical panel mode: \(pm.pixelWidth)x\(pm.pixelHeight) @ \(pm.refreshRate) Hz; rates=\(d.refreshRates)") }
        if let msg = m.message { print("  message: \(msg)") }
        fflush(stdout)
    }

    static func after(_ s: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
    }

    /// `--selftest-refresh`: change refresh rate without HiDPI, then restore.
    static func startRefresh() {
        let m = DisplayManager.shared
        after(0.5) {
            dump("before")
            guard let d = m.displays.first, let orig = d.current?.refresh else { exit(1) }
            let other = d.refreshRates.first { $0 != orig && $0 >= 100 } ?? orig
            m.setRefresh(other, on: d)
            after(3) {
                dump("after setRefresh(\(other))")
                if let d2 = m.displays.first { m.setRefresh(orig, on: d2) }
                after(3) { dump("restored"); exit(0) }
            }
        }
    }

    /// `--selftest-external`: change the mode behind the app's back; the UI model must catch up on its own.
    static func startExternal() {
        let m = DisplayManager.shared
        func raw(_ id: CGDirectDisplayID, _ mode: DisplayMode) {
            var cfg: CGDisplayConfigRef?
            CGBeginDisplayConfiguration(&cfg)
            CGConfigureDisplayWithDisplayMode(cfg, id, mode.cg, nil)
            CGCompleteDisplayConfiguration(cfg, .forSession)
        }
        after(0.5) {
            // Works on any machine: switch the first display to another usable mode at the same rate, then back.
            guard let d = m.displays.first, let orig = CGDisplayCopyDisplayMode(d.id).map({ DisplayMode(cg: $0) }),
                  let other = DisplayManager.modes(of: d.id).first(where: {
                      $0.cg.isUsableForDesktopGUI() && $0.isHiDPI == orig.isHiDPI && $0.refresh == orig.refresh
                      && ($0.width, $0.height) != (orig.width, orig.height) }) else { print("no alternative mode"); exit(1) }
            print("start:", d.subtitle)
            raw(d.id, other)
            for t in [0.1, 1.0, 2.6] { after(t) { print("t+\(t)s UI:", m.displays.first?.subtitle ?? "-", " real:", CGDisplayCopyDisplayMode(d.id).map { "\($0.width)x\($0.height)" } ?? "-") } }
            after(3.2) { raw(d.id, orig); after(2.6) { print("restored UI:", m.displays.first?.subtitle ?? "-"); exit(0) } }
        }
    }

    static func start() {
        let m = DisplayManager.shared
        after(0.5) {
            dump("before")
            guard let d = m.displays.first else { print("no display"); exit(1) }
            m.enableHiDPI(d, aspect: ProcessInfo.processInfo.environment["BD_ASPECT"].flatMap { AspectPreset(rawValue: $0) })
            after(6) {
                dump("after enable")
                if let d2 = m.displays.first, d2.hiDPIActive, let other = d2.sliderModes.first {
                    m.setMode(other, on: d2)
                    for t in [0.2, 0.5, 1.0, 2.0] { after(t) { print("  t+\(t)s UI shows:", m.displays.first?.subtitle ?? "-", " real:", CGDisplayCopyDisplayMode(d2.controlID).map { "\($0.width)x\($0.height)" } ?? "-") } }
                }
                after(3) {
                    dump("after switching to smallest size")
                    if let d3 = m.displays.first { m.disableHiDPI(d3) }
                    after(3) {
                        m.shutdown()
                        dump("after disable")
                        exit(0)
                    }
                }
            }
        }
    }
}
