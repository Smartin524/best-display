import AppKit
import CoreGraphics
import CVirtualDisplay

enum VirtualFactory {
    static let vendor: UInt32 = 0x4244
    /// Creates a virtual HiDPI display that offers every given "looks like" size.
    static func make(name: String, uiSizes: [(Int, Int)], refreshRates: [Double], serial: UInt32) -> CGVirtualDisplay? {
        guard let maxW = uiSizes.map({ $0.0 }).max(), let maxH = uiSizes.map({ $0.1 }).max() else { return nil }
        let d = CGVirtualDisplayDescriptor()
        d.queue = DispatchQueue.main
        d.name = name
        d.maxPixelsWide = UInt32(maxW * 2)
        d.maxPixelsHigh = UInt32(maxH * 2)
        // ~220 ppi physical size so macOS treats it as a Retina panel.
        d.sizeInMillimeters = CGSize(width: Double(maxW) * 25.4 / 110.0, height: Double(maxH) * 25.4 / 110.0)
        d.vendorID = vendor
        d.productID = 0x0001
        d.serialNum = serial
        guard let v = CGVirtualDisplay(descriptor: d) else { return nil }
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 1
        let rates = refreshRates.isEmpty ? [60] : refreshRates
        s.modes = uiSizes.flatMap { size in rates.map { CGVirtualDisplayMode(width: UInt32(size.0), height: UInt32(size.1), refreshRate: $0) } }
        guard v.apply(s) else { return nil }
        return v
    }
    /// Serial for the virtual display, identical on every launch so macOS remembers its
    /// arrangement and settings. (`String.hashValue` is randomly seeded per process.)
    static func stableSerial(for uuid: String) -> UInt32 {
        var h: UInt32 = 2166136261                       // FNV-1a
        for b in uuid.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return h == 0 ? 1 : h
    }
}
