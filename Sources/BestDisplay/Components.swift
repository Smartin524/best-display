import SwiftUI

// MARK: - Liquid Glass building blocks

/// A titled section drawn on a Liquid Glass card.
struct GlassCard<Content: View>: View {
    var title: String? = nil
    var symbol: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                if let symbol {
                    Label(title, systemImage: symbol).font(.headline)
                } else {
                    Text(title).font(.headline)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

/// Small glass capsule used for values and status.
struct GlassChip: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium).monospacedDigit())
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .glassEffect(tint.map { Glass.regular.tint($0.opacity(0.55)) } ?? .regular, in: .capsule)
    }
}

/// Icon + title on the left, control on the right.
struct ControlRow<Control: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack {
            Label(title, systemImage: symbol).font(.callout)
            Spacer(minLength: 8)
            control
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
            Button("设为主显示器") { manager.setMainDisplay(info) }
                .buttonStyle(.glass)
                .disabled(!manager.changingHiDPI.isEmpty)
        }
    }
}

/// Slider that steps through a list of resolutions ("文字更大" ↔ "空间更大").
struct ResolutionSlider: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    @State private var index: Double = 0
    @State private var editing = false

    private var modes: [DisplayMode] { info.sliderModes }
    private var currentIndex: Int {
        guard let c = info.current else { return 0 }
        return modes.firstIndex(where: { $0.width == c.width && $0.height == c.height }) ?? 0
    }
    /// `index` kept inside the current list, which can shrink while the view is alive.
    private var clamped: Int { min(max(Int(index.rounded()), 0), max(modes.count - 1, 0)) }

    var body: some View {
        if modes.count > 1 {
            VStack(spacing: 4) {
                HStack {
                    Label("分辨率", systemImage: "arrow.up.left.and.arrow.down.right").font(.callout)
                    Spacer()
                    GlassChip(text: modes[clamped].label)
                }
                // No `step:` so the system doesn't draw its own faint dots; we snap and draw clear ticks ourselves.
                Slider(value: Binding(get: { Double(clamped) }, set: { index = $0.rounded() }),
                       in: 0...Double(modes.count - 1)) { isEditing in
                    editing = isEditing
                    if !isEditing { manager.setMode(modes[clamped], on: info) }
                }
                .overlay { SliderTicks(count: modes.count) }
                .padding(.bottom, 6)
                HStack {
                    Text("文字更大").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    Text("空间更大").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .onAppear { index = Double(currentIndex) }
            .onChange(of: info.subtitle) { _, _ in if !editing { index = Double(currentIndex) } }
            .onChange(of: modes.map(\.id)) { _, _ in if !editing { index = Double(currentIndex) } }
            .disabled(!manager.changingHiDPI.isEmpty)
        } else if let mode = modes.first, info.hiDPIMode == .native {
            ControlRow(title: "分辨率", symbol: "arrow.up.left.and.arrow.down.right") {
                Text("\(mode.label)（唯一档位）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Clear tick marks under the track, aligned with where the thumb stops.
struct SliderTicks: View {
    let count: Int
    private let inset: CGFloat = 11   // half the thumb width

    var body: some View {
        GeometryReader { g in
            ForEach(0..<count, id: \.self) { i in
                let x = inset + (g.size.width - 2 * inset) * CGFloat(i) / CGFloat(max(count - 1, 1))
                Capsule()
                    .fill(Color.primary.opacity(0.45))
                    .frame(width: 2, height: 9)
                    .position(x: x, y: g.size.height / 2 + 11)
            }
        }
        .allowsHitTesting(false)
    }
}

struct BrightnessSlider: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        let binding = Binding<Double>(
            get: { manager.brightness[info.uuid] ?? 1 },
            set: { manager.setBrightness($0, for: info, persist: false) })
        HStack(spacing: 8) {
            Image(systemName: "sun.min").foregroundStyle(.secondary)
            Slider(value: binding, in: 0.2...1) { editing in
                if !editing { manager.saveBrightness() }
            }
            Image(systemName: "sun.max").foregroundStyle(.secondary)
        }
        .help("软件调光（伽马）。暂不支持硬件 DDC 亮度。")
    }
}

struct HiDPIModePicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if !info.isBuiltin || info.usesVirtualHiDPI {
            ControlRow(title: "缩放模式", symbol: "sparkles") {
                if manager.changingHiDPI.contains(info.uuid) {
                    Text("切换中…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("缩放模式", selection: Binding(
                        get: { info.hiDPIMode },
                        set: { manager.setHiDPIMode($0, for: info) })) {
                        ForEach(HiDPIMode.allCases) { mode in
                            if !info.isBuiltin || mode != .native {
                                Text(mode.label).tag(mode)
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .disabled(!manager.changingHiDPI.isEmpty)
                }
            }
            .help("原生 HiDPI 使用实体屏的系统档位。镜像 HiDPI 提供更多档位，并增加一块虚拟屏。")
            if info.hiDPIMode == .native {
                let count = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight).count
                if count > info.sliderModes.count {
                    HStack {
                        Text("原生可用 \(info.sliderModes.count) 档")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("切换到镜像（\(count) 档预设）") {
                            manager.setHiDPIMode(.mirrored, for: info)
                        }
                        .buttonStyle(.link)
                        .disabled(!manager.changingHiDPI.isEmpty)
                        .help("创建虚拟显示器并镜像到此屏幕，实际档位以系统返回为准。")
                    }
                    .font(.caption)
                }
            }
        }
    }
}

struct RefreshRatePicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if info.refreshRates.count > 1 {
            ControlRow(title: "刷新率", symbol: "speedometer") {
                Picker("", selection: Binding(
                    get: { info.current?.refresh ?? 60 },
                    set: { manager.setRefresh($0, on: info) })) {
                    ForEach(info.refreshRates, id: \.self) { Text(DisplayPolicy.rateLabel($0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(!manager.changingHiDPI.isEmpty)
            }
        }
    }
}

struct RemoteModePicker: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo

    var body: some View {
        if info.usesVirtualHiDPI {
            ControlRow(title: "远控模式", symbol: "laptopcomputer.and.arrow.down") {
                Picker("远控模式", selection: Binding(
                    get: { info.aspect },
                    set: { manager.setAspect($0, for: info) })) {
                    ForEach(AspectPreset.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(!manager.changingHiDPI.isEmpty)
            }
            .help("让显示比例与远控设备的屏幕一致。")
        }
    }
}
