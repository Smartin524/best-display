import SwiftUI

// MARK: - Liquid Glass building blocks

/// A titled section drawn on a Liquid Glass card.
struct GlassCard<Content: View>: View {
    var title: String? = nil
    var symbol: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title, let symbol { Label(title, systemImage: symbol).font(.headline) }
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
            Button("设为主显示器") { manager.setMainDisplay(info) }
                .buttonStyle(.glass)
                .disabled(manager.change != nil)
        }
    }
}

/// Slider that steps through a list of resolutions ("文字更大" ↔ "空间更大").
struct ResolutionSlider: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    @State private var preview: Int?
    private var modes: [DisplayMode] { info.sliderModes }

    // Follow macOS directly except during a drag. A reconnect can shrink the list.
    private var index: Int {
        if let preview { return min(max(preview, 0), max(modes.count - 1, 0)) }
        return modes.firstIndex { $0.width == info.current?.width && $0.height == info.current?.height } ?? 0
    }

    var body: some View {
        if modes.count > 1 {
            VStack(spacing: 4) {
                LabeledContent {
                    GlassChip(text: modes[index].label)
                } label: { Label("分辨率", systemImage: "arrow.up.left.and.arrow.down.right").font(.callout) }
                Slider(value: Binding(get: { Double(index) }, set: { preview = Int($0.rounded()) }),
                       in: 0...Double(modes.count - 1)) { editing in
                    guard !editing, preview != nil, modes.indices.contains(index) else { return }
                    manager.setMode(modes[index], on: info)
                    preview = nil
                }
                .overlay(alignment: .center) {
                    HStack(spacing: 0) {
                        ForEach(modes) { mode in
                            if mode.id != modes.first?.id { Spacer(minLength: 0) }
                            Capsule().frame(width: 2, height: 9)
                        }
                    }
                    .padding(.horizontal, 10).offset(y: 11).opacity(0.45).allowsHitTesting(false)
                }
                .padding(.bottom, 6)
                LabeledContent("文字更大", value: "空间更大").font(.caption2).foregroundStyle(.tertiary)
            }
            .onChange(of: modes.map(\.id)) { preview = nil }
            .disabled(manager.change != nil)
        } else if let mode = modes.first, info.hiDPIMode == .native {
            LabeledContent {
                Text("\(mode.label)（唯一档位）").font(.caption).foregroundStyle(.secondary)
            } label: { Label("分辨率", systemImage: "arrow.up.left.and.arrow.down.right").font(.callout) }
        }
    }
}

struct DisplaySummary: View {
    let info: DisplayInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(info.name).truncationMode(.middle).help(info.name)
            Text(info.subtitle).font(.caption).foregroundStyle(.secondary)
                .minimumScaleFactor(0.9).help(info.subtitle)
        }
        .lineLimit(1)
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

/// The menu and settings window share the same picker behavior during display changes.
struct DisplayPicker<Value: Hashable>: View {
    @EnvironmentObject private var manager: DisplayManager
    let title: String
    let symbol: String
    let values: [Value]
    let selected: Value
    let label: (Value) -> String
    let select: (Value) -> Void

    var body: some View {
        LabeledContent {
            Picker(title, selection: Binding(get: { selected }, set: select)) {
                ForEach(values, id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
            .disabled(manager.change != nil)
        } label: { Label(title, systemImage: symbol).font(.callout) }
    }
}

struct ScalingControls: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    var detailed = false

    var body: some View {
        if !info.isBuiltin || info.usesVirtualHiDPI {
            if manager.change?.uuid == info.uuid {
                LabeledContent { Text("切换中…").font(.caption) } label: {
                    Label("缩放模式", systemImage: "sparkles").font(.callout)
                }
            } else {
                DisplayPicker(title: "缩放模式", symbol: "sparkles",
                              values: HiDPIMode.allCases.filter { !info.isBuiltin || $0 != .native },
                              selected: info.hiDPIMode, label: \.rawValue) { manager.setHiDPIMode($0, for: info) }
                    .help("原生 HiDPI 使用实体屏的系统档位。镜像 HiDPI 提供更多档位，并增加一块虚拟屏。")
            }
            if info.hiDPIMode == .native {
                let count = HiDPIPresets.sizes(nativeWidth: info.nativeWidth, nativeHeight: info.nativeHeight).count
                if count > info.sliderModes.count {
                    LabeledContent("原生可用 \(info.sliderModes.count) 档") {
                        Button("切换到镜像（\(count) 档预设）") { manager.setHiDPIMode(.mirrored, for: info) }
                            .buttonStyle(.link).disabled(manager.change != nil)
                            .help("创建虚拟显示器并镜像到此屏幕，实际档位以系统返回为准。")
                    }
                    .font(.caption)
                }
            }
            if detailed {
                Text("原生 HiDPI 使用 macOS 提供的档位。镜像 HiDPI 提供更多档位。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if info.isBuiltin || info.hiDPIActive { ResolutionSlider(info: info) }
    }
}

struct RateControls: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    var detailed = false

    var body: some View {
        if info.refreshRates.count > 1 {
            DisplayPicker(title: "刷新率", symbol: "speedometer", values: info.refreshRates,
                          selected: info.current?.refresh ?? 60, label: DisplayPolicy.rateLabel) {
                manager.setRefresh($0, on: info)
            }
        }
        if detailed {
            Text("开不开 HiDPI 都可使用。可选刷新率取决于当前分辨率。").font(.caption).foregroundStyle(.secondary)
        }
        if info.usesVirtualHiDPI {
            if detailed { Divider() }
            DisplayPicker(title: "远控模式", symbol: "laptopcomputer.and.arrow.down", values: AspectPreset.allCases,
                          selected: info.aspect, label: \.label) { manager.setAspect($0, for: info) }
                .help("让显示比例与远控设备的屏幕一致。")
            if detailed {
                Text("显示比例与远控设备匹配后，实体显示器可能出现黑边。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
