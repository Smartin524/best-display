import AppKit
import CoreGraphics
import CVirtualDisplay

final class DisplayManager: ObservableObject {
    static let shared: DisplayManager = {
        let manager = DisplayManager(defaults: .standard, online: DisplaySystem.onlineDisplays)
        manager.observeChanges()
        return manager
    }()
    private let defaults: UserDefaults
    private let online: () -> [CGDirectDisplayID]?

    @Published private(set) var displays: [DisplayInfo] = []
    private(set) var profiles: [String: HiDPIProfile] = [:]
    @Published private(set) var brightness: [String: Double] = [:]
    // WindowServer changes are serialized across all screens. A delayed callback
    // must still own this exact operation, even after reconnecting the same UUID.
    final class ScalingChange {
        let uuid: String
        let previous: CGVirtualDisplay?
        init(_ uuid: String, previous: CGVirtualDisplay? = nil) {
            self.uuid = uuid
            self.previous = previous
        }
    }
    @Published var change: ScalingChange?
    /// Transient warning shown in the menu; clears itself after a few seconds.
    @Published var message: String? {
        didSet {
            guard let m = message else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                if self?.message == m { self?.message = nil }
            }
        }
    }
    /// Turn HiDPI on by default for displays that have no usable Retina modes of their own.
    @Published var autoHiDPI: Bool {
        didSet {
            defaults.set(autoHiDPI, forKey: "BestDisplay.autoHiDPI")
            if autoHiDPI { handledUUIDs.removeAll(); autoCheck(displays) }
        }
    }
    var retryCounts: [String: Int] = [:]
    var handledUUIDs: Set<String> = []
    let autoAllowed = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0 == "--probe" }

    var virtuals: [String: CGVirtualDisplay] = [:]   // physical uuid -> virtual display
    var retiringVirtualIDs: Set<CGDirectDisplayID> = []
    let catalog = DisplayCatalog()
    /// Gamma tables need (re)applying: after a reconfiguration macOS may reset them.
    private var gammaDirty = true
    private var pendingRefresh: DispatchWorkItem?
    private var pollTimer: Timer?
    private var wakeTasks: [DispatchWorkItem] = []
    var sleepLayout: [String: CGRect]?
    var sleepModes: [String: DisplayMode] = [:]
    private var initialModes: [String: DisplayMode] = [:]
    var changedModes: Set<String> = []
    private var initialLayout: [String: CGRect]?
    var changedMain = false

    func canChange(_ id: CGDirectDisplayID, uuid: String) -> Bool {
        CGDisplayIsOnline(id) != 0 && DisplaySystem.uuid(of: id) == uuid &&
            DisplayPolicy.mayConfigure(inMirror: CGDisplayIsInMirrorSet(id) != 0,
                                       source: CGDisplayMirrorsDisplay(id), owned: virtuals[uuid]?.displayID)
    }

    let layouts: LayoutHistory
    /// Displays whose automatic HiDPI setup has been scheduled but not started yet.
    private(set) var scheduledEnables: Set<String> = []

    private let profilesKey = "BestDisplay.profiles"
    private let brightnessKey = "BestDisplay.brightness"

    init(defaults: UserDefaults, online: @escaping () -> [CGDirectDisplayID]?) {
        self.defaults = defaults
        self.online = online
        layouts = LayoutHistory(defaults: defaults)
        autoHiDPI = defaults.object(forKey: "BestDisplay.autoHiDPI") as? Bool ?? true
        if let data = defaults.data(forKey: profilesKey),
           let p = try? JSONDecoder().decode([String: HiDPIProfile].self, from: data) { profiles = p }
        if let b = defaults.dictionary(forKey: brightnessKey) as? [String: Double] { brightness = b }

        refresh()
    }

    private func observeChanges() {
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            if flags.contains(.beginConfigurationFlag) { return }
            DispatchQueue.main.async {
                DisplayManager.shared.invalidate()
                DisplayManager.shared.refreshSoon()
            }
        }, nil)
        // Waking (system or display sleep) can drop the mirror or reset the virtual display's mode.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.change == nil else { return }
                guard self.sleepLayout == nil else { return }
                self.sleepLayout = self.currentFrames()
                for d in self.displays where !d.usesVirtualHiDPI && self.changedModes.contains(d.uuid) {
                    self.sleepModes[d.uuid] = d.current
                }
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                DisplayManager.shared.scheduleReconcile()
            }
        }
        // Safety net: notifications can arrive before a mode change has settled.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            DisplayManager.shared.reload()
        }
        pollTimer?.tolerance = 3
    }

    // MARK: - Enumeration

    /// Trailing debounce: refresh once things have been quiet for a moment.
    func refreshSoon() {
        pendingRefresh?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        pendingRefresh = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// After we change something ourselves, re-read a few times while the change settles.
    func refreshAfterChange(immediate: Bool = true) {
        if immediate { reload() } else { refreshSoon() }
        for t in [0.4, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.reload() }
        }
    }

    /// Drop cached mode lists and re-apply gamma on the next refresh.
    func invalidate() {
        catalog.invalidate()
        gammaDirty = true
    }

    /// Full re-read, ignoring caches (the menu's refresh button).
    func reload() {
        invalidate()
        refresh()
    }

    private var virtualIDs: Set<CGDirectDisplayID> { Set(virtuals.values.map { $0.displayID }) }

    func refresh() {
        guard let onlineIDs = online() else { return }
        retiringVirtualIDs.formIntersection(onlineIDs)
        let hidden = virtualIDs.union(retiringVirtualIDs)
        catalog.updateNames()
        let panels = onlineIDs.filter { !hidden.contains($0) }.map { ($0, DisplaySystem.uuid(of: $0)) }
        dropVirtuals(notIn: Set(panels.map { $0.1 }))

        var result = panels.map { id, uuid in
            let info = catalog.info(id: id, uuid: uuid, virtualID: virtuals[uuid]?.displayID,
                                    aspect: profiles[uuid]?.aspect ?? .panel)
            if CGDisplayIsInMirrorSet(id) == 0, initialModes[uuid] == nil { initialModes[uuid] = info.current }
            return info
        }
        // Quartz lists the current main display first. Keep the app's list independent of that order.
        result.sort { ($0.isBuiltin ? 0 : 1, $0.uuid) < ($1.isBuiltin ? 0 : 1, $1.uuid) }
        if result != displays {
            displays = result
            gammaDirty = true
        }
        if gammaDirty {
            gammaDirty = false
            result.forEach(applyBrightness)
        }
        if initialLayout == nil && !result.isEmpty { initialLayout = currentFrames() }
        autoCheck(result)
        trackLayout(result)
    }

    // MARK: - Default HiDPI

    private func shouldAutoEnable(_ d: DisplayInfo) -> Bool {
        guard autoAllowed, canChange(d.id, uuid: d.uuid), !d.isBuiltin, !d.usesVirtualHiDPI, virtuals[d.uuid] == nil else { return false }
        if let saved = profiles[d.uuid] { return saved.enabled }
        guard autoHiDPI, !d.hiDPIActive else { return false }
        // Panels that already offer large Retina modes of their own don't need it.
        let hasOwnRetina = d.allModes.contains { $0.isHiDPI && $0.width * 10 >= d.nativeWidth * 6 }
        return !hasOwnRetina && d.nativeWidth > 0
    }

    private func autoCheck(_ list: [DisplayInfo]) {
        guard change == nil else { return }
        for d in list where !handledUUIDs.contains(d.uuid) {
            guard d.nativeWidth > 0, d.nativeHeight > 0, !d.allModes.isEmpty,
                  canChange(d.id, uuid: d.uuid) else { continue }
            handledUUIDs.insert(d.uuid)
            guard shouldAutoEnable(d) else { continue }
            let uuid = d.uuid
            scheduledEnables.insert(uuid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.scheduledEnables.remove(uuid)
                defer { self.refreshSoon() }
                guard self.change == nil else { self.handledUUIDs.remove(uuid); return }
                guard let panel = self.displays.first(where: { $0.uuid == uuid }), self.shouldAutoEnable(panel) else { return }
                self.enableHiDPI(panel)
            }
            break
        }
    }
}
// MARK: - Wake recovery
extension DisplayManager {

