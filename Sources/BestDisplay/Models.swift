import CoreGraphics
import Foundation

struct DisplayMode: Identifiable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.matches(rhs) && lhs.pixelWidth == rhs.pixelWidth && lhs.pixelHeight == rhs.pixelHeight
    }

    /// Missing for sharp modes that macOS supports but leaves out of its public list.
    let cg: CGDisplayMode?
    let id: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refresh: Double
    let ioFlags: UInt32
    let usable: Bool
    var isHidden: Bool { cg == nil }
    var isHiDPI: Bool { pixelWidth > width }

    init(cg: CGDisplayMode) {
        self.cg = cg
        id = cg.ioDisplayModeID
        (width, height) = (cg.width, cg.height)
        (pixelWidth, pixelHeight) = (cg.pixelWidth, cg.pixelHeight)
        refresh = DisplayPolicy.rate(cg.refreshRate)
        ioFlags = cg.ioFlags
        usable = cg.isUsableForDesktopGUI()
    }

    static let descriptionLength = 212
    /// Reads WindowServer's private mode record. Nil unless it is a sharp mode of the kind left out
    /// of the public list, or if the record doesn't look as expected.
    init?(hidden bytes: [UInt8], number: Int32) {
        guard bytes.count == Self.descriptionLength else { return nil }
        func word(_ offset: Int) -> UInt32 { bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) } }
        let hiddenFlag: UInt32 = 0x0020_0000
        guard word(0) == UInt32(bitPattern: number), word(4) & hiddenFlag != 0, Float(bitPattern: word(208)) == 2,
              (360...16384).contains(word(8)), (360...16384).contains(word(12)),
              word(200) == word(8) * 2, word(204) == word(12) * 2 else { return nil }
        let hz = DisplayPolicy.rate(Double(word(188)) / 65536)
        guard hz > 0, hz < 1000 else { return nil }
        cg = nil
        id = number
        (width, height) = (Int(word(8)), Int(word(12)))
        (pixelWidth, pixelHeight) = (Int(word(200)), Int(word(204)))
        refresh = hz
        ioFlags = word(192)
        usable = true
    }

    func isPanelMode(_ size: (Int, Int)?) -> Bool {
        usable && !isHiDPI && pixelWidth == size?.0 && pixelHeight == size?.1
    }
    func matches(_ other: DisplayMode) -> Bool {
        width == other.width && height == other.height && refresh == other.refresh && isHiDPI == other.isHiDPI
    }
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
        case .panel: ("关闭", nil)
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

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    var uuid: String
    var name: String
    var identity: DisplayIdentity
    /// How the monitor is plugged in ("HDMI", "USB-C"), when known.
    var connection: String?
    var title: String { connection.map { "\(identity.baseName) · \($0)" } ?? name }
    var isBuiltin: Bool
    var isMain: Bool
    /// Native panel resolution in pixels.
    var nativeWidth: Int
    var nativeHeight: Int
    /// The display that actually owns the framebuffer (our virtual display when HiDPI is on).
    var controlID: CGDirectDisplayID
    /// The desktop shown on this panel and its place in the arrangement.
    var desktopID: CGDirectDisplayID
    var bounds: CGRect
    var usesVirtualHiDPI: Bool { controlID != id }
    var hiDPIActive: Bool { usesVirtualHiDPI || (!isBuiltin && current?.isHiDPI == true) }
    var remoteMode: Bool { usesVirtualHiDPI && aspect != .panel }
    var current: DisplayMode?
    /// Modes shown in the resolution slider, ascending by size.
    var sliderModes: [DisplayMode]
    var allModes: [DisplayMode]
    /// Refresh rates available at the current size (Hz, ascending).
    var refreshRates: [Double]
    var aspect: AspectPreset
    /// The link format in use, and those possible at the current mode.
    var output: OutputMode?
    var outputs: [OutputMode]
    /// Degrees the picture is turned, and whether macOS can turn it.
    var rotation = 0
    var canRotate = false

    /// Windows-style scaling: 1 means one point per panel pixel, 2 means text twice as large.
    func scale(_ mode: DisplayMode) -> Double {
        // Remote mode reshapes the width and keeps the height.
        aspect == .panel ? Double(nativeWidth) / Double(max(mode.width, 1)) : Double(nativeHeight) / Double(max(mode.height, 1))
    }

    /// Scale and rate only, for the menu.
    var shortSubtitle: String {
        guard let c = current else { return "—" }
        let scale = ScaleTicks.label(scale(c))
        return c.refresh > 0 ? "\(scale) · \(DisplayPolicy.rateLabel(c.refresh))" : scale
    }

    var subtitle: String {
        guard let c = current else { return "—" }
        var s = c.label
        if c.isHiDPI { s += " · HiDPI" }
        if remoteMode { s += " · 远控模式" }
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
