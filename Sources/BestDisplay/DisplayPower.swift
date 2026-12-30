import CoreGraphics
import Foundation

/// A physical display the user switched off. WindowServer drops it from the online list,
/// so keep enough here to show it and switch it back on.
struct OffDisplay: Codable, Equatable, Identifiable {
    var uuid: String
    var displayID: CGDirectDisplayID
    var name: String
    var isBuiltin: Bool
    /// The other cable to the same monitor when this one was switched off.
    var twin: String?
    var id: String { uuid }
}

extension DisplayPolicy {
    /// Never leave the Mac without a lit display. A redundant cable only stays off
    /// while the monitor's other cable is connected (or was itself switched off).
    static func staysOff(twin: String?, lit: Set<String>, off: Set<String>) -> Bool {
        guard !lit.isEmpty else { return false }
        return twin.map { lit.contains($0) || off.contains($0) } ?? true
    }

    /// One monitor on two cables reports the same vendor and serial, but a different product
    /// ID per input. Matching product IDs may be two monitors sharing a placeholder serial.
    static func sameMonitor(_ a: DisplayIdentity, _ b: DisplayIdentity) -> Bool {
        a.serial != 0 && a.serial == b.serial && a.vendor == b.vendor && a.model != b.model
            && a.baseName == b.baseName
    }
}

