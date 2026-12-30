import XCTest
@testable import BestDisplay

final class DisplayPolicyTests: XCTestCase {
    func testFractionalRatesRemainDistinct() {
        XCTAssertEqual(DisplayPolicy.rate(59.94005994), 59.94)
        XCTAssertNotEqual(DisplayPolicy.rateLabel(59.94), DisplayPolicy.rateLabel(60))
        XCTAssertEqual(DisplayPolicy.rateLabel(0), "自动")
        XCTAssertEqual(DisplayPolicy.rate(.nan), 0)
    }

    func testMirrorCommitRequiresReadback() {
        func verified(_ source: UInt32, _ width: Int, _ rate: Double, _ retina: Bool) -> Bool {
            DisplayPolicy.verifiedMirror(source: source, expected: 5, target: (1920, 1080),
                                         requestedRate: 59.94, actual: (width, 1080),
                                         actualRate: rate, hiDPI: retina)
        }
        XCTAssertFalse(verified(0, 1920, 59.94, true))
        XCTAssertFalse(verified(8, 1920, 59.94, true))
        XCTAssertFalse(verified(5, 1600, 59.94, true))
        XCTAssertFalse(verified(5, 1920, 60, true))
        XCTAssertFalse(verified(5, 1920, 59.94, false))
        XCTAssertTrue(verified(5, 1920, 59.94, true))
    }

    func testRejectOverlappingDisconnectedLayout() {
        let frames = [0: CGRect(x: 0, y: 0, width: 100, height: 100),
                      1: CGRect(x: 120, y: 0, width: 100, height: 100)]
        XCTAssertTrue(DesktopGeometry.origins(before: frames, sizes: [0: CGSize(width: 150, height: 100)]).isEmpty)
    }

    func testMirrorOwnership() {
        XCTAssertFalse(DisplayPolicy.mayConfigure(inMirror: true, source: 12, owned: nil))
        XCTAssertFalse(DisplayPolicy.mayConfigure(inMirror: true, source: 12, owned: 10))
        XCTAssertFalse(DisplayPolicy.mayConfigure(inMirror: true, source: 0, owned: nil))
        XCTAssertTrue(DisplayPolicy.mayConfigure(inMirror: true, source: 12, owned: 12))
        XCTAssertTrue(DisplayPolicy.mayConfigure(inMirror: false, source: 0, owned: nil))
    }

    func testWakeNeedsExactScalingAndRate() throws {
        let json = #"{"displayUUID":"a","displayName":"screen","enabled":true,"uiWidth":1920,"uiHeight":1080,"refresh":59.94}"#
        let saved = try JSONDecoder().decode(HiDPIProfile.self, from: Data(json.utf8))
        XCTAssertTrue(DisplayPolicy.matches(width: 1920, height: 1080, hiDPI: true, hz: 59.94006, profile: saved))
        XCTAssertFalse(DisplayPolicy.matches(width: 1920, height: 1080, hiDPI: true, hz: 60, profile: saved))
        XCTAssertFalse(DisplayPolicy.matches(width: 1920, height: 1080, hiDPI: false, hz: 59.94, profile: saved))
    }

    func testPresets() {
        XCTAssertTrue(HiDPIPresets.sizes(nativeWidth: 0, nativeHeight: 0).isEmpty)
        let sizes = HiDPIPresets.sizes(nativeWidth: 2560, nativeHeight: 1440)
        let widths = sizes.map { $0.0 }
        XCTAssertEqual(widths, [1280, 1360, 1464, 1520, 1600, 1704, 1760, 1840, 1920,
                                2000, 2048, 2160, 2240, 2320, 2400, 2480, 2560])
        XCTAssertTrue(sizes.allSatisfy { abs(Double($0.1) - Double($0.0) * 9 / 16) <= 1 })
        XCTAssertTrue(HiDPIPresets.defaultSize(nativeWidth: 2560, nativeHeight: 1440) == (1920, 1080))
        let fourK = HiDPIPresets.sizes(nativeWidth: 3840, nativeHeight: 2160)
        XCTAssertEqual(fourK.last?.0, 3072)
        let remote = HiDPIPresets.sizes(nativeWidth: 2560, nativeHeight: 1440, aspect: 1.6)
        XCTAssertEqual(remote.map { $0.1 }, sizes.map { $0.1 })
        XCTAssertEqual(sizes.count, Set(sizes.map { $0.0 }).count)
    }

    /// The raw call reports -1 here, which must not pass for "still online".
    func testVanishedDisplayIsOffline() {
        XCTAssertFalse(DisplaySystem.isOnline(0x7FFF_FFF0))
    }

