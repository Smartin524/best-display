import CoreGraphics
import SwiftUI

extension DesktopGeometry {
    /// Drop `moving` at `point`, then close any gap so that every screen touches another one,
    /// as macOS requires. The main display ends up at the origin. Nil when nothing fits.
    static func arrange<ID: Hashable & Comparable>(_ frames: [ID: CGRect], moving: ID, to point: CGPoint,
                                                   main: ID) -> [ID: CGRect]? {
        guard var moved = frames[moving], frames[main] != nil, frames.count > 1 else { return nil }
        moved.origin = point
        var waiting = frames.filter { $0.key != moving }
        guard let first = waiting[main] != nil ? main : waiting.keys.sorted().first else { return nil }
        var placed = [first: waiting.removeValue(forKey: first)!]
        while !waiting.isEmpty {
            // Screens that still touch keep their place; pull the nearest stray one in.
            let still = waiting.keys.sorted().first { id in placed.values.contains { touches($0, waiting[id]!) } }
            if let still {
                placed[still] = waiting.removeValue(forKey: still)
                continue
            }
            let nearest = waiting.keys.sorted().compactMap { id in
                snap(waiting[id]!, to: Array(placed.values)).map { (id: id, rect: $0, gap: distance($0.origin, waiting[id]!.origin)) }
            }.min { $0.gap < $1.gap }
            guard let nearest else { return nil }
            placed[nearest.id] = nearest.rect
            waiting[nearest.id] = nil
        }
        guard let target = snap(moved, to: Array(placed.values)) else { return nil }
        placed[moving] = target
        let origin = placed[main]!.origin
        return placed.mapValues { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
    }

    /// The closest spot against the edge of another screen that overlaps nothing.
    static func snap(_ rect: CGRect, to others: [CGRect]) -> CGRect? {
        others.flatMap { other -> [CGRect] in
            let y = slide(rect.minY, rect.height, along: other.minY, other.height)
            let x = slide(rect.minX, rect.width, along: other.minX, other.width)
            return [CGPoint(x: other.maxX, y: y), CGPoint(x: other.minX - rect.width, y: y),
                    CGPoint(x: x, y: other.maxY), CGPoint(x: x, y: other.minY - rect.height)]
                .map { CGRect(origin: $0, size: rect.size) }
        }
        .filter { spot in !others.contains { intersects($0, spot) } }
        .min { distance($0.origin, rect.origin) < distance($1.origin, rect.origin) }
    }

    /// Position along a shared edge: keep some contact, and line up when nearly aligned.
    private static func slide(_ start: CGFloat, _ length: CGFloat, along edge: CGFloat, _ edgeLength: CGFloat) -> CGFloat {
        let aligned = [edge, edge + edgeLength - length, edge + (edgeLength - length) / 2]
        let reach = min(length, edgeLength) * 0.08
        if let near = aligned.min(by: { abs($0 - start) < abs($1 - start) }), abs(near - start) <= reach {
            return near.rounded()
        }
        let contact = min(length, edgeLength) * 0.1
        return min(max(start, edge - length + contact), edge + edgeLength - contact).rounded()
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private static func intersects(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxX, b.maxX) > max(a.minX, b.minX) && min(a.maxY, b.maxY) > max(a.minY, b.minY)
    }

    private static func touches(_ a: CGRect, _ b: CGRect) -> Bool {
        let x = min(a.maxX, b.maxX) - max(a.minX, b.minX), y = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return (x == 0 && y > 0) || (y == 0 && x > 0)
    }
}

extension DisplayManager {
    /// One entry per desktop: screens that mirror each other move together.
    var desktops: [DisplayInfo] {
        var seen: Set<CGDirectDisplayID> = []
        return displays.filter { !$0.bounds.isEmpty && seen.insert($0.desktopID).inserted }
    }

    func arrangement(moving uuid: String, to point: CGPoint) -> [String: CGRect]? {
        let list = desktops
        guard let main = list.first(where: \.isMain)?.uuid else { return nil }
        return DesktopGeometry.arrange(Dictionary(uniqueKeysWithValues: list.map { ($0.uuid, $0.bounds) }),
                                       moving: uuid, to: point, main: main)
    }

