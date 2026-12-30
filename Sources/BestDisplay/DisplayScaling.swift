import AppKit
import CoreGraphics
import CVirtualDisplay

extension DisplayManager {
    // MARK: - Resolution

    func setMode(_ mode: DisplayMode, on display: DisplayInfo) {
        guard change == nil else { return }
        guard canChange(display.id, uuid: display.uuid),
              DisplaySystem.desktopDisplay(for: display.id) == display.controlID else {
            message = "显示器已断开或正在使用其他镜像。"
            return
        }
        let layout = desktopLayout()
        if display.usesVirtualHiDPI && !mode.isHiDPI {
            message = "请先关闭 HiDPI，再选择普通分辨率。"
            return
        }
        if display.usesVirtualHiDPI, mode.refresh != display.current?.refresh {
            changeMirrorRate(mode, display: display, layout: layout)
            return
        }
        guard DisplaySystem.apply(mode, to: display.controlID) else {
            restoreDesktopLayout(layout, excludingModesOf: [])
            message = "无法切换显示模式。"
            return
        }
        sleepModes[display.uuid] = nil
        changedModes.insert(display.uuid)
        restoreDesktopLayout(layout, excludingModesOf: [display.id])
        if display.usesVirtualHiDPI || (!display.isBuiltin && mode.isHiDPI) {
            saveHiDPI(mode, for: display, aspect: display.aspect, mirrored: display.usesVirtualHiDPI)
        } else if !display.isBuiltin {
            disableProfile(display.uuid)
        }
        refreshAfterChange(immediate: false)
    }

    private func changeMirrorRate(_ mode: DisplayMode, display: DisplayInfo, layout: DesktopLayout) {
        let panel = display.id
        let source = display.controlID
        guard let old = display.current,
              DisplaySystem.mirror(panel, to: kCGNullDirectDisplay) else {
            message = "无法切换刷新率。"
            return
        }
        let original = DisplaySystem.current(panel)
        let physical = DisplaySystem.modes(of: panel).first {
            $0.isPanelMode((display.nativeWidth, display.nativeHeight)) && $0.refresh == mode.refresh
        }
        func attach(_ selected: DisplayMode) -> Bool {
            guard canChange(panel, uuid: display.uuid) else { return false }
            return DisplaySystem.mirror(panel, to: source, mode: selected) &&
                CGDisplayCopyDisplayMode(source)?.ioDisplayModeID == selected.id
        }
        if let physical, DisplaySystem.apply(physical, to: panel), attach(mode) {
            saveHiDPI(mode, for: display, aspect: display.aspect, mirrored: true)
        } else {
            if CGDisplayMirrorsDisplay(panel) == source {
                _ = DisplaySystem.mirror(panel, to: kCGNullDirectDisplay)
            }
            if let original, canChange(panel, uuid: display.uuid) { _ = DisplaySystem.apply(original, to: panel) }
            if attach(old) {
                message = "该刷新率不可用，已恢复原设置。"
            } else {
                teardown(uuid: display.uuid, physical: panel)
                message = "无法恢复显示设置，请检查系统显示器设置。"
            }
        }
        restoreDesktopLayout(layout, excludingModesOf: [panel])
        refreshAfterChange()
    }

    func setRefresh(_ hz: Double, on display: DisplayInfo) {
        guard let c = display.current,
              let m = DisplaySystem.modes(of: display.controlID).first(where: {
                  $0.width == c.width && $0.height == c.height && $0.isHiDPI == c.isHiDPI && $0.usable && $0.refresh == DisplayPolicy.rate(hz) }) else { return }
        setMode(m, on: display)
    }

    private func saveHiDPI(_ mode: DisplayMode, for display: DisplayInfo, aspect: AspectPreset, mirrored: Bool) {
        retryCounts[display.uuid] = nil
        changedModes.insert(display.uuid)
        store(.updated(profiles[display.uuid], uuid: display.uuid, name: display.name,
                       size: .init(width: mode.width, height: mode.height), rate: mode.refresh,
                       aspect: aspect, mirrored: mirrored))
    }

