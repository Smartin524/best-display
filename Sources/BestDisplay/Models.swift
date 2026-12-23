import CoreGraphics
import Foundation

struct DisplayMode: Identifiable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.matches(rhs) && lhs.pixelWidth == rhs.pixelWidth && lhs.pixelHeight == rhs.pixelHeight
    }

    let cg: CGDisplayMode
    var id: Int32 { cg.ioDisplayModeID }
    var width: Int { cg.width }
    var height: Int { cg.height }
    var pixelWidth: Int { cg.pixelWidth }
    var pixelHeight: Int { cg.pixelHeight }
    var refresh: Double { DisplayPolicy.rate(cg.refreshRate) }
    var isHiDPI: Bool { cg.pixelWidth > cg.width }
    func isPanelMode(_ size: (Int, Int)?) -> Bool {
        usable && !isHiDPI && pixelWidth == size?.0 && pixelHeight == size?.1
    }
    func matches(_ other: DisplayMode) -> Bool {
        width == other.width && height == other.height && refresh == other.refresh && isHiDPI == other.isHiDPI
    }
    var usable: Bool { cg.isUsableForDesktopGUI() }
    func isSharp(aspect: Double) -> Bool {
        isHiDPI && abs(Double(width) / Double(height) - aspect) < 0.02
    }
    func matches(_ profile: HiDPIProfile) -> Bool {
        DisplayPolicy.matches(width: width, height: height, hiDPI: isHiDPI, hz: refresh, profile: profile)
    }
    var label: String { "\(width) × \(height)" }
}

/// Screen shape of the Mac you control this display from ("remote mode").
enum AspectPreset: String, CaseIterable, Codable {
    case panel, r16x9, r16x10, air13, air15, r3x2
    private var option: (label: String, ratio: Double?) {
        switch self {
        case .panel: ("关闭（跟随面板）", nil)
        case .r16x9: ("16:9", 16.0 / 9)
        case .air13: ("MacBook Air 13″", 2560.0 / 1664)
        case .air15: ("MacBook Air 15″", 2880.0 / 1864)
        case .r16x10: ("16:10", 1.6)
        case .r3x2: ("3:2", 1.5)
        }
    }
    var label: String { option.label }
    var ratio: Double? { option.ratio }
}

enum HiDPIMode: String, CaseIterable {
    case off = "关闭 HiDPI", native = "原生 HiDPI", mirrored = "镜像 HiDPI"
}

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    var uuid: String
    var name: String
    var isBuiltin: Bool
    var isMain: Bool
    /// Native panel resolution in pixels.
    var nativeWidth: Int
    var nativeHeight: Int
    /// The display that actually owns the framebuffer (our virtual display when HiDPI is on).
    var controlID: CGDirectDisplayID
    var usesVirtualHiDPI: Bool { controlID != id }
    var hiDPIActive: Bool { usesVirtualHiDPI || (!isBuiltin && current?.isHiDPI == true) }
    var hiDPIMode: HiDPIMode {
        if usesVirtualHiDPI { return .mirrored }
        return hiDPIActive ? .native : .off
    }
    var current: DisplayMode?
    /// Modes shown in the resolution slider, ascending by size.
    var sliderModes: [DisplayMode]
    var allModes: [DisplayMode]
    /// Refresh rates available at the current size (Hz, ascending).
    var refreshRates: [Double]
    var aspect: AspectPreset

    var subtitle: String {
        guard let c = current else { return "—" }
        var s = c.label
        if usesVirtualHiDPI { s += " · 镜像 HiDPI" }
        else if c.isHiDPI { s += isBuiltin ? " · HiDPI" : " · 原生 HiDPI" }
        if c.refresh > 0 { s += " · \(DisplayPolicy.rateLabel(c.refresh))" }
        return s
    }
}

/// One saved HiDPI setup per physical display.
struct HiDPIProfile: Codable, Equatable {
    var displayUUID: String
    var displayName: String
    var enabled: Bool
    var uiWidth: Int
    var uiHeight: Int
    var refresh: Double? = nil
    var aspect: AspectPreset? = nil
    var prefersMirror: Bool? = nil
    var nativeSize: Size? = nil
    var mirrorSize: Size? = nil

    /// Native, mirrored and remote sizes are independent. Only remember a verified switch.
    static func updated(_ previous: Self?, uuid: String, name: String, size: Size, rate: Double,
                        aspect: AspectPreset, mirrored: Bool) -> Self {
        Self(displayUUID: uuid, displayName: name, enabled: true, uiWidth: size.width, uiHeight: size.height,
             refresh: rate, aspect: aspect, prefersMirror: mirrored ? true : nil,
             nativeSize: mirrored ? previous?.nativeSize : size,
             mirrorSize: mirrored && aspect == .panel ? size : previous?.mirrorSize)
    }

    struct Size: Codable, Equatable {
        var width: Int
        var height: Int

        var dimensions: (Int, Int) { (width, height) }
    }
}

enum HiDPIPresets {
    /// "Looks like" sizes offered for a panel of the given native size.
    static func sizes(nativeWidth w: Int, nativeHeight h: Int, aspect: Double? = nil) -> [(Int, Int)] {
        guard w > 0, h > 0 else { return [] }
        let base = baseSizes(nativeWidth: w, nativeHeight: h)
        guard let a = aspect, abs(a - Double(w) / Double(h)) > 0.01 else { return base }
        // Remote mode: keep the heights, reshape the width to the controller's screen.
        var out: [(Int, Int)] = []
        for (_, uh) in base {
            let uw = Int((Double(uh) * a / 8).rounded()) * 8
            if !out.contains(where: { $0.0 == uw }) { out.append((uw, uh)) }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    private static func baseSizes(nativeWidth w: Int, nativeHeight h: Int) -> [(Int, Int)] {
        // Keep previously saved sizes and fill the gaps in 1/32-panel steps.
        // On large panels avoid raising the old maximum render size beyond 5K.
        let legacy = [2.0, 1.75, 1.6, 1.5, 4.0 / 3.0, 1.25].map { 1 / $0 }
        let limit = max(0.8, 2560.0 / Double(max(w, h)))
        let extra = (16...32).map { Double($0) / 32 }.filter { fraction in
            fraction <= limit && !legacy.contains { abs($0 - fraction) < 1.0 / 64 }
        }
        let widths = Set((legacy + extra).map { Int((Double(w) * $0 / 8).rounded()) * 8 })
        return widths.sorted().compactMap { width in
            let height = Int((Double(width) * Double(h) / Double(w) / 2).rounded()) * 2
            guard width > 0, height > 0 else { return nil }
            return (width, height)
        }
    }

    static func defaultSize(nativeWidth w: Int, nativeHeight h: Int, aspect: Double? = nil) -> (Int, Int) {
        let list = sizes(nativeWidth: w, nativeHeight: h, aspect: aspect)
        let want = Double(h) * 0.75
        return list.min { abs(Double($0.1) - want) < abs(Double($1.1) - want) } ?? (w / 2, h / 2)
    }
}