    func moveDisplay(_ uuid: String, to point: CGPoint) {
        guard change == nil, let target = arrangement(moving: uuid, to: point) else { return }
        let list = desktops
        guard list.allSatisfy({ DisplaySystem.isOnline($0.id) && DisplaySystem.uuid(of: $0.id) == $0.uuid
            && DisplaySystem.desktopDisplay(for: $0.id) == $0.desktopID && CGDisplayBounds($0.desktopID) == $0.bounds }) else {
            reload()
            message = "显示器排列已变化，请重试。"
            return
        }
        guard list.contains(where: { $0.bounds != target[$0.uuid] }) else { return }
        let origins = Dictionary(uniqueKeysWithValues: list.compactMap { info in
            target[info.uuid].map { (info.desktopID, $0.origin) }
        })
        if DisplaySystem.setOrigins(origins) == .success {
            sleepLayout = nil
            layouts.pendingSince = nil   // the new arrangement replaces the remembered one
            refreshAfterChange()
            keepCurrentLayout()
        } else {
            reload()
            message = "macOS 未能应用新的排列。"
        }
    }
}

/// Drag screens into place, like the arrangement in System Settings.
struct ArrangementView: View {
    @EnvironmentObject var manager: DisplayManager
    @State private var dragging: (uuid: String, offset: CGSize)?

    var body: some View {
        GeometryReader { geometry in
            let list = manager.desktops
            let area = list.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
            // Leave room around the screens to drag one to the other side.
            let scale = min(geometry.size.width * 0.8 / max(area.width, 1), geometry.size.height * 0.8 / max(area.height, 1))
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let place = { (rect: CGRect) in
                CGRect(x: center.x + (rect.minX - area.midX) * scale, y: center.y + (rect.minY - area.midY) * scale,
                       width: rect.width * scale, height: rect.height * scale)
            }
            ZStack {
                if let ghost = preview(list, scale: scale) { tile(place(ghost)) { ghostShape } }
                ForEach(list) { info in
                    let active = dragging?.uuid == info.uuid
                    tile(place(info.bounds)) { ScreenTile(info: info) }
                        .offset(active ? dragging?.offset ?? .zero : .zero)
                        .zIndex(active ? 1 : 0)
                        .opacity(active ? 0.85 : 1)
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { dragging = (info.uuid, $0.translation) }
                            .onEnded { value in
                                dragging = nil
                                manager.moveDisplay(info.uuid, to: destination(info, value.translation, scale))
                            })
                        .contextMenu {
                            Button("设为主显示器") { manager.setMainDisplay(info) }.disabled(info.isMain)
                        }
                }
            }
        }
        .disabled(manager.change != nil)
        .accessibilityLabel("显示器排列")
        .help("拖动屏幕调整位置，右键可设为主显示器。")
    }

    private func tile<Content: View>(_ rect: CGRect, @ViewBuilder content: () -> Content) -> some View {
        content().frame(width: max(rect.width - 2, 1), height: max(rect.height - 2, 1)).position(x: rect.midX, y: rect.midY)
    }

    private var ghostShape: some View {
        RoundedRectangle(cornerRadius: 5)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
    }

    private func destination(_ info: DisplayInfo, _ offset: CGSize, _ scale: CGFloat) -> CGPoint {
        CGPoint(x: info.bounds.minX + offset.width / scale, y: info.bounds.minY + offset.height / scale)
    }

    /// Where the dragged screen would land, in the coordinates of the current arrangement.
    private func preview(_ list: [DisplayInfo], scale: CGFloat) -> CGRect? {
        guard let dragging, let info = list.first(where: { $0.uuid == dragging.uuid }) else { return nil }
        let others = list.filter { $0.uuid != info.uuid }.map(\.bounds)
        return DesktopGeometry.snap(CGRect(origin: destination(info, dragging.offset, scale), size: info.bounds.size), to: others)
    }
}

private struct ScreenTile: View {
    let info: DisplayInfo

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(info.isMain ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.35))
            .overlay(alignment: .top) {
                // The menu bar marks the main display, as in System Settings.
                if info.isMain { Capsule().fill(.white.opacity(0.9)).frame(height: 3).padding(.horizontal, 5).padding(.top, 4) }
            }
            .overlay {
                Text(info.isBuiltin ? "内置" : info.connection ?? info.name)
                    .font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
                    .foregroundStyle(info.isMain ? Color.white : Color.primary)
            }
            .contentShape(.rect)
    }
}
