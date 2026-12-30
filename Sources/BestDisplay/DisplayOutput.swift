import CoreGraphics
import Foundation

/// The signal sent over the cable: colour depth, pixel encoding and range.
struct OutputMode: Codable, Hashable {
    var depth: UInt32      // bits per component
    var range: UInt32      // 0 limited, 1 full
    var eotf: UInt32       // 0 SDR, otherwise HDR
    var encoding: UInt32   // 0 RGB, 1 YCbCr 4:4:4, 2 YCbCr 4:2:2, 3 YCbCr 4:2:0

    var label: String {
        let names = ["RGB", "YCbCr 4:4:4", "YCbCr 4:2:2", "YCbCr 4:2:0"]
        let name = encoding < 4 ? names[Int(encoding)] : "其他编码"
        return "\(depth) 位 · \(name)" + (encoding == 0 && range == 0 ? "（有限范围）" : "")
    }
}

extension DisplayPolicy {
    /// The output to switch to, or nil to leave the display alone. HDR on or off is the user's
    /// choice in macOS, so a lock only ever picks among outputs with the current EOTF.
    static func output(lock: OutputMode?, current: OutputMode?, available: [OutputMode]) -> OutputMode? {
        guard var wanted = lock, let current else { return nil }
        wanted.eotf = current.eotf
        return wanted != current && available.contains(wanted) ? wanted : nil
    }
}

/// WindowServer's private list of link formats for the active display mode.
extension DisplaySystem {
    private typealias CurrentMode = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> CGError
    private typealias Describe = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutableRawPointer,
                                                 UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> CGError
    // The 16-byte description is passed by value, i.e. in two registers.
    private typealias Configure = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, UInt64, UInt64) -> CGError

    private static let outputCalls: (CurrentMode, Describe, Configure)? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let library = dlopen(path, RTLD_LAZY),
              let mode = dlsym(library, "CGSGetCurrentDisplayMode"),
              let describe = dlsym(library, "SLSGetDisplayOutputModeLinkDescriptions"),
              let configure = dlsym(library, "SLSConfigureDisplayOutputMode") else { return nil }
        return (unsafeBitCast(mode, to: CurrentMode.self), unsafeBitCast(describe, to: Describe.self),
                unsafeBitCast(configure, to: Configure.self))
    }()

    static func outputs(of id: CGDirectDisplayID) -> (current: OutputMode?, all: [OutputMode]) {
        guard let (currentMode, describe, _) = outputCalls else { return (nil, []) }
        var mode: Int32 = -1
        guard currentMode(id, &mode) == .success, mode >= 0 else { return (nil, []) }
        var list = [OutputMode](repeating: OutputMode(depth: 0, range: 0, eotf: 0, encoding: 0), count: 64)
        var count = Int32(list.count), selected: Int32 = -1
        let status = list.withUnsafeMutableBytes { describe(id, mode, $0.baseAddress!, &count, &selected) }
        guard status == .success else { return (nil, []) }
        let all = Array(list.prefix(Int(max(0, count))))
        let current = all.indices.contains(Int(selected)) ? all[Int(selected)] : nil
        return (current, all.filter { $0.depth > 0 })
    }

    static func setOutput(_ output: OutputMode, on id: CGDirectDisplayID) -> CGError {
        guard let (_, _, configure) = outputCalls else { return .notImplemented }
        let low = UInt64(output.depth) | UInt64(output.range) << 32
        let high = UInt64(output.eotf) | UInt64(output.encoding) << 32
        return commit { configure($0, id, low, high) }
    }
}

// MARK: - Colour depth lock
extension DisplayManager {
    private static let outputSettle = 2.0

    /// nil hands the choice back to macOS.
    func lockOutput(_ output: OutputMode?, on info: DisplayInfo) {
        guard change == nil else { return }
        guard canChange(info.id, uuid: info.uuid) else {
            message = "显示器已断开或正在使用其他镜像。"
            return
        }
        let automatic = systemOutputs[info.uuid]
        if output != nil, outputLocks[info.uuid] == nil { systemOutputs[info.uuid] = info.output }
        outputLocks[info.uuid] = output
        outputAttempts[info.uuid] = nil
        if output == nil {
            systemOutputs[info.uuid] = nil
            if let back = DisplayPolicy.output(lock: automatic, current: info.output, available: info.outputs) {
                _ = DisplaySystem.setOutput(back, on: info.id)
            }
        } else {
            enforceOutputs([info])
        }
        refreshAfterChange()
    }

    /// Reconnecting, waking or changing the resolution lets macOS pick the format again.
    func enforceOutputs(_ list: [DisplayInfo]) {
        guard autoAllowed, change == nil, scheduledEnables.isEmpty, sleepLayout == nil else { return }
        for info in list {
            guard let wanted = DisplayPolicy.output(lock: outputLocks[info.uuid], current: info.output, available: info.outputs),
                  canChange(info.id, uuid: info.uuid) else { continue }
            let now = Date()
            let recent = outputAttempts[info.uuid, default: []].filter { now.timeIntervalSince($0) < 60 }
            if let last = recent.last, now.timeIntervalSince(last) < Self.outputSettle { continue }
            // Every switch blanks the screen briefly: don't fight another app over it.
            guard recent.count < 4 else {
                message = "\(info.title) 的色深没能保持，稍后再试。"
                continue
            }
            outputAttempts[info.uuid] = recent + [now]
            if DisplaySystem.setOutput(wanted, on: info.id) != .success {
                message = "无法切换 \(info.title) 的色深。"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.outputSettle + 0.1) { [weak self] in self?.refresh() }
        }
    }
}