    private func disableProfile(_ uuid: String) {
        guard var profile = profiles[uuid] else { return }
        profile.enabled = false
        store(profile)
    }

    private func closestMode(_ modes: [DisplayMode], size: (Int, Int), refresh: Double) -> DisplayMode? {
        // Compare scale factors rather than points, so 145% lands on 133% and not on 160%.
        func distance(_ mode: DisplayMode) -> (Double, Double) {
            (abs(log(Double(mode.width) / Double(max(size.0, 1)))), abs(mode.refresh - refresh))
        }
        return modes.min { distance($0) < distance($1) }
    }

    private func nativeHiDPIModes(for display: DisplayInfo) -> [DisplayMode] {
        let aspect = Double(display.nativeWidth) / Double(display.nativeHeight)
        return DisplaySystem.modes(of: display.id).filter {
            $0.usable && $0.isSharp(aspect: aspect)
        }
    }

    /// The sharp mode closest to a wanted size, keeping the refresh rate if possible. Nil when macOS
    /// offers nothing at 200% or below, which is when a virtual display has to stand in.
    func nativeMode(in modes: [DisplayMode], nativeWidth: Int, size: (Int, Int), refresh: Double) -> DisplayMode? {
        let roomy = { (mode: DisplayMode) in mode.width * 2 >= nativeWidth }
        guard modes.contains(where: roomy) else { return nil }
        let sameRate = modes.filter { $0.refresh == DisplayPolicy.rate(refresh) }
        return closestMode(sameRate.contains(where: roomy) ? sameRate : modes, size: size, refresh: refresh)
    }

    func nativeMode(for info: DisplayInfo, size: (Int, Int), refresh: Double) -> DisplayMode? {
        nativeMode(in: nativeHiDPIModes(for: info), nativeWidth: info.nativeWidth, size: size, refresh: refresh)
    }

    private func enableNativeHiDPI(_ info: DisplayInfo, mode: DisplayMode) -> Bool {
        guard !info.isBuiltin, CGDisplayIsInMirrorSet(info.id) == 0 else { return false }
        let layout = desktopLayout()
        guard DisplaySystem.apply(mode, to: info.id) else { return false }
        saveHiDPI(mode, for: info, aspect: .panel, mirrored: false)
        restoreDesktopLayout(layout, excludingModesOf: [info.id])
        refreshAfterChange()
        return true
    }

    /// The size to use when HiDPI is switched on or remote mode is left.
    private func panelSize(_ info: DisplayInfo) -> (Int, Int) {
        let saved = profiles[info.uuid]
        return (saved?.nativeSize ?? saved?.mirrorSize).map { DisplayPolicy.oriented($0.dimensions, like: (info.nativeWidth, info.nativeHeight)) }
            ?? HiDPIPresets.defaultSize(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight)
    }

    func setHiDPI(_ on: Bool, for info: DisplayInfo) {
        guard on != info.hiDPIActive, change == nil else { return }
        guard canChange(info.id, uuid: info.uuid) else {
            message = "请先在系统设置中解除已有镜像。"
            return
        }
        if on { enableHiDPI(info, ui: panelSize(info), aspect: .panel) } else { disableHiDPI(info) }
    }

