import CoreGraphics
import XCTest
@testable import BestDisplay

final class ArrangementTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let panel = CGRect(x: 1512, y: 0, width: 1920, height: 1080)

    private func assertValid(_ frames: [String: CGRect], main: String, line: UInt = #line) {
        XCTAssertEqual(frames[main]?.origin, .zero, line: line)
        let list = Array(frames.values)
        for (i, a) in list.enumerated() {
            for b in list[(i + 1)...] {
                let common = a.intersection(b)
                XCTAssertTrue(common.isNull || common.width == 0 || common.height == 0, "\(a) overlaps \(b)", line: line)
            }
        }
        // Everything is reachable from the main display through shared edges.
        var reached = [frames[main]!], left = frames.filter { $0.key != main }
        while let next = left.first(where: { item in reached.contains { a in
            let x = min(a.maxX, item.value.maxX) - max(a.minX, item.value.minX)
            let y = min(a.maxY, item.value.maxY) - max(a.minY, item.value.minY)
            return (x == 0 && y > 0) || (y == 0 && x > 0)
        } }) {
            reached.append(next.value)
            left[next.key] = nil
        }
        XCTAssertTrue(left.isEmpty, "gap: \(left)", line: line)
    }

    func testMoveToOtherSideSnapsAndAligns() throws {
        let result = try XCTUnwrap(DesktopGeometry.arrange(["l": laptop, "p": panel], moving: "p",
                                                           to: CGPoint(x: -1990, y: 30), main: "l"))
        XCTAssertEqual(result["p"]?.origin, CGPoint(x: -1920, y: 0))
        assertValid(result, main: "l")
    }

    func testMovingMainKeepsItAtOrigin() throws {
        let result = try XCTUnwrap(DesktopGeometry.arrange(["l": laptop, "p": panel], moving: "l",
                                                           to: CGPoint(x: 1700, y: 1100), main: "l"))
        XCTAssertEqual(result["p"]?.minY, -1080)
        assertValid(result, main: "l")
    }

    func testMovingMiddleScreenClosesTheGap() throws {
        let third = CGRect(x: 3432, y: 0, width: 1280, height: 720)
        let result = try XCTUnwrap(DesktopGeometry.arrange(["a": laptop, "b": panel, "c": third], moving: "b",
                                                           to: CGPoint(x: 0, y: -1200), main: "a"))
        assertValid(result, main: "a")
        XCTAssertEqual(result["c"]?.minX, 1512)
    }

    func testEveryDropIsValid() throws {
        let frames = ["a": laptop, "b": panel, "c": CGRect(x: -1280, y: 100, width: 1280, height: 720)]
        for id in frames.keys {
            for x in stride(from: -4000, through: 5000, by: 700) {
                for y in stride(from: -2500, through: 2500, by: 500) {
                    let result = try XCTUnwrap(DesktopGeometry.arrange(frames, moving: id, to: CGPoint(x: x, y: y), main: "a"))
                    assertValid(result, main: "a")
                }
            }
        }
    }

    func testSingleScreenCannotMove() {
        XCTAssertNil(DesktopGeometry.arrange(["a": laptop], moving: "a", to: .zero, main: "a"))
    }
}
