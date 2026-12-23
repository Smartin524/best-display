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
            message = "请先关闭镜像 HiDPI，再选择普通分辨率。"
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
            message = "无法切换镜像刷新率。"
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
                message = "该刷新率不可用，已恢复原镜像。"
            } else {
                teardown(uuid: display.uuid, physical: panel)
                message = "无法恢复镜像，请检查系统显示器设置。"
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
        modes.min {
            (abs($0.width - size.0) + abs($0.height - size.1), abs($0.refresh - refresh)) <
            (abs($1.width - size.0) + abs($1.height - size.1), abs($1.refresh - refresh))
        }
    }

    private func nativeHiDPIModes(for display: DisplayInfo) -> [DisplayMode] {
        let aspect = Double(display.nativeWidth) / Double(display.nativeHeight)
        return DisplaySystem.modes(of: display.id).filter {
            $0.usable && $0.isSharp(aspect: aspect)
        }
    }

    private func enableNativeHiDPI(_ info: DisplayInfo, size: (Int, Int), refresh: Double, requireExactSize: Bool) -> Bool {
        guard !info.isBuiltin else { return false }
        let ownsMirror = virtuals[info.uuid] != nil
        guard ownsMirror || CGDisplayIsInMirrorSet(info.id) == 0 else { return false }
        let layout = desktopLayout()
        if ownsMirror {
            guard !nativeHiDPIModes(for: info).isEmpty else { return false }
            guard teardown(uuid: info.uuid, physical: info.id) else { return false }
        }
        // Read fresh mode IDs after unmirroring.
        let modes = nativeHiDPIModes(for: info).filter { !requireExactSize || ($0.width, $0.height) == size }
        guard let mode = closestMode(modes, size: size, refresh: refresh),
              DisplaySystem.apply(mode, to: info.id) else { return false }
        saveHiDPI(mode, for: info, aspect: .panel, mirrored: false)
        restoreDesktopLayout(layout, excludingModesOf: [info.id])
        refreshAfterChange()
        return true
    }

    func setHiDPIMode(_ mode: HiDPIMode, for info: DisplayInfo) {
        guard mode != info.hiDPIMode, change == nil else { return }
        guard canChange(info.id, uuid: info.uuid) else {
            message = "请先在系统设置中解除已有镜像。"
            return
        }
        let saved = profiles[info.uuid]
        switch mode {
        case .off:
            disableHiDPI(info)
        case .mirrored:
            let size = saved?.mirrorSize?.dimensions
                ?? HiDPIPresets.defaultSize(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight)
            enableHiDPI(info, ui: size, aspect: .panel, preferMirror: true)
        case .native:
            let size = saved?.nativeSize?.dimensions ?? (info.nativeWidth, info.nativeHeight)
            let layout = desktopLayout()
            if !enableNativeHiDPI(info, size: size, refresh: info.current?.refresh ?? 60, requireExactSize: false) {
                if info.usesVirtualHiDPI, virtuals[info.uuid] == nil {
                    restoreDesktopLayout(layout, excludingModesOf: [info.id])
                    enableHiDPI(info, ui: info.current.map { ($0.width, $0.height) }, aspect: info.aspect, preferMirror: true)
                }
                message = "macOS 没有提供可用的原生 HiDPI 档位。"
            }
        }
    }

    private func scheduleNativeRetry(_ uuid: String) {
        let count = retryCounts[uuid, default: 0]
        guard count < 3 else {
            message = "保存的原生显示模式暂不可用，已保留当前设置。"
            return
        }
        retryCounts[uuid] = count + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(count + 1)) { [weak self] in
            guard let self, self.profiles[uuid]?.enabled == true else { return }
            self.handledUUIDs.remove(uuid)
            self.reload()
        }
    }

    func enableHiDPI(_ info: DisplayInfo, ui: (Int, Int)? = nil, aspect: AspectPreset? = nil, preferMirror: Bool? = nil) {
        guard change == nil, canChange(info.id, uuid: info.uuid),
              info.nativeWidth > 0, info.nativeHeight > 0 else { return }
        let layout = desktopLayout()
        let preset = aspect ?? profiles[info.uuid]?.aspect ?? .panel
        let presets = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let defaultSize = HiDPIPresets.defaultSize(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let saved = profiles[info.uuid]
        let requested = ui ?? saved.map { ($0.uiWidth, $0.uiHeight) } ?? defaultSize
        let refresh = saved?.refresh ?? info.current?.refresh ?? 60
        let prefersMirror = preferMirror ?? saved?.prefersMirror
        // During reconnection an incomplete mode list is transient. Avoid
        // overwriting a working native mode with a different rate or mirror.
        if ui == nil, aspect == nil, let saved, saved.enabled,
           saved.nativeSize != nil, prefersMirror != true, preset == .panel {
            guard info.allModes.contains(where: { $0.matches(saved) }) else {
                scheduleNativeRetry(info.uuid)
                return
            }
        }
        if preset == .panel, prefersMirror != true,
           enableNativeHiDPI(info, size: requested, refresh: refresh, requireExactSize: saved != nil && aspect == nil) { return }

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
            message = "保存的镜像刷新率暂不可用，已保留当前设置。"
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
        message = "镜像切换失败，已保留上次保存的配置。"
        guard canChange(physical, uuid: uuid) else { return }
        if let previous {
            let id = previous.displayID
            guard DisplaySystem.mirror(physical, to: id) else {
                message = "无法恢复原镜像，请检查系统显示器设置。"
                return
            }
            retiringVirtualIDs.remove(id)
            virtuals[uuid] = previous
        }
        restoreDesktopLayout(layout, excludingModesOf: [])
    }

    /// Remote mode: reshape the virtual display to the controlling Mac's screen ratio.
    func setAspect(_ preset: AspectPreset, for info: DisplayInfo) {
        guard info.usesVirtualHiDPI else { return }
        if preset == .panel {
            let size = profiles[info.uuid]?.mirrorSize?.dimensions
            enableHiDPI(info, ui: size, aspect: .panel, preferMirror: true)
            return
        }
        let list = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight, aspect: preset.ratio)
        let curH = info.hiDPIActive ? info.current?.height : nil
        let ui = curH.flatMap { h in list.min { abs($0.1 - h) < abs($1.1 - h) } }
        enableHiDPI(info, ui: ui, aspect: preset, preferMirror: true)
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
            message = "无法关闭原生 HiDPI。"
            return false
        }
        return true
    }

    @discardableResult
    func teardown(uuid: String, physical: CGDirectDisplayID) -> Bool {
        guard let virtual = virtuals[uuid] else { return true }
        if CGDisplayIsOnline(physical) != 0, DisplaySystem.uuid(of: physical) == uuid,
           CGDisplayMirrorsDisplay(physical) == virtual.displayID {
            guard DisplaySystem.mirror(physical, to: kCGNullDirectDisplay) else {
                message = "无法解除 Best Display 镜像。"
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