    func testHiddenRetinaMode() throws {
        func record(flags: UInt32 = 0x0020_0001, density: Float = 2, pixels: UInt32 = 4096, hz: UInt32 = 100 << 16) -> [UInt8] {
            var words = [UInt32](repeating: 0, count: 53)
            (words[0], words[1], words[2], words[3]) = (58, flags, 2048, 1152)
            (words[47], words[48], words[50], words[51]) = (hz, 0x0020_0003, pixels, 2304)
            words[52] = density.bitPattern
            return words.withUnsafeBytes { Array($0) }
        }
        let mode = try XCTUnwrap(DisplayMode(hidden: record(), number: 58))
        XCTAssertEqual([mode.width, mode.height, mode.pixelWidth, mode.pixelHeight], [2048, 1152, 4096, 2304])
        XCTAssertTrue(mode.isHiDPI && mode.isHidden && mode.usable)
        XCTAssertEqual(mode.refresh, 100)
        XCTAssertEqual(DisplayMode(hidden: record(hz: 3_928_228), number: 58)?.refresh, 59.94)
        XCTAssertNil(DisplayMode(hidden: record(flags: 0x4000_0000), number: 58))
        XCTAssertNil(DisplayMode(hidden: record(density: 1), number: 58))
        XCTAssertNil(DisplayMode(hidden: record(pixels: 2048), number: 58))
        XCTAssertNil(DisplayMode(hidden: record(), number: 57))
        XCTAssertNil(DisplayMode(hidden: [1, 2, 3], number: 58))
    }

    /// Setups saved with a virtual display move to the nearest size macOS offers itself.
    @MainActor
    func testNativeReplacement() throws {
        func mode(_ id: UInt32, _ width: UInt32, _ hz: UInt32) throws -> DisplayMode {
            let height = width * 9 / 16
            var words = [UInt32](repeating: 0, count: 53)
            (words[0], words[1], words[2], words[3]) = (id, 0x0020_0001, width, height)
            (words[47], words[50], words[51], words[52]) = (hz << 16, width * 2, height * 2, Float(2).bitPattern)
            return try XCTUnwrap(DisplayMode(hidden: words.withUnsafeBytes { Array($0) }, number: Int32(id)))
        }
        let suite = "BestDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = DisplayManager(defaults: defaults, online: { [] })
        let modes = try [mode(1, 960, 100), mode(2, 1280, 100), mode(3, 1600, 100), mode(4, 1920, 100),
                         mode(5, 2048, 60), mode(6, 1920, 60)]
        func pick(_ list: [DisplayMode], _ size: (Int, Int), _ hz: Double) -> Int32? {
            manager.nativeMode(in: list, nativeWidth: 2560, size: size, refresh: hz)?.id
        }
        XCTAssertEqual(pick(modes, (1760, 990), 100), 4)    // 145% -> 133%, not 160%
        XCTAssertEqual(pick(modes, (1704, 958), 100), 3)
        XCTAssertEqual(pick(modes, (2048, 1152), 100), 4)   // keeps 100 Hz
        XCTAssertEqual(pick(modes, (2048, 1152), 60), 5)
        XCTAssertEqual(pick(modes, (1920, 1080), 300), 4)   // rate gone: right size, fastest left
        XCTAssertNil(pick([modes[0]], (1920, 1080), 100))   // only 267%: use the fallback
        XCTAssertNil(pick([], (1920, 1080), 100))
    }

    func testRotationLabels() {
        XCTAssertEqual(DisplayRotation.angles.map(DisplayRotation.label),
                       ["标准", "90°（显示器顺时针转）", "180°", "270°（显示器逆时针转）"])
    }

    func testRotatedSizes() throws {
        XCTAssertTrue(DisplayPolicy.oriented((1920, 1080), like: (1440, 2560)) == (1080, 1920))
        XCTAssertTrue(DisplayPolicy.oriented((1920, 1080), like: (2560, 1440)) == (1920, 1080))
        XCTAssertTrue(DisplayPolicy.oriented((1080, 1920), like: (2560, 1440)) == (1920, 1080))
        XCTAssertTrue(DisplayPolicy.oriented((1000, 1000), like: (1440, 2560)) == (1000, 1000))
        let json = #"{"displayUUID":"a","displayName":"screen","enabled":true,"uiWidth":1920,"uiHeight":1080,"refresh":100}"#
        let saved = try JSONDecoder().decode(HiDPIProfile.self, from: Data(json.utf8))
        XCTAssertTrue(DisplayPolicy.matches(width: 1080, height: 1920, hiDPI: true, hz: 100, profile: saved))
        XCTAssertFalse(DisplayPolicy.matches(width: 1152, height: 2048, hiDPI: true, hz: 100, profile: saved))
    }

