import CoreGraphics
import Foundation

enum DisplayPolicy {
    // Keep fractional rates distinct, but coalesce driver floating point noise.
    static func rate(_ hz: Double) -> Double {
        guard hz.isFinite, hz > 0 else { return 0 }
        return (hz * 1000).rounded() / 1000
    }

    static func rateLabel(_ hz: Double) -> String {
        hz > 0 ? rate(hz).formatted(.number.precision(.fractionLength(0...3))) + " Hz" : "自动"
    }

    static func mayConfigure(inMirror: Bool, source: UInt32, owned: UInt32?) -> Bool {
        !inMirror || (source != 0 && source == owned)
    }

    static func verifiedMirror(source: UInt32, expected: UInt32, target: (Int, Int),
                               requestedRate: Double, actual: (Int, Int), actualRate: Double,
                               hiDPI: Bool) -> Bool {
        source != 0 && source == expected && hiDPI && target == actual &&
            rate(requestedRate) == rate(actualRate)
    }

    /// The same size turned to the direction of another one.
    static func oriented(_ size: (Int, Int), like other: (Int, Int)) -> (Int, Int) {
        (size.0 > size.1) != (other.0 > other.1) && size.0 != size.1 && other.0 != other.1 ? (size.1, size.0) : size
    }

    static func matches(width: Int, height: Int, hiDPI: Bool, hz: Double, profile: HiDPIProfile) -> Bool {
        // A turned screen swaps width and height; the saved size still means the same scale.
        hiDPI && (width, height) == oriented((profile.uiWidth, profile.uiHeight), like: (width, height)) &&
            (profile.refresh.map { rate($0) == rate(hz) } ?? true)
    }
}

enum DesktopGeometry {
    // Walk touching edges outwards from the main display. Anchor the far
    // side of a chain to its immediate neighbour, not to the original origin.
    static func origins<ID: Hashable & Comparable>(before: [ID: CGRect], sizes: [ID: CGSize]) -> [ID: CGPoint] {
        guard let main = before.keys.sorted().first(where: { before[$0]?.origin == .zero }) else {
            return before.mapValues(\.origin)
        }
        guard let anchor = before[main] else { return [:] }
        var placed = [main: CGRect(origin: .zero, size: sizes[main] ?? anchor.size)]
        while placed.count < before.count {
            var best: (key: ID, frame: CGRect, contact: CGFloat)?
            for id in placed.keys.sorted() {
                guard let old = before[id], let new = placed[id] else { continue }
                for key in before.keys.sorted() where placed[key] == nil {
                    guard let rect = before[key],
                          let next = neighbour(old: old, new: new, rect: rect, size: sizes[key] ?? rect.size),
                          next.contact > (best?.contact ?? 0),
                          !placed.values.contains(where: { overlaps($0, next.frame) }) else { continue }
                    best = (key, next.frame, next.contact)
                }
            }
            guard let best else { break }
            placed[best.key] = best.frame
        }
        let result = before.mapValues(\.origin).merging(placed.mapValues(\.origin)) { _, adjusted in adjusted }
        // For ambiguous/disconnected layouts keep WindowServer's arrangement
        // rather than submit overlapping rectangles.
        var checked: [CGRect] = []
        for (key, frame) in before {
            let next = CGRect(origin: result[key] ?? frame.origin, size: sizes[key] ?? frame.size)
            if checked.contains(where: { overlaps($0, next) }) { return [:] }
            checked.append(next)
        }
        return result
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let common = a.intersection(b)
        return !common.isNull && common.width > 0 && common.height > 0
    }

    private static func neighbour(old: CGRect, new: CGRect, rect: CGRect, size: CGSize)
        -> (frame: CGRect, contact: CGFloat)? {
        var point = new.origin
        let contact: CGFloat
        if old.maxX == rect.minX || old.minX == rect.maxX {
            contact = min(old.maxY, rect.maxY) - max(old.minY, rect.minY)
            point.x = old.maxX == rect.minX ? new.maxX : new.minX - size.width
            point.y += offset(rect.minY - old.minY, rect.height, old.height, size.height, new.height)
        } else if old.maxY == rect.minY || old.minY == rect.maxY {
            contact = min(old.maxX, rect.maxX) - max(old.minX, rect.minX)
            point.y = old.maxY == rect.minY ? new.maxY : new.minY - size.height
            point.x += offset(rect.minX - old.minX, rect.width, old.width, size.width, new.width)
        } else { return nil }
        return (CGRect(origin: point, size: size), contact)
    }

    private static func offset(_ delta: CGFloat, _ length: CGFloat, _ parent: CGFloat,
                               _ newLength: CGFloat, _ newParent: CGFloat) -> CGFloat {
        if delta != 0 && delta + length == parent { return newParent - newLength }
        return min(max(delta, 1 - newLength), newParent - 1)
    }
}
