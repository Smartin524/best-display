import AppKit
import CoreGraphics
import CVirtualDisplay
import XCTest
@testable import BestDisplay

final class DisplayPowerPolicyTests: XCTestCase {
    func testNeverLeavesEverythingDark() {
        XCTAssertFalse(DisplayPolicy.staysOff(twin: nil, lit: [], off: ["a"]))
        XCTAssertFalse(DisplayPolicy.staysOff(twin: "b", lit: [], off: ["a", "b"]))
        XCTAssertTrue(DisplayPolicy.staysOff(twin: nil, lit: ["laptop"], off: ["a"]))
    }

    func testRedundantCableFollowsItsTwin() {
        XCTAssertTrue(DisplayPolicy.staysOff(twin: "hdmi", lit: ["laptop", "hdmi"], off: ["usbc"]))
        XCTAssertFalse(DisplayPolicy.staysOff(twin: "hdmi", lit: ["laptop"], off: ["usbc"]))
        XCTAssertTrue(DisplayPolicy.staysOff(twin: "hdmi", lit: ["laptop"], off: ["usbc", "hdmi"]))
    }

    func testSameMonitorNeedsMatchingSerialAndDifferentInput() {
        func panel(_ model: UInt32, _ serial: UInt32, _ name: String = "LS27D60xU") -> DisplayIdentity {
            DisplayIdentity(vendor: 19501, model: model, serial: serial, name: name)
        }
        XCTAssertTrue(DisplayPolicy.sameMonitor(panel(30224, 123456789, "LS27D60xU (1)"), panel(30236, 123456789, "LS27D60xU (2)")))
        XCTAssertFalse(DisplayPolicy.sameMonitor(panel(30224, 1), panel(30236, 2)))
        XCTAssertFalse(DisplayPolicy.sameMonitor(panel(30224, 0), panel(30236, 0)))
        XCTAssertFalse(DisplayPolicy.sameMonitor(panel(30224, 1), panel(30224, 1)))
        XCTAssertFalse(DisplayPolicy.sameMonitor(panel(30224, 1), panel(30236, 1, "Other")))
    }
}

/// These only ever switch off displays the test itself created.
final class DisplayPowerTests: XCTestCase {
    @MainActor
    private func settle(_ steps: Int = 10) async throws {
        for _ in 0..<steps {
            try await Task.sleep(for: .milliseconds(100))
            Probe.drainEvents()
        }
    }

    private func panel(product: UInt32, serial: UInt32) -> CGVirtualDisplay? {
        let d = CGVirtualDisplayDescriptor()
        d.queue = .main
        d.name = "Power test"
        d.maxPixelsWide = 2560
        d.maxPixelsHigh = 1440
        d.sizeInMillimeters = CGSize(width: 300, height: 170)
        (d.vendorID, d.productID, d.serialNum) = (0x4244, product, serial)
        guard let v = CGVirtualDisplay(descriptor: d) else { return nil }
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 1
        s.modes = [CGVirtualDisplayMode(width: 1280, height: 720, refreshRate: 60)]
        return v.apply(s) ? v : nil
    }

