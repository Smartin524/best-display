import XCTest
@testable import BestDisplay

final class MonitorBrightnessTests: XCTestCase {
    private let samsung = DisplayIdentity(vendor: 19501, model: 30236, serial: 123456789, name: "LS27D60xU")

    func testMessages() {
        XCTAssertEqual(DDC.query(DDC.brightness), [0x82, 0x01, 0x10, 0xAC])
        XCTAssertEqual(DDC.command(DDC.brightness, 50), [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
        // Real answers: the first is valid, the second is "not ready" over leftovers.
        let good: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x32, 0x00, 0x32, 0xA4]
        XCTAssertTrue(DDC.parse(good, DDC.brightness).map { $0 == (50, 50) } == true)
        XCTAssertNil(DDC.parse(good, DDC.input))
        XCTAssertNil(DDC.parse([0x6E, 0x80, 0xBE, 0x00, 0x10, 0x00, 0x00, 0x32, 0x00, 0x32, 0xA4], DDC.brightness))
        XCTAssertNil(DDC.parse(Array(good.dropLast()) + [0xA5], DDC.brightness))
        XCTAssertNil(DDC.parse([], DDC.brightness))
    }

    func testLevels() {
        let value = HardwareBrightness(current: 25, maximum: 50)
        XCTAssertEqual(value.fraction, 0.5)
        XCTAssertEqual([value.level(0), value.level(0.33), value.level(1), value.level(2)], [0, 17, 50, 50])
    }

    func testMatchesTheRightMonitor() {
        var edid = [UInt8](repeating: 0, count: 128)
        (edid[8], edid[9], edid[10], edid[11]) = (0x4C, 0x2D, 0x1C, 0x76)
        for i in 0..<4 { edid[12 + i] = UInt8(truncatingIfNeeded: UInt32(123456789) >> UInt32(8 * i)) }
        XCTAssertTrue(DDCMonitorControl.matches(edid, samsung))
        edid[12] ^= 1
        XCTAssertFalse(DDCMonitorControl.matches(edid, samsung))
        XCTAssertFalse(DDCMonitorControl.matches([], samsung))
    }

    func testInputList() {
        let samsung = "(prot(monitor)type(lcd)model(LEMON24)cmds(01 02 03 07 0C E3 F3)vcp(02 04 05 08 10 12 14(05 08 0B 0C) 16 18 1A 52 60(11 0F ) 62 87 8D CC mccs_ver(2.2)mswhql(1))"
        XCTAssertEqual(DDC.inputs(in: samsung), [0x11, 0x0F])
        XCTAssertEqual(DDC.inputs(in: "(vcp(10 14(05 60 08)60(0f 11 12)D6(01 04)))"), [0x0F, 0x11, 0x12])
        XCTAssertEqual(DDC.inputs(in: "(vcp(10 12 60 62))"), [])
        XCTAssertEqual(DDC.inputs(in: ""), [])
    }

    func testCapabilitiesPart() {
        var reply: [UInt8] = [0x6E, 0x85, 0xE3, 0x00, 0x20, 0x41, 0x42]
        reply.append(reply.reduce(0x50, ^))
        reply += [0, 0]
        XCTAssertEqual(DDC.capabilitiesPart(reply, offset: 32), [0x41, 0x42])
        XCTAssertNil(DDC.capabilitiesPart(reply, offset: 0))
        reply[5] = 0x40
        XCTAssertNil(DDC.capabilitiesPart(reply, offset: 32))
    }

    func testInputsKeepTheOneInUse() throws {
        // This monitor leaves its USB-C input out of the list and numbers it 54.
        let first = MonitorInputs.merged(current: 54, reported: [0x11, 0x0F], saved: nil, connection: "USB-C")
        XCTAssertEqual(first.options.map(first.label), ["HDMI 1", "DP 1", "USB-C"])
        let away = MonitorInputs.merged(current: 0x11, reported: [], saved: first, connection: "USB-C")
        XCTAssertEqual(away.current, 0x11)
        XCTAssertEqual(away.options, first.options)
        XCTAssertEqual(away.label(54), "USB-C")
        XCTAssertEqual(MonitorInputs.merged(current: 0x11, reported: [], saved: nil, connection: nil).options, MonitorInputs.common)
        XCTAssertEqual(try JSONDecoder().decode(MonitorInputs.self, from: JSONEncoder().encode(first)), first)
    }

    private final class Fake: MonitorControl {
        let lock = NSLock()
        var value = HardwareBrightness(current: 50, maximum: 50)
        var writes: [Int] = []
        func readBrightness(_ identity: DisplayIdentity) -> HardwareBrightness? { lock.withLock { value } }
        func readInput(_ identity: DisplayIdentity) -> Int? { nil }
        func readInputList(_ identity: DisplayIdentity) -> [Int] { [] }
        func writeInput(_ input: Int, to identity: DisplayIdentity) -> Bool { true }
        func writeBrightness(_ level: Int, to identity: DisplayIdentity) -> Bool {
            usleep(20_000)
            lock.withLock { writes.append(level); value.current = level }
            return true
        }
    }

    func testDraggingSendsOnlyTheNewestLevel() {
        let fake = Fake(), link = MonitorLink(fake)
        for level in stride(from: 49, through: 10, by: -1) { link.write(level, uuid: "a", identity: samsung) }
        let read = expectation(description: "read")
        link.read(samsung) { value in
            XCTAssertEqual(value?.current, 10)
            read.fulfill()
        }
        wait(for: [read], timeout: 5)
        XCTAssertEqual(fake.writes.last, 10)
        XCTAssertLessThan(fake.writes.count, 5)
    }
}
