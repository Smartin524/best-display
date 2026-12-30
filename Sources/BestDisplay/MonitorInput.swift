import Foundation

/// The inputs of a monitor, by the number it uses for each.
struct MonitorInputs: Codable, Equatable {
    var current: Int
    var options: [Int]
    /// Names for numbers outside the standard, learned from the cable this Mac is on.
    var names: [Int: String] = [:]

    static let common = [0x11, 0x12, 0x0F, 0x10, 0x1B]
    private static let standard = [0x01: "VGA 1", 0x02: "VGA 2", 0x03: "DVI 1", 0x04: "DVI 2", 0x0F: "DP 1", 0x10: "DP 2",
                                   0x11: "HDMI 1", 0x12: "HDMI 2", 0x1B: "USB-C"]

    func label(_ input: Int) -> String { Self.standard[input] ?? names[input] ?? "接口 \(input)" }

    /// Monitors leave inputs out of their own list, even the one in use, so keep every one seen.
    static func merged(current: Int, reported: [Int], saved: Self?, connection: String?) -> Self {
        var result = Self(current: current, options: saved?.options ?? [], names: saved?.names ?? [:])
        for input in (reported.isEmpty && result.options.isEmpty ? common : reported) + [current]
        where !result.options.contains(input) { result.options.append(input) }
        // On first sight the monitor is showing this Mac, so its cable tells what the number means.
        if saved == nil, standard[current] == nil, let connection { result.names[current] = connection }
        return result
    }
}

extension DDC {
    static let input: UInt8 = 0x60

    /// The part of the capabilities text that lists inputs: "...60(11 0F )...".
    static func inputs(in capabilities: String) -> [Int] {
        guard let vcp = capabilities.range(of: "vcp(", options: .caseInsensitive),
              let list = capabilities[vcp.upperBound...].firstMatch(of: #/(?:^|[\s)])60\s*\(([0-9A-Fa-f\s]*)\)/#) else { return [] }
        return list.1.split(whereSeparator: \.isWhitespace).compactMap { Int($0, radix: 16) }.filter { $0 > 0 }
    }

    static func capabilitiesQuery(_ offset: Int) -> [UInt8] {
        sealed([0x83, 0xF3, UInt8(offset >> 8 & 0xFF), UInt8(offset & 0xFF)])
    }

    /// One piece of the text; empty at the end, nil if the answer is damaged.
    static func capabilitiesPart(_ reply: [UInt8], offset: Int) -> [UInt8]? {
        guard reply.count > 5, reply[0] == 0x6E, reply[1] & 0x80 != 0, reply[2] == 0xE3 else { return nil }
        let length = Int(reply[1] & 0x7F)
        guard length >= 3, reply.count > length + 2, Int(reply[3]) << 8 | Int(reply[4]) == offset,
              reply[..<(length + 2)].reduce(UInt8(0x50), ^) == reply[length + 2] else { return nil }
        return Array(reply[5..<(length + 2)])
    }
}

extension DisplayManager {
    func findInputs(_ info: DisplayInfo) {
        let saved = knownInputs[info.uuid]
        monitorLink?.readInputs(info.identity, list: saved == nil) { [weak self] current, reported in
            guard let self, let current, self.displays.contains(where: { $0.uuid == info.uuid }) else { return }
            self.knownInputs[info.uuid] = .merged(current: current, reported: reported, saved: self.knownInputs[info.uuid],
                                                  connection: info.connection)
        }
    }

    /// The picture leaves this Mac, so there may be nothing to read afterwards.
    func switchInput(_ input: Int, on info: DisplayInfo) {
        guard let inputs = knownInputs[info.uuid], inputs.options.contains(input), input != inputs.current else { return }
        monitorLink?.writeInput(input, identity: info.identity) { [weak self] sent in
            if !sent { self?.message = "显示器没有响应输入源切换。" }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            self.monitorLink?.readInputs(info.identity, list: false) { current, _ in
                guard let current else { return }
                self.knownInputs[info.uuid]?.current = current
                if current != input { self.message = "输入源没有切换，那个接口可能没有信号。" }
            }
        }
    }
}