    /// The virtual display disappears a moment after the mirror is released, and macOS then restores
    /// the mode it last saved for the remaining screens. Switch only once that has happened.
    private func replaceMirrorWithNative(_ info: DisplayInfo, size: (Int, Int), refresh: Double) {
        guard let source = virtuals[info.uuid]?.displayID else { return }
        let layout = desktopLayout()
        guard teardown(uuid: info.uuid, physical: info.id) else { return }
        let operation = ScalingChange(info.uuid)
        change = operation
        Task { @MainActor [weak self, weak operation] in
            var last: Int32?
            var switches = 0
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, let operation, self.change === operation else { return }
                guard self.canChange(info.id, uuid: info.uuid) else { break }
                let current = DisplaySystem.current(info.id)?.id
                defer { last = current }
                guard !DisplaySystem.isOnline(source), let current, current == last else { continue }
                guard let mode = self.nativeMode(for: info, size: size, refresh: refresh) else { continue }
                if current != mode.id {
                    guard switches < 3 else { break }
                    switches += 1
                    _ = DisplaySystem.apply(mode, to: info.id)
                    continue   // confirm on a later pass that macOS kept it
                }
                self.saveHiDPI(mode, for: info, aspect: .panel, mirrored: false)
                self.changedModes.insert(info.uuid)
                self.change = nil
                self.restoreDesktopLayout(layout, excludingModesOf: [info.id])
                self.refreshAfterChange()
                return
            }
            guard let self, let operation, self.change === operation else { return }
            self.change = nil
            self.enableHiDPI(info, ui: info.current.map { ($0.width, $0.height) }, aspect: info.aspect)
            self.message = "未能关闭远控模式，已恢复。"
            self.refreshAfterChange(immediate: false)
        }
    }

    private func scheduleNativeRetry(_ uuid: String) {
        let count = retryCounts[uuid, default: 0]
        guard count < 3 else {
            message = "保存的显示模式暂不可用，已保留当前设置。"
            return
        }
        retryCounts[uuid] = count + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(count + 1)) { [weak self] in
            guard let self, self.profiles[uuid]?.enabled == true else { return }
            self.handledUUIDs.remove(uuid)
            self.reload()
        }
    }

    func enableHiDPI(_ info: DisplayInfo, ui: (Int, Int)? = nil, aspect: AspectPreset? = nil) {
        guard change == nil, canChange(info.id, uuid: info.uuid),
              info.nativeWidth > 0, info.nativeHeight > 0 else { return }
        let layout = desktopLayout()
        let preset = aspect ?? profiles[info.uuid]?.aspect ?? .panel
        let presets = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let defaultSize = HiDPIPresets.defaultSize(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let saved = profiles[info.uuid]
        let requested = ui ?? saved.map { DisplayPolicy.oriented(($0.uiWidth, $0.uiHeight), like: (info.nativeWidth, info.nativeHeight)) } ?? defaultSize
        let refresh = saved?.refresh ?? info.current?.refresh ?? 60
        if preset == .panel {
            // During reconnection an incomplete mode list is transient. Avoid
            // overwriting a working native mode with a different one.
            if ui == nil, aspect == nil, let saved, saved.enabled, saved.nativeSize != nil, saved.prefersMirror != true,
               !info.allModes.contains(where: { $0.matches(saved) }) {
                scheduleNativeRetry(info.uuid)
                return
            }
            // This also moves setups saved by versions that used a virtual display for every size.
            if let mode = nativeMode(for: info, size: requested, refresh: refresh) {
                if enableNativeHiDPI(info, mode: mode) { return }
                if ui == nil, saved?.enabled == true { scheduleNativeRetry(info.uuid) } else { message = "未能开启 HiDPI。" }
                return
            }
        }

        let target = presets.min {
            abs($0.0 - requested.0) + abs($0.1 - requested.1) < abs($1.0 - requested.0) + abs($1.1 - requested.1)
        } ?? defaultSize
        let previous = virtuals[info.uuid]
        let rates = catalog.rateCache[info.uuid] ?? [60]
        let wantRate = rates.first { $0 == DisplayPolicy.rate(refresh) }
            ?? rates.filter { $0 <= 120 }.max() ?? rates.max() ?? 60
        let serial = VirtualFactory.stableSerial(for: info.uuid + (preset == .panel ? "" : preset.rawValue))
        if ui == nil, let saved, saved.enabled, saved.prefersMirror == true,
           let savedRate = saved.refresh, DisplayPolicy.rate(savedRate) != wantRate {
            message = "保存的刷新率暂不可用，已保留当前设置。"
            return
        }
        guard let v = VirtualFactory.make(name: "Best Display – \(info.name)", uiSizes: presets, refreshRates: rates, serial: serial) else {
            message = "无法创建虚拟显示器。"
            return
        }
        guard teardown(uuid: info.uuid, physical: info.id) else {
            retiringVirtualIDs.insert(v.displayID)
            return
        }
        virtuals[info.uuid] = v
        startMirror(info, target: target, refresh: wantRate, layout: layout, aspect: preset, previous: previous)
    }

    /// A newly created source takes time to publish its modes. Wake recovery uses
    /// the existing source and must not overwrite the saved profile.
    func startMirror(_ info: DisplayInfo, target: (Int, Int), refresh: Double, layout: DesktopLayout,
                     aspect: AspectPreset? = nil, previous: CGVirtualDisplay? = nil) {
        let operation = ScalingChange(info.uuid, previous: previous)
        change = operation
        let uuid = info.uuid, physical = info.id, name = info.name
        Task { @MainActor [weak self, weak operation] in
            for attempt in 0...10 {
                if attempt > 0 || aspect != nil {
                    try? await Task.sleep(for: .milliseconds(attempt == 0 ? 700 : 400))
                }
                guard let self, let operation, self.change === operation, let source = self.virtuals[uuid] else { return }
                guard self.canChange(physical, uuid: uuid) else { break }
                let modes = DisplaySystem.modes(of: source.displayID)
                self.debug("attempt \(attempt) vid \(source.displayID) allmodes \(modes.count)")
                guard let mode = modes.first(where: {
                    $0.usable && $0.isHiDPI && ($0.width, $0.height) == target && $0.refresh == DisplayPolicy.rate(refresh)
                }) else { continue }
                guard let actual = self.attachMirror(physical, uuid: uuid, source: source.displayID, mode: mode) else { break }
                if let aspect {
                    self.store(.updated(self.profiles[uuid], uuid: uuid, name: name,
                                        size: .init(width: actual.width, height: actual.height),
                                        rate: actual.refresh, aspect: aspect, mirrored: true))
                }
                self.changedModes.insert(uuid)
                self.change = nil
                self.restoreDesktopLayout(layout, excludingModesOf: [physical])
                self.refreshAfterChange()
                return
            }
            guard let self, let operation, self.change === operation else { return }
            self.abortMirror(uuid, physical, layout)
        }
    }

    private func attachMirror(_ physical: CGDirectDisplayID, uuid: String, source vid: CGDirectDisplayID,
                              mode: DisplayMode) -> DisplayMode? {
        let nativeSize = catalog.nativeCache[uuid]
        let panelMode = DisplaySystem.modes(of: physical).filter { $0.isPanelMode(nativeSize) }
            .min { abs($0.refresh - mode.refresh) < abs($1.refresh - mode.refresh) }
        // WindowServer requires the physical mode and the mirror in separate transactions.
        if let panelMode, panelMode.refresh != mode.refresh || !DisplaySystem.apply(panelMode, to: physical) { return nil }
        guard DisplaySystem.mirror(physical, to: vid, mode: mode), let actual = DisplaySystem.current(vid),
              DisplayPolicy.verifiedMirror(source: CGDisplayMirrorsDisplay(physical), expected: vid,
                                           target: (mode.width, mode.height), requestedRate: mode.refresh,
                                           actual: (actual.width, actual.height), actualRate: actual.refresh,
                                           hiDPI: actual.isHiDPI) else { return nil }
        return actual
    }

    private func abortMirror(_ uuid: String, _ physical: CGDirectDisplayID, _ layout: DesktopLayout) {
        defer {
            change = nil
            refreshAfterChange(immediate: false)
        }
        let previous = change?.previous
        guard teardown(uuid: uuid, physical: physical) else { return }
        message = "切换失败，已保留上次保存的配置。"
        guard canChange(physical, uuid: uuid) else { return }
        if let previous {
            let id = previous.displayID
            guard DisplaySystem.mirror(physical, to: id) else {
                message = "无法恢复显示设置，请检查系统显示器设置。"
                return
            }
            retiringVirtualIDs.remove(id)
            virtuals[uuid] = previous
        }
        restoreDesktopLayout(layout, excludingModesOf: [])
    }

    /// Remote mode: a virtual display in the controlling Mac's screen ratio, shown on this panel.
    func setAspect(_ preset: AspectPreset, for info: DisplayInfo) {
        guard change == nil, !info.isBuiltin, preset != info.aspect else { return }
        guard canChange(info.id, uuid: info.uuid) else {
            message = "请先在系统设置中解除已有镜像。"
            return
        }
        if preset == .panel {
            let size = panelSize(info), refresh = info.current?.refresh ?? 60
            if virtuals[info.uuid] != nil, nativeMode(for: info, size: size, refresh: refresh) != nil {
                replaceMirrorWithNative(info, size: size, refresh: refresh)
            } else {
                enableHiDPI(info, ui: size, aspect: .panel)
            }
            return
        }
        let list = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let height = info.hiDPIActive ? info.current?.height ?? 0 : panelSize(info).1
        enableHiDPI(info, ui: list.min { abs($0.1 - height) < abs($1.1 - height) }, aspect: preset)
    }

    func disableHiDPI(_ info: DisplayInfo) {
        guard change == nil, canChange(info.id, uuid: info.uuid) else { return }
        let layout = desktopLayout()
        guard teardown(uuid: info.uuid, physical: info.id) else { return }

        if !info.usesVirtualHiDPI {
            finishDisable(info, layout: layout)
            return
        }
        restoreDesktopLayout(layout, excludingModesOf: [info.id])
        let operation = ScalingChange(info.uuid)
        change = operation
        // Wait for macOS to restore the physical mode after unmirroring.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak operation] in
            guard let self, let operation, self.change === operation else { return }
            self.finishDisable(info, layout: layout)
            self.change = nil
        }
    }

    private func finishDisable(_ info: DisplayInfo, layout: DesktopLayout) {
        guard disableNativeHiDPI(info) else { return }
        if !info.usesVirtualHiDPI, !info.isBuiltin, profiles[info.uuid] == nil, let mode = info.current, mode.isHiDPI {
            saveHiDPI(mode, for: info, aspect: .panel, mirrored: false)
        }
        sleepModes[info.uuid] = nil
        changedModes.insert(info.uuid)
        disableProfile(info.uuid)
        restoreDesktopLayout(layout, excludingModesOf: [info.id])
        refreshAfterChange(immediate: info.usesVirtualHiDPI)
    }

    private func disableNativeHiDPI(_ info: DisplayInfo) -> Bool {
        if info.isBuiltin { return true }
        guard canChange(info.id, uuid: info.uuid),
              let current = DisplaySystem.current(info.id) else { return false }
        guard current.isHiDPI else { return true }
        let modes = DisplaySystem.modes(of: info.id).filter { !$0.isHiDPI && $0.usable }
        guard CGDisplayIsInMirrorSet(info.id) == 0,
              let mode = closestMode(modes, size: (info.nativeWidth, info.nativeHeight), refresh: current.refresh),
              DisplaySystem.apply(mode, to: info.id) else {
            message = "无法关闭 HiDPI。"
            return false
        }
        return true
    }

    @discardableResult
    func teardown(uuid: String, physical: CGDirectDisplayID) -> Bool {
        guard let virtual = virtuals[uuid] else { return true }
        if DisplaySystem.isOnline(physical), DisplaySystem.uuid(of: physical) == uuid,
           CGDisplayMirrorsDisplay(physical) == virtual.displayID {
            guard DisplaySystem.mirror(physical, to: kCGNullDirectDisplay) else {
                message = "无法移除虚拟显示器。"
                return false
            }
        }
        retiringVirtualIDs.insert(virtual.displayID)
        virtuals[uuid] = nil
        invalidate()
        return true
    }

    /// A physical display went away (unplugged, switched input): release its virtual display so no
    /// invisible screen is left behind, and forget that we handled it so `autoCheck` sets HiDPI up
    /// again from the saved profile when it comes back.
    func dropVirtuals(notIn online: Set<String>) {
        if let uuid = change?.uuid, !online.contains(uuid) { change = nil }
        for (uuid, virtual) in virtuals where !online.contains(uuid) {
            retiringVirtualIDs.insert(virtual.displayID)
            virtuals[uuid] = nil   // the physical side is gone, so there is no mirror to undo
            invalidate()
        }
        handledUUIDs.formIntersection(online)
        retryCounts = retryCounts.filter { online.contains($0.key) }
    }
}
