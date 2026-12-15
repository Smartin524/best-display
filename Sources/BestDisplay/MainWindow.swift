import ServiceManagement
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
                                .foregroundStyle(d.hiDPIActive ? Color.accentColor : Color.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.name)
                                Text(d.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(d.uuid)
                    }
                }
                Section("应用") {
                    Label("关于", systemImage: "info.circle").tag("about")
                }
            }
            .navigationSplitViewColumnWidth(min: 192, ideal: 216)
        } detail: {
            Group {
                if selection == "about" {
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
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    hero
                    if let message = manager.message {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    hiDPICard
                    refreshCard
                    GlassCard(title: "亮度", symbol: "sun.max") {
                        HStack(spacing: 8) {
                            BrightnessSlider(info: info)
                            Button("重置") { manager.resetBrightness(for: info) }
                                .buttonStyle(.glass)
                                .fixedSize()
                        }
                    }
                    modesCard
                    infoCard
                }
                .padding(14)
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: Sections

    private var hero: some View {
        HStack(spacing: 10) {
            DisplayIcon(info: info, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(info.name).font(.title2.weight(.semibold))
                HStack(spacing: 6) {
                    if info.hiDPIActive {
                        GlassChip(text: info.usesVirtualHiDPI ? "镜像 HiDPI" : "原生 HiDPI", tint: .accentColor)
                    }
                    if let c = info.current {
                        GlassChip(text: c.label)
                        if c.refresh > 0 { GlassChip(text: "\(DisplayPolicy.rateLabel(c.refresh))") }
                    }
                }
            }
            Spacer()
            MainDisplayControl(info: info)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var hiDPICard: some View {
        GlassCard(title: "HiDPI 清晰缩放", symbol: "sparkles") {
            if info.isBuiltin && !info.usesVirtualHiDPI {
                ResolutionSlider(info: info)
            } else {
                HiDPIModePicker(info: info)
                Text("原生 HiDPI 使用 macOS 提供的档位。镜像 HiDPI 提供更多档位。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if info.hiDPIActive {
                ResolutionSlider(info: info)
                Divider()
            }
            LabeledContent("渲染尺寸") {
                if let c = info.current { Text("\(c.pixelWidth) × \(c.pixelHeight)").monospacedDigit() }
            }
            LabeledContent("面板") { Text("\(info.nativeWidth) × \(info.nativeHeight)").monospacedDigit() }
        }
    }

    private var refreshCard: some View {
        GlassCard(title: "刷新率与远控", symbol: "speedometer") {
            RefreshRatePicker(info: info)
            Text("开不开 HiDPI 都可使用。可选刷新率取决于当前分辨率。")
                .font(.caption).foregroundStyle(.secondary)
            if info.usesVirtualHiDPI {
                Divider()
                RemoteModePicker(info: info)
                Text("显示比例与远控设备匹配后，实体显示器可能出现黑边。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var modesCard: some View {
        GlassCard(title: "分辨率列表", symbol: "rectangle.grid.2x2") {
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
        if selected {
            Button { manager.setMode(m, on: info) } label: { label }.buttonStyle(.glassProminent)
                .disabled(!manager.changingHiDPI.isEmpty)
        } else {
            Button { manager.setMode(m, on: info) } label: { label }.buttonStyle(.glass)
                .disabled(!manager.changingHiDPI.isEmpty)
        }
    }

    private var infoCard: some View {
        GlassCard(title: "信息", symbol: "info.circle") {
            LabeledContent("显示器 ID") { Text("\(info.id)").monospacedDigit() }
            LabeledContent("UUID") { Text(info.uuid).font(.caption.monospaced()).textSelection(.enabled) }
        }
    }
}

struct AboutView: View {
    @EnvironmentObject var manager: DisplayManager
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 88, height: 88)
                    .padding(.top, 12)
                Text("Best Display").font(.title.weight(.bold))
                Text("为任意显示器带来 HiDPI 清晰缩放").foregroundStyle(.secondary)

                GlassCard {
                    Toggle("对没有 Retina 模式的显示器自动开启 HiDPI", isOn: $manager.autoHiDPI)
                    Divider()
                    Toggle("开机自启", isOn: Binding(
                        get: { launchAtLogin },
                        set: { on in
                            do {
                                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch {
                                manager.message = "开机自启设置失败：\(error.localizedDescription)"
                            }
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }))
                }
                .frame(maxWidth: 480)

                Text("支持实体屏原生 HiDPI 和虚拟屏镜像。")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(14)
        }
    }
}
