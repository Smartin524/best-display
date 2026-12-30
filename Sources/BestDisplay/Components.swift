import SwiftUI

// MARK: - Settings window building blocks

/// A titled group of settings, laid straight on the window.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.bottom, 4)
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Name on the left, control on the right, as in System Settings.
struct SettingsRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            content
        }
    }
}

struct DisplayNotice: View {
    @EnvironmentObject private var manager: DisplayManager
    var body: some View {
        if let message = manager.message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DisplayIcon: View {
    let info: DisplayInfo
    var size: CGFloat = 38

    var body: some View {
        Image(systemName: info.isBuiltin ? "laptopcomputer" : "display")
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(info.hiDPIActive ? Color.white : Color.primary)
            .frame(width: size, height: size)
            .glassEffect(info.hiDPIActive ? Glass.regular.tint(.accentColor) : .regular,
                         in: .rect(cornerRadius: size * 0.3))
    }
}

// MARK: - Controls

struct MainDisplayControl: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if info.isMain {
            Label("主显示器", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Button("设为主屏") { manager.setMainDisplay(info) }
                .buttonStyle(.glass)
                .disabled(manager.change != nil)
        }
    }
}

/// Switches a display off without unplugging it.
struct DisplayPowerToggle: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        Toggle("开启显示器", isOn: Binding(get: { true }, set: { if !$0 { manager.turnOff(info) } }))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            .disabled(manager.change != nil || !manager.canTurnOff(info))
            .help(manager.canTurnOff(info) ? "关闭此显示器，窗口会移到其他屏幕。" : "至少要保留一块开启的显示器。")
    }
}

struct OffDisplayRow: View {
    @EnvironmentObject var manager: DisplayManager
    let entry: OffDisplay

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isBuiltin ? "laptopcomputer" : "display").frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                Text(entry.twin == nil ? "已关闭" : "已关闭 · 另一路断开时自动开启").font(.caption)
            }
            Spacer(minLength: 2)
            Toggle("开启显示器", isOn: Binding(get: { false }, set: { if $0 { manager.turnOn(entry) } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .disabled(manager.change != nil)
        }
        .foregroundStyle(.secondary)
    }
}

/// One monitor on two cables shows up as two desktops, one of which can't be seen.
struct TwinNotice: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if !info.isMain, let twin = manager.twin(of: info) {
            Label("与 \(twin.connection ?? twin.name) 是同一台，可关掉没在用的一路", systemImage: "cable.connector")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// An icon, a slider and its value, so that sliders line up under each other.
struct SliderRow<Control: View>: View {
    let symbol: String
    let value: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            control
            Text(value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// Scaling as a percentage, like Windows: 100% is the panel's native size, more means larger text.
struct ScaleSlider: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    @State private var preview: Int?
    private var modes: [DisplayMode] { info.sliderModes.reversed() }

    // Follow macOS directly except during a drag. A reconnect can shrink the list.
    private var index: Int {
        if let preview { return min(max(preview, 0), max(modes.count - 1, 0)) }
        return modes.firstIndex { $0.width == info.current?.width && $0.height == info.current?.height } ?? 0
    }

    var body: some View {
        let stops = modes.map(info.scale)
        if let low = stops.first, let high = stops.last, low < high {
            SliderRow(symbol: "textformat.size", value: ScaleTicks.label(stops[index])) {
                Slider(value: Binding(get: { stops[index] }, set: { value in
                    preview = stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) }
                }), in: low...high) { editing in
                    guard !editing, preview != nil, modes.indices.contains(index) else { return }
                    manager.setMode(modes[index], on: info)
                    preview = nil
                }
                .overlay(alignment: .bottom) { ScaleTicks(stops: stops).offset(y: 15) }
            }
            .padding(.bottom, 15)
            .help("缩放比例，越大文字越大。当前 \(modes[index].label)")
            .onChange(of: info.sliderModes.map(\.id)) { preview = nil }
            .disabled(manager.change != nil)
        }
    }
}

/// A line at every available size, with numbers under the round ones.
struct ScaleTicks: View {
    let stops: [Double]
    private static let inset: CGFloat = 10   // the knob's centre stops this far from the ends

    static func label(_ scale: Double) -> String { "\(Int((scale * 100).rounded()))%" }