    func testLoginItemIsTurnedOnOnce() {
        XCTAssertTrue(LoginItem.shouldTurnOn(decided: false, path: "/Applications/BestDisplay.app"))
        XCTAssertFalse(LoginItem.shouldTurnOn(decided: true, path: "/Applications/BestDisplay.app"))
        XCTAssertFalse(LoginItem.shouldTurnOn(decided: false, path: "/Users/me/src/BestDisplay.app"))
    }

    func testScaleTicks() {
        let stops = HiDPIPresets.sizes(nativeWidth: 2560, nativeHeight: 1440).map { 2560 / Double($0.0) }.sorted()
        let labels = { (list: [Double], width: CGFloat) in
            ScaleTicks.labelled(list, width: width).map { ScaleTicks.label(list[$0]) }
        }
        XCTAssertEqual(labels(stops, 180), ["100%", "125%", "150%", "175%", "200%"])
        XCTAssertEqual(labels(stops, 70), ["100%", "150%", "200%"])
        XCTAssertEqual(labels([2, 2.5, 8.0 / 3], 180), ["200%", "250%", "267%"])
        XCTAssertEqual(labels([2], 180), [])
    }

    func testThreeDisplaysInLine() {
        let frames = [0: CGRect(x: 0, y: 0, width: 100, height: 100),
                      1: CGRect(x: 100, y: 0, width: 100, height: 100),
                      2: CGRect(x: 200, y: 0, width: 100, height: 100)]
        let positions = DesktopGeometry.origins(before: frames, sizes: [
            0: CGSize(width: 150, height: 100), 1: CGSize(width: 50, height: 100)])
        XCTAssertEqual(positions[1], CGPoint(x: 150, y: 0))
        XCTAssertEqual(positions[2], CGPoint(x: 200, y: 0))
    }

    func testLeftAndUpperDisplay() {
        let frames = [0: CGRect(x: 0, y: 0, width: 100, height: 100),
                      1: CGRect(x: -100, y: 20, width: 100, height: 80),
                      2: CGRect(x: -100, y: -60, width: 100, height: 80)]
        let positions = DesktopGeometry.origins(before: frames, sizes: [
            0: CGSize(width: 100, height: 140), 1: CGSize(width: 150, height: 80)])
        XCTAssertEqual(positions[1], CGPoint(x: -150, y: 60))
        XCTAssertEqual(positions[2], CGPoint(x: -150, y: -20))
    }
}

final class DisplayPersistenceTests: XCTestCase {
    func testVerifiedSizesRemainIndependent() throws {
        let native = HiDPIProfile.Size(width: 1280, height: 720)
        let mirror = HiDPIProfile.Size(width: 1704, height: 958)
        func update(_ prior: HiDPIProfile?, _ size: HiDPIProfile.Size, mirrored: Bool,
                    aspect: AspectPreset = .panel) -> HiDPIProfile {
            .updated(prior, uuid: "a", name: "Panel", size: size, rate: 119.88,
                     aspect: aspect, mirrored: mirrored)
        }
        let first = update(nil, native, mirrored: false)
        let second = update(first, mirror, mirrored: true)
        XCTAssertEqual(second.prefersMirror, true)
        let remote = update(second, .init(width: 1536, height: 958), mirrored: true, aspect: .r16x10)
        XCTAssertEqual(remote.uiWidth, 1536)
        XCTAssertEqual(remote.nativeSize, native)
        XCTAssertEqual(remote.mirrorSize, mirror)
        let restored = update(remote, native, mirrored: false)
        XCTAssertNil(restored.prefersMirror)
        XCTAssertEqual(restored.mirrorSize, mirror)
        XCTAssertEqual(restored.refresh, 119.88)
        let data = try JSONEncoder().encode(restored)
        XCTAssertEqual(try JSONDecoder().decode(HiDPIProfile.self, from: data), restored)
    }

    func testLayoutRoundTripAndPartialReconnect() throws {
        let suite = "BestDisplayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LayoutHistory(defaults: defaults)
        let panel = CGRect(x: 0, y: 0, width: 1704, height: 958)
        let laptop = CGRect(x: 234, y: 958, width: 1470, height: 956)
        history.online = ["panel", "laptop"]
        history.record(["panel": panel, "laptop": laptop])
        history.record(["panel": panel])
        let next = LayoutHistory(defaults: defaults)
        next.online = ["laptop", "other"]
        XCTAssertNil(next.frames)
        next.online = ["laptop", "panel"]
        XCTAssertEqual(next.frames, ["panel": panel, "laptop": laptop])
        let data = try XCTUnwrap(defaults.data(forKey: "BestDisplay.layouts"))
        let saved = try JSONDecoder().decode([String: [String: SavedRect]].self, from: data)
        XCTAssertEqual(saved["laptop|panel"]?["laptop"]?.rect, laptop)
    }
}