    @MainActor
    func testTurnOffReconnectAndRecover() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BD_TEST_VIRTUAL"] == "1")
        _ = NSApplication.shared
        let suite = "BestDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "BestDisplay.autoHiDPI")
        let one = try XCTUnwrap(panel(product: 21, serial: 78301))
        let two = try XCTUnwrap(panel(product: 22, serial: 78301))
        defer { withExtendedLifetime((one, two)) {} }
        let (a, b) = (one.displayID, two.displayID)
        try await settle(15)
        for id in [a, b] {
            guard id != 0, CGDisplayIsOnline(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
                  id != CGMainDisplayID() else { return XCTFail("Temporary display unavailable") }
        }
        var unplugged: Set<CGDirectDisplayID> = []
        // The manager only sees the two test displays.
        let online = { [a, b].filter { CGDisplayIsOnline($0) != 0 && !unplugged.contains($0) } }
        let manager = DisplayManager(defaults: defaults, online: online)
        defer { manager.shutdown() }
        let first = try XCTUnwrap(manager.displays.first { $0.id == a })
        let second = try XCTUnwrap(manager.displays.first { $0.id == b })
        XCTAssertEqual(manager.twin(of: first)?.id, b)

        // With remote mode running, so there is a virtual display to clean up.
        manager.setAspect(.r16x10, for: second)
        for _ in 0..<60 where manager.change != nil { try await settle(1) }
        let mirrored = try XCTUnwrap(manager.displays.first { $0.id == b })
        XCTAssertTrue(mirrored.remoteMode, manager.message ?? "")
        manager.turnOff(mirrored)
        try await settle()
        manager.reload()
        XCTAssertEqual(CGDisplayIsOnline(b), 0)
        XCTAssertEqual(manager.displays.map(\.id), [a])
        XCTAssertTrue(manager.virtuals.isEmpty)
        XCTAssertEqual(manager.profiles[second.uuid]?.enabled, true)
        XCTAssertEqual(manager.visibleOffDisplays.map(\.uuid), [second.uuid])
        XCTAssertNil(manager.message)

        // The last lit display can't be switched off.
        XCTAssertFalse(manager.canTurnOff(first))
        manager.turnOff(first)
        XCTAssertNotEqual(CGDisplayIsOnline(a), 0)

        // A replugged cable comes back lit and is switched off again.
        XCTAssertEqual(DisplaySystem.setEnabled(b, true), .success)
        manager.reload()
        try await settle(25)
        manager.reload()
        try await settle()
        manager.reload()
        XCTAssertEqual(CGDisplayIsOnline(b), 0)
        XCTAssertEqual(manager.displays.map(\.id), [a])
        XCTAssertEqual(manager.offDisplays.map(\.uuid), [second.uuid])

        // Losing the other cable brings this one back without being asked.
        unplugged = [a]
        manager.reload()
        try await settle()
        manager.reload()
        XCTAssertNotEqual(CGDisplayIsOnline(b), 0)
        XCTAssertEqual(manager.displays.map(\.id), [b])
        XCTAssertTrue(manager.visibleOffDisplays.isEmpty)

        // The other cable is back: off again. Then the user switches it on for good.
        for _ in 0..<60 where manager.change != nil { try await settle(1) }
        unplugged = []
        manager.reload()
        try await settle()
        manager.reload()
        XCTAssertEqual(CGDisplayIsOnline(b), 0)
        manager.turnOn(try XCTUnwrap(manager.offDisplays.first))
        try await settle()
        manager.reload()
        XCTAssertNotEqual(CGDisplayIsOnline(b), 0)
        XCTAssertTrue(manager.offDisplays.isEmpty)
    }

    @MainActor
    func testLaunchRecoversDisplayLeftOffByCrash() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BD_TEST_VIRTUAL"] == "1")
        _ = NSApplication.shared
        let suite = "BestDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "BestDisplay.autoHiDPI")
        let only = try XCTUnwrap(panel(product: 23, serial: 78302))
        defer { withExtendedLifetime(only) {} }
        let id = only.displayID
        try await settle(15)
        guard id != 0, CGDisplayIsOnline(id) != 0, id != CGMainDisplayID() else {
            return XCTFail("Temporary display unavailable")
        }
        let entry = OffDisplay(uuid: DisplaySystem.uuid(of: id), displayID: id, name: "Power test", isBuiltin: false, twin: nil)
        defaults.set(try JSONEncoder().encode([entry]), forKey: "BestDisplay.offDisplays")
        XCTAssertEqual(DisplaySystem.setEnabled(id, false), .success)
        try await settle()
        XCTAssertEqual(CGDisplayIsOnline(id), 0)
        let manager = DisplayManager(defaults: defaults, online: { CGDisplayIsOnline(id) != 0 ? [id] : [] })
        defer { manager.shutdown() }
        try await settle()
        XCTAssertNotEqual(CGDisplayIsOnline(id), 0)
        XCTAssertTrue(manager.offDisplays.isEmpty)
    }
}