    /// Both ends first, then multiples of 25%, then the rest, as long as they don't collide.
    static func labelled(_ stops: [Double], width: CGFloat, spacing: CGFloat = 30) -> [Int] {
        guard let low = stops.first, let high = stops.last, low < high else { return [] }
        let ends = [0, stops.count - 1]
        let round = stops.indices.filter { Int((stops[$0] * 100).rounded()) % 25 == 0 }
        let rest = stops.count <= 5 ? Array(stops.indices) : []
        var chosen: [Int] = []
        for i in ends + round + rest where chosen.allSatisfy({ abs(stops[$0] - stops[i]) / (high - low) * width >= spacing }) {
            chosen.append(i)
        }
        return chosen.sorted()
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - Self.inset * 2
            let labelled = Self.labelled(stops, width: width)
            ForEach(stops.indices, id: \.self) { i in
                let x = Self.inset + (stops[i] - stops[0]) / (stops[stops.count - 1] - stops[0]) * width
                let major = labelled.contains(i)
                Capsule().fill(.secondary.opacity(major ? 0.8 : 0.4))
                    .frame(width: 1.5, height: major ? 6 : 4)
                    .position(x: x, y: major ? 3 : 2)
                if major {
                    Text(Self.label(stops[i])).font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize().position(x: x, y: 13)
                }
            }
        }
        .frame(height: 18)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct DisplaySummary: View {
    let info: DisplayInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(info.title).truncationMode(.middle)
            Text(info.shortSubtitle).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .help("\(info.title)\n\(info.subtitle)")
    }
}

struct BrightnessSlider: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    @State private var dragged: Double?

    var body: some View {
        let hardware = manager.hardware[info.uuid]
        let value = dragged ?? hardware?.fraction ?? manager.brightness[info.uuid] ?? 1
        let binding = Binding<Double>(get: { value }, set: {
            dragged = $0
            manager.setBrightness($0, for: info, persist: false)
        })
        SliderRow(symbol: hardware == nil ? "circle.lefthalf.filled" : "sun.max",
                  value: value.formatted(.percent.precision(.fractionLength(0)))) {
            Slider(value: binding, in: (hardware == nil ? 0.2 : 0)...1) { editing in
                guard !editing else { return }
                manager.setBrightness(dragged ?? value, for: info)
                dragged = nil
            }
        }
        .help(hardware == nil ? "软件调暗：只压暗画面，不改变背光。" : "调节显示器自身的背光亮度。")
    }
}

/// The menu and settings window share the same picker behavior during display changes.
struct DisplayPicker<Value: Hashable>: View {
    @EnvironmentObject private var manager: DisplayManager
    let title: String
    let values: [Value]
    let selected: Value
    let label: (Value) -> String
    let select: (Value) -> Void

    var body: some View {
        Picker(title, selection: Binding(get: { selected }, set: select)) {
            ForEach(values, id: \.self) { Text(label($0)).tag($0) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize()
        .disabled(manager.change != nil)
    }
}

/// The menu only needs this while HiDPI is off; the settings window always shows it.
struct HiDPIToggle: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        Toggle("HiDPI", isOn: Binding(get: { info.hiDPIActive }, set: { manager.setHiDPI($0, for: info) }))
            .toggleStyle(.switch)
            .disabled(manager.change != nil)
            .help("让文字更清晰，并可以调整缩放比例。")
    }
}

struct RatePicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if info.refreshRates.count > 1 {
            DisplayPicker(title: "刷新率", values: info.refreshRates,
                          selected: info.current?.refresh ?? 60, label: DisplayPolicy.rateLabel) {
                manager.setRefresh($0, on: info)
            }
            .help("刷新率。可选项取决于当前分辨率。")
        }
    }
}

struct OutputPicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        let lock = manager.outputLocks[info.uuid]
        let usable = info.outputs.filter { $0.eotf == info.output?.eotf }
        let missing = lock.map { !usable.contains($0) } ?? false
        DisplayPicker(title: "色深", values: [nil] + usable + (missing ? [lock] : []), selected: lock, label: {
            guard let mode = $0 else { return lock == nil ? "自动（\(info.output?.label ?? "未知")）" : "自动" }
            return mode == lock && missing ? "\(mode.label)（当前不可用）" : mode.label
        }) { manager.lockOutput($0, on: info) }
        .help("锁定后，重连、唤醒或换分辨率都会恢复这个色深。画面出现局部花屏或变色时，可以试试 8 位 RGB。")
    }
}

struct InputPicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if manager.hardware[info.uuid] != nil, let inputs = manager.knownInputs[info.uuid], inputs.options.count > 1 {
            DisplayPicker(title: "输入源", values: inputs.options, selected: inputs.current, label: inputs.label) {
                manager.switchInput($0, on: info)
            }
            .help("让显示器改为显示另一个接口上的设备，和按显示器上的信号源按键一样。")
        }
    }
}

struct RotationPicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        DisplayPicker(title: "旋转", values: DisplayRotation.angles, selected: info.rotation,
                      label: DisplayRotation.label) { manager.rotate(info, to: $0) }
            .disabled(!manager.canRotate(info))
            .help("括号里是显示器本身要转的方向，面对屏幕看。15 秒内不确认会自动恢复。远控模式下不可用。")
    }
}

struct AspectPicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        DisplayPicker(title: "远控模式", values: AspectPreset.allCases,
                      selected: info.aspect, label: \.label) { manager.setAspect($0, for: info) }
            .disabled(info.rotation != 0)
            .help("从另一台电脑远程控制这台 Mac 时，让画面比例与那台电脑的屏幕一致。这块显示器上可能出现黑边。")
    }
}