    /// Displays come back from sleep in stages, so check a few times as they settle.
    func scheduleReconcile() {
        invalidate()
        wakeTasks.forEach { $0.cancel() }
        wakeTasks = [1.5, 4.0, 8.0, 14.0].map { delay in
            let task = DispatchWorkItem { [weak self] in
                self?.reconcile()
                if delay == 14 {
                    self?.sleepLayout = nil
                    self?.sleepModes.removeAll()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
            return task
        }
    }

    /// Put every display with an enabled HiDPI profile back the way it was saved:
    /// virtual display present, panel mirroring it, and the saved size and refresh rate.
    func reconcile() {
        guard autoAllowed else { return }
        reload()
        for d in displays where canChange(d.id, uuid: d.uuid) {
            guard change == nil else { break }
            if !d.usesVirtualHiDPI, let prior = sleepModes[d.uuid],
               d.isBuiltin || profiles[d.uuid]?.enabled != true,
               let mode = d.allModes.first(where: { $0.matches(prior) }) {
                _ = DisplaySystem.apply(mode, to: d.id)
            }
            guard !d.isBuiltin, let p = profiles[d.uuid], p.enabled else { continue }
            let target = (p.uiWidth, p.uiHeight)
            let rate = p.refresh ?? d.current?.refresh ?? 60
            if virtuals[d.uuid] != nil, !d.usesVirtualHiDPI {
                debug("reconcile \(d.name): mirror lost, re-mirroring")
                startMirror(d, target: target, refresh: rate, layout: desktopLayout())
            } else if !d.usesVirtualHiDPI && (p.prefersMirror == true || (p.aspect ?? .panel) != .panel) {
                enableHiDPI(d, preferMirror: true)
            } else if let c = d.current, !c.matches(p) {
                // A partial mode list during wake must never replace a saved profile.
                guard let mode = d.allModes.first(where: { $0.matches(p) }) else { continue }
                if DisplaySystem.apply(mode, to: d.controlID) { changedModes.insert(d.uuid) }
                else { message = "无法恢复 \(d.name) 的显示模式。" }
            }
        }
        if change == nil {
            restoreFrames(sleepLayout)
            refreshSoon()
        }
    }

    func debug(_ s: @autoclosure () -> String) {
        if ProcessInfo.processInfo.environment["BD_DEBUG"] != nil { print(s()) }
    }

    /// HiDPI setups are (re)created by `autoCheck` as displays appear, including ones that were on at last quit.
    func restoreProfiles() { autoCheck(displays) }

    /// Called on quit: leave the user with their real displays, un-mirrored and un-dimmed.
    func shutdown() {
        pollTimer?.invalidate()
        wakeTasks.forEach { $0.cancel() }
        change = nil
        changedModes.formUnion(virtuals.keys)
        for d in displays { teardown(uuid: d.uuid, physical: d.id) }
        virtuals.removeAll()
        for d in displays where changedModes.contains(d.uuid) && canChange(d.id, uuid: d.uuid) {
            guard let old = initialModes[d.uuid],
                  let mode = DisplaySystem.modes(of: d.id).first(where: { $0.matches(old) }) else { continue }
            _ = DisplaySystem.apply(mode, to: d.id)
        }
        if changedMain || !changedModes.isEmpty { restoreFrames(initialLayout) }
        if brightness.values.contains(where: { $0 < 0.999 }) { CGDisplayRestoreColorSyncSettings() }
    }
}

// MARK: - Software brightness (gamma dimming)
extension DisplayManager {

    /// `persist: false` while a slider is being dragged; call `saveBrightness()` when it's released.
    func setBrightness(_ value: Double, for info: DisplayInfo, persist: Bool = true) {
        brightness[info.uuid] = value
        if persist { saveBrightness() }
        if value < 0.999 {
            applyBrightness(info)
        } else {
            // At full brightness there is nothing to apply, so the old dimmed gamma table would
            // stay in place: restore the system tables and re-dim the other displays.
            CGDisplayRestoreColorSyncSettings()
            displays.forEach(applyBrightness)
        }
    }

    private func applyBrightness(_ info: DisplayInfo) {
        guard let v = brightness[info.uuid], v < 0.999 else { return }
        let f = CGGammaValue(v)
        CGSetDisplayTransferByFormula(info.id, 0, f, 1, 0, f, 1, 0, f, 1)
    }

    func saveBrightness() {
        defaults.set(brightness, forKey: brightnessKey)
    }

    func store(_ profile: HiDPIProfile) {
        profiles[profile.displayUUID] = profile
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: profilesKey) }
    }
}
