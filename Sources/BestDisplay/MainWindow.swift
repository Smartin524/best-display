import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var manager: DisplayManager
    @State private var selection: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("显示器") {
                    ForEach(manager.displays) { d in
                        HStack(spacing: 7) {
                            Image(systemName: d.isBuiltin ? "laptopcomputer" : "display")
                                .font(.title3)
                                .foregroundStyle(d.hiDPIActive && d.uuid != selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                .frame(width: 22)
                            DisplaySummary(info: d)
                        }
                        .tag(d.uuid)
                    }
                }
                if !manager.visibleOffDisplays.isEmpty {
                    Section("已关闭") {
                        ForEach(manager.visibleOffDisplays) { OffDisplayRow(entry: $0) }
                    }
                }
                Section("应用") {
                    Label("排列", systemImage: "rectangle.3.group").tag("arrange")
                    Label("关于", systemImage: "info.circle").tag("about")
                }
            }
            .navigationSplitViewColumnWidth(min: 192, ideal: 216)
        } detail: {
            Group {
                if selection == "arrange" {
                    VStack(spacing: 10) {
                        ArrangementView()
                        DisplayNotice().font(.callout)
                        Text("拖动屏幕调整位置，右键可设为主显示器。").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(20)
                } else if selection == "about" {
                    AboutView()
                } else if let d = manager.displays.first(where: { $0.uuid == selection }) ?? manager.displays.first {
                    // New identity per display so per-view state (slider index, "show all") never carries over.
                    DisplayDetail(info: d).id(d.uuid)
                } else {
                    ContentUnavailableView("未找到显示器", systemImage: "display.trianglebadge.exclamationmark")
                }
            }
            .background {
                LinearGradient(colors: [Color.accentColor.opacity(0.22), Color.purple.opacity(0.10), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
        }
        .onAppear { selection = selection ?? manager.displays.first?.uuid }
    }
}

struct DisplayDetail: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    @State private var showAll = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                TwinNotice(info: info)
                DisplayNotice().font(.callout)
                scaling
                SettingsSection(title: manager.hardware[info.uuid] == nil ? "软件调暗" : "亮度") {
                    HStack(spacing: 8) {
                        BrightnessSlider(info: info)
                        if manager.hardware[info.uuid] == nil {
                            Button("重置") { manager.setBrightness(1, for: info) }.fixedSize()
                        }
                    }
                }
                modes
                details
            }
            .padding(20)
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 12) {
            DisplayIcon(info: info, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(info.title).font(.title2.weight(.semibold))
                Text(info.subtitle).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            MainDisplayControl(info: info)
            DisplayPowerToggle(info: info)
        }
    }

    private var scaling: some View {
        SettingsSection(title: "显示") {
            if !info.isBuiltin { SettingsRow(title: "HiDPI") { HiDPIToggle(info: info).labelsHidden() } }
            if info.isBuiltin || info.hiDPIActive { ScaleSlider(info: info) }
            if info.refreshRates.count > 1 { SettingsRow(title: "刷新率") { RatePicker(info: info) } }
            if info.outputs.count > 1 || manager.outputLocks[info.uuid] != nil {
                SettingsRow(title: "色深") { OutputPicker(info: info) }
            }
            if manager.hardware[info.uuid] != nil, manager.knownInputs[info.uuid].map({ $0.options.count > 1 }) == true {
                SettingsRow(title: "输入源") { InputPicker(info: info) }
            }
            if info.canRotate { SettingsRow(title: "旋转") { RotationPicker(info: info) } }
            if !info.isBuiltin { SettingsRow(title: "远控模式") { AspectPicker(info: info) } }
        }
    }

    private var modes: some View {
        SettingsSection(title: "分辨率列表") {
            Toggle("显示全部模式", isOn: $showAll)
            let list = showAll ? info.allModes : info.sliderModes
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6)], spacing: 6) {
                ForEach(list) { m in modeButton(m) }
            }
        }
    }

    @ViewBuilder
    private func modeButton(_ m: DisplayMode) -> some View {
        let selected = m.id == info.current?.id
        let label = HStack(spacing: 5) {
            Text(m.label).monospacedDigit()
            if m.isHiDPI { Image(systemName: "sparkle").font(.caption2) }
            if showAll { Text("\(DisplayPolicy.rateLabel(m.refresh))").font(.caption2).opacity(0.7) }
        }
        .frame(maxWidth: .infinity)
        let button = Button { manager.setMode(m, on: info) } label: { label }
            .disabled(manager.change != nil)
        if selected { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }

    private var details: some View {
        SettingsSection(title: "信息") {
            if let c = info.current {
                SettingsRow(title: "渲染尺寸") { Text(verbatim: "\(c.pixelWidth) × \(c.pixelHeight)").monospacedDigit() }
            }
            SettingsRow(title: "面板") { Text(verbatim: "\(info.nativeWidth) × \(info.nativeHeight)").monospacedDigit() }
            SettingsRow(title: "显示器 ID") { Text("\(info.id)").monospacedDigit() }
            SettingsRow(title: "UUID") { Text(info.uuid).font(.caption.monospaced()).textSelection(.enabled) }
        }
    }
}

struct AboutView: View {
    @EnvironmentObject var manager: DisplayManager
    @State private var launchAtLogin = LoginItem.isOn

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 88, height: 88)
                    .padding(.top, 12)
                Text("Best Display").font(.title.weight(.bold))
                Text("为任意显示器带来 HiDPI 清晰缩放").foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    Toggle("对没有 Retina 模式的显示器自动开启 HiDPI", isOn: $manager.autoHiDPI)
                    Divider()
                    Toggle("开机自启", isOn: Binding(
                        get: { launchAtLogin },
                        set: { on in
                            do {
                                try LoginItem.set(on)
                            } catch {
                                manager.message = "开机自启设置失败：\(error.localizedDescription)"
                            }
                            launchAtLogin = LoginItem.isOn
                        }))
                }
                .frame(maxWidth: 480)
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(14)
        }
    }
}
