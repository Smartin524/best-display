import AppKit
import CoreGraphics
import XCTest
@testable import BestDisplay

final class VirtualDisplayTests: XCTestCase {
    @MainActor
    private func waitForWindowServer() async throws {
        // XCTest lacks the normal NSApplication event pump for display changes.
        try await Task.sleep(for: .milliseconds(100))
        Probe.drainEvents()
    }

    @MainActor
    func testMirrorRoundTrip() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BD_TEST_VIRTUAL"] == "1")
        _ = NSApplication.shared
        let sizes = HiDPIPresets.sizes(nativeWidth: 2560, nativeHeight: 1440)
        let source = try XCTUnwrap(VirtualFactory.make(name: "Test source", uiSizes: sizes,
                                                      refreshRates: [60, 120], serial: 78001))
        let panel = try XCTUnwrap(VirtualFactory.make(name: "Test panel", uiSizes: [(1280, 720), (1920, 1080)],
                                                     refreshRates: [60, 120], serial: 78002))
        defer { withExtendedLifetime((source, panel)) {} }
        let id = source.displayID
        let target = panel.displayID
        for _ in 0..<10 { try await waitForWindowServer() }
        for display in [target, id] {
            guard display != 0, CGDisplayIsOnline(display) != 0, CGDisplayIsInMirrorSet(display) == 0,
                  display != CGMainDisplayID() else { return XCTFail("Temporary display unavailable") }
        }
        let modes = DisplaySystem.modes(of: id).filter { $0.usable && $0.isHiDPI }
        for hz in [60.0, 120.0] {
            for size in sizes {
                XCTAssertTrue(modes.contains { ($0.width, $0.height) == size && $0.refresh == hz })
            }
        }
        let initial = try XCTUnwrap(modes.first { $0.width == 1704 && $0.refresh == 120 })
        XCTAssertTrue(DisplaySystem.apply(initial, to: id))
        let next = try XCTUnwrap(modes.first { $0.width == 1920 && $0.refresh == 120 })
        defer {
            if CGDisplayMirrorsDisplay(target) == id {
                XCTAssertTrue(DisplaySystem.mirror(target, to: kCGNullDirectDisplay))
            }
        }
        XCTAssertTrue(DisplaySystem.mirror(target, to: id, mode: next))
        XCTAssertEqual(DisplaySystem.desktopDisplay(for: target), id)
        let catalog = DisplayCatalog()
        let info = catalog.info(id: target, uuid: DisplaySystem.uuid(of: target), virtualID: id, aspect: .panel)
        XCTAssertTrue(info.usesVirtualHiDPI)
        XCTAssertTrue(info.current?.matches(next) == true)
        XCTAssertEqual(info.refreshRates, [60, 120])
        XCTAssertTrue(info.sliderModes.allSatisfy { $0.refresh == 120 })
        XCTAssertTrue(DisplaySystem.mirror(target, to: kCGNullDirectDisplay))
        XCTAssertEqual(DisplaySystem.desktopDisplay(for: target), target)
    }

    @MainActor
    func testManagedMirrorAndDisconnect() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BD_TEST_VIRTUAL"] == "1")
        _ = NSApplication.shared
        let suite = "BestDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "BestDisplay.autoHiDPI")
        let panel = try XCTUnwrap(VirtualFactory.make(name: "Temporary QHD", uiSizes: [(1280, 720)],
                                                     refreshRates: [60, 120], serial: 78003))
        defer { withExtendedLifetime(panel) {} }
        let id = panel.displayID
        for _ in 0..<10 { try await waitForWindowServer() }
        guard id != 0, CGDisplayIsOnline(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
              id != CGMainDisplayID() else { return XCTFail("Temporary panel unavailable") }
        var connected = true
        let manager = DisplayManager(defaults: defaults, online: { connected ? [id] : [] })
        defer { manager.shutdown() }
        let display = try XCTUnwrap(manager.displays.first)
        manager.setAspect(.r16x10, for: display)
        for _ in 0..<60 where manager.change != nil { try await waitForWindowServer() }
        let active = try XCTUnwrap(manager.displays.first)
        XCTAssertTrue(active.remoteMode, manager.message ?? "")
        let shape = try XCTUnwrap(active.current)
        XCTAssertEqual(Double(shape.width) / Double(shape.height), 1.6, accuracy: 0.02)
        let saved = try XCTUnwrap(manager.profiles[display.uuid])
        XCTAssertEqual(saved.prefersMirror, true)
        manager.setHiDPI(false, for: active)
        connected = false
        manager.reload()
        for _ in 0..<10 { try await waitForWindowServer() }
        XCTAssertNil(manager.change)
        XCTAssertTrue(manager.displays.isEmpty)
        XCTAssertEqual(manager.profiles[display.uuid], saved)
        XCTAssertEqual(CGDisplayMirrorsDisplay(id), kCGNullDirectDisplay)
    }
}