struct DisplayIdentity: Equatable {
    var vendor: UInt32
    var model: UInt32
    var serial: UInt32
    var name: String
    /// macOS numbers screens that share a name: "Panel (1)", "Panel (2)".
    var baseName: String { name.replacing(#/ ?\(\d+\)$/#, with: "") }
}

extension DisplayManager {
    private static let releaseDelay = 2.5
    /// The online list can still contain a display for a moment after it was switched off.
    private static let settleDelay = 2.0

    private var offUUIDs: Set<String> { Set(offDisplays.map(\.uuid)) }

    /// A redundant cable is lit again while the other one is unplugged; list it once.
    var visibleOffDisplays: [OffDisplay] {
        offDisplays.filter { entry in !displays.contains { $0.uuid == entry.uuid } }
    }

    /// The same monitor connected through another cable, if any.
    func twin(of info: DisplayInfo) -> DisplayInfo? {
        guard !info.isBuiltin else { return nil }
        return displays.first {
            $0.uuid != info.uuid && !$0.isBuiltin && DisplayPolicy.sameMonitor($0.identity, info.identity)
        }
    }

    func canTurnOff(_ info: DisplayInfo) -> Bool {
        let off = offUUIDs
        return displays.contains { $0.uuid != info.uuid && !off.contains($0.uuid) }
    }

    func turnOff(_ info: DisplayInfo) {
        guard change == nil else { return }
        guard canTurnOff(info) else {
            message = "至少要保留一块开启的显示器。"
            return
        }
        guard canChange(info.id, uuid: info.uuid) else {
            message = "显示器已断开或正在使用其他镜像。"
            return
        }
        let entry = OffDisplay(uuid: info.uuid, displayID: info.id, name: info.title,
                               isBuiltin: info.isBuiltin, twin: twin(of: info)?.uuid)
        // Save first: WindowServer does not undo this if the app is killed.
        offDisplays = offDisplays.filter { $0.uuid != info.uuid } + [entry]
        offAttempts[info.uuid] = [Date()]
        if !switchOff(info.id, uuid: info.uuid) {
            giveUp(entry, "macOS 未能关闭此显示器。")
        }
        refreshAfterChange()
    }

    func turnOn(_ entry: OffDisplay) {
        guard change == nil else { return }
        offDisplays.removeAll { $0.uuid == entry.uuid }
        releaseSince[entry.uuid] = nil
        _ = DisplaySystem.setEnabled(entry.displayID, true)
        refreshAfterChange()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.offUUIDs.contains(entry.uuid),
                  !self.displays.contains(where: { $0.uuid == entry.uuid }) else { return }
            self.message = "未检测到 \(entry.name)，请检查连接。"
        }
    }

    /// Light the display before forgetting it: a dark display must always be listed.
    private func giveUp(_ entry: OffDisplay, _ reason: String) {
        _ = DisplaySystem.setEnabled(entry.displayID, true)
        offDisplays.removeAll { $0.uuid == entry.uuid }
        offAttempts[entry.uuid] = nil
        message = reason
    }

    /// Our mirror has to go first. The saved HiDPI profile stays enabled, so
    /// `autoCheck` sets it up again when the display is switched back on.
    private func switchOff(_ id: CGDirectDisplayID, uuid: String) -> Bool {
        guard canChange(id, uuid: uuid), teardown(uuid: uuid, physical: id) else { return false }
        return DisplaySystem.setEnabled(id, false) == .success
    }

    /// Reconnecting a cable switches its display on again, and losing the last lit display must
    /// bring the others back. Returns the panels that remain visible.
    func enforceOff(_ panels: [(CGDirectDisplayID, String)]) -> [(CGDirectDisplayID, String)] {
        guard autoAllowed, !offDisplays.isEmpty else { return panels }
        let off = offUUIDs
        // While it goes away, a display may already have lost its UUID.
        let panels = panels.map { id, uuid in
            guard uuid == "display-\(id)", let entry = offDisplays.first(where: { $0.displayID == id }) else { return (id, uuid) }
            return (id, entry.uuid)
        }
        let lit = Set(panels.map { $0.1 }).subtracting(off)
        var remaining = panels
        for entry in offDisplays {
            let panel = panels.first { $0.1 == entry.uuid }
            if DisplayPolicy.staysOff(twin: entry.twin, lit: lit, off: off) {
                releaseSince[entry.uuid] = nil
                guard let panel, change == nil else { continue }
                let now = Date()
                let recent = offAttempts[entry.uuid, default: []].filter { now.timeIntervalSince($0) < 60 }
                remaining.removeAll { $0.1 == entry.uuid }
                if let last = recent.last, now.timeIntervalSince(last) < Self.settleDelay {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in self?.refresh() }
                    continue
                }
                // Something else keeps switching it on: stop instead of fighting over it.
                guard recent.count < 15 else {
                    giveUp(entry, "\(entry.name) 无法保持关闭，已重新开启。")
                    remaining.append(panel)
                    continue
                }
                offAttempts[entry.uuid] = recent + [now]
                if panel.0 != entry.displayID, let i = offDisplays.firstIndex(where: { $0.uuid == entry.uuid }) {
                    offDisplays[i].displayID = panel.0
                }
                _ = switchOff(panel.0, uuid: entry.uuid)   // a failure is retried on a later refresh
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay + 0.1) { [weak self] in self?.refresh() }
            } else if panel == nil {
                release(entry, immediately: lit.isEmpty)
            }
        }
        return remaining
    }

    /// Ignore a brief dropout of the other cable. With nothing lit, act at once.
    private func release(_ entry: OffDisplay, immediately: Bool) {
        let now = Date()
        if releaseSince[entry.uuid] == nil {
            releaseSince[entry.uuid] = now
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseDelay + 0.1) { [weak self] in self?.refresh() }
            guard immediately else { return }
        } else if let since = releaseSince[entry.uuid], now.timeIntervalSince(since) < Self.releaseDelay {
            return
        } else {
            releaseSince[entry.uuid] = now   // the cable may be unplugged: space out retries
        }
        _ = DisplaySystem.setEnabled(entry.displayID, true)
    }

    /// After a crash, displays switched off earlier are still dark. Only a redundant cable
    /// is meant to stay off across launches.
    func recoverOffDisplays() {
        guard autoAllowed else { return }
        for entry in offDisplays where entry.twin == nil { _ = DisplaySystem.setEnabled(entry.displayID, true) }
        offDisplays.removeAll { $0.twin == nil }
    }

    /// On quit, hand every display back to macOS.
    func enableAllDisplays() {
        guard autoAllowed else { return }
        for entry in offDisplays { _ = DisplaySystem.setEnabled(entry.displayID, true) }
        offDisplays.removeAll { $0.twin == nil }
    }
}
