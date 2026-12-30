import XCTest
@testable import BestDisplay

final class DisplayOutputTests: XCTestCase {
    private let rgb10 = OutputMode(depth: 10, range: 1, eotf: 0, encoding: 0)
    private let rgb8 = OutputMode(depth: 8, range: 1, eotf: 0, encoding: 0)
    private let hdr10 = OutputMode(depth: 10, range: 1, eotf: 2, encoding: 0)

    func testLockSwitchesOnlyWhenNeeded() {
        XCTAssertEqual(DisplayPolicy.output(lock: rgb8, current: rgb10, available: [rgb10, rgb8]), rgb8)
        XCTAssertNil(DisplayPolicy.output(lock: rgb8, current: rgb8, available: [rgb10, rgb8]))
        XCTAssertNil(DisplayPolicy.output(lock: nil, current: rgb10, available: [rgb10, rgb8]))
        XCTAssertNil(DisplayPolicy.output(lock: rgb8, current: nil, available: [rgb8]))
        XCTAssertNil(DisplayPolicy.output(lock: rgb8, current: rgb10, available: [rgb10]))
    }

    /// HDR has no 8-bit output here, and a lock must not turn HDR off.
    func testLockLeavesHDRAlone() {
        XCTAssertNil(DisplayPolicy.output(lock: rgb8, current: hdr10, available: [hdr10, rgb10, rgb8]))
    }

    func testMemoryLayoutMatchesWindowServer() {
        XCTAssertEqual(MemoryLayout<OutputMode>.size, 16)
        let words: [UInt32] = withUnsafeBytes(of: OutputMode(depth: 10, range: 1, eotf: 2, encoding: 3)) {
            Array($0.bindMemory(to: UInt32.self))
        }
        XCTAssertEqual(words, [10, 1, 2, 3])
    }

    func testLabels() {
        XCTAssertEqual(rgb8.label, "8 位 · RGB")
        XCTAssertEqual(OutputMode(depth: 10, range: 0, eotf: 0, encoding: 2).label, "10 位 · YCbCr 4:2:2")
        XCTAssertEqual(OutputMode(depth: 8, range: 0, eotf: 0, encoding: 0).label, "8 位 · RGB（有限范围）")
    }

    func testLockIsRemembered() throws {
        let suite = "BestDisplayTests.output"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DisplayManager(defaults: defaults, online: { [] })
        first.outputLocks["panel"] = rgb8
        XCTAssertEqual(DisplayManager(defaults: defaults, online: { [] }).outputLocks, ["panel": rgb8])
    }
}
