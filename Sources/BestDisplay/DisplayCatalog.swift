import AppKit
import CoreGraphics

/// Cache only nonempty mode lists. A reconnect may initially report no modes.
final class DisplayCatalog {
    private var nameCache: [CGDirectDisplayID: String] = [:]
    private(set) var nativeCache: [String: (Int, Int)] = [:]
    private(set) var rateCache: [String: [Double]] = [:]
    private var modeCache: [CGDirectDisplayID: [DisplayMode]] = [:]

    func invalidate() { modeCache.removeAll() }

    private func cachedModes(of id: CGDirectDisplayID) -> [DisplayMode] {
        if let m = modeCache[id] { return m }
        let m = DisplaySystem.modes(of: id)
        if !m.isEmpty { modeCache[id] = m }   // a display that's still coming online reports none yet
        return m
    }

    func updateNames() {
        let screens = NSScreen.screens
        for s in screens {
            if let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                nameCache[CGDirectDisplayID(num.uint32Value)] = s.localizedName
            }
        }
    }

    func info(id: CGDirectDisplayID, uuid: String, virtualID: CGDirectDisplayID?, aspect: AspectPreset) -> DisplayInfo {
        let all = cachedModes(of: id)
        if CGDisplayIsInMirrorSet(id) == 0, let best = Self.nativeMode(in: all) {
            nativeCache[uuid] = (best.pixelWidth, best.pixelHeight)
        }
        let nativeRates = Set(all.filter { $0.refresh > 0 && $0.isPanelMode(nativeCache[uuid]) }
            .map(\.refresh)).sorted()
        if !nativeRates.isEmpty { rateCache[uuid] = nativeRates }
        let native = nativeCache[uuid] ?? (CGDisplayPixelsWide(id), CGDisplayPixelsHigh(id))

        let source = CGDisplayMirrorsDisplay(id)
        let active = source != 0 && source == virtualID
        let controlID = active ? source : id
        let controlModes = active ? cachedModes(of: controlID) : all
        let current = DisplaySystem.current(controlID)
        let preset = active ? aspect : .panel
        let builtin = CGDisplayIsBuiltin(id) != 0
        let usable = controlModes.filter(\.usable)
        let rates = usable.filter { $0.width == current?.width && $0.height == current?.height && $0.isHiDPI == current?.isHiDPI }
        return DisplayInfo(
            id: id, uuid: uuid,
            name: nameCache[id] ?? (builtin ? "内置显示器" : "显示器 \(id)"),
            isBuiltin: builtin,
            isMain: DisplaySystem.desktopDisplay(for: id) == CGMainDisplayID(),
            nativeWidth: native.0, nativeHeight: native.1,
            controlID: controlID, current: current,
            sliderModes: Self.sliderModes(usable, current: current,
                                          aspect: preset.ratio ?? Double(native.0) / Double(native.1),
                                          minWidth: builtin && !active ? Int(Double(native.0) * 0.4) : 0),
            allModes: usable.sorted { ($0.width, $0.height, $0.refresh) < ($1.width, $1.height, $1.refresh) },
            refreshRates: Set(rates.map(\.refresh)).sorted(), aspect: preset)
    }

    /// Only HiDPI (sharp) modes at the panel's aspect ratio; 1x modes are hidden unless asked for.
    private static func sliderModes(_ modes: [DisplayMode], current: DisplayMode?, aspect: Double, minWidth: Int) -> [DisplayMode] {
        let pool = modes.filter { $0.width >= minWidth && $0.isSharp(aspect: aspect) }
        let rate = current?.refresh ?? 60
        let best = Dictionary(grouping: pool, by: \.label).compactMapValues {
            $0.min { abs($0.refresh - rate) < abs($1.refresh - rate) }
        }
        return best.values.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    /// The panel's native mode: the one IOKit flags as native, else the largest 1x mode.
    /// (TVs and some HDMI sinks list 1x modes larger than the panel itself.)
    static func nativeMode(in modes: [DisplayMode]) -> DisplayMode? {
        let kDisplayModeNativeFlag: UInt32 = 0x0200_0000
        let flat = modes.filter { !$0.isHiDPI }
        let byArea: (DisplayMode, DisplayMode) -> Bool = { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        return flat.filter { $0.cg.ioFlags & kDisplayModeNativeFlag != 0 }.max(by: byArea) ?? flat.max(by: byArea)
    }
}
