import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var manager: DisplayManager
    @Environment(\.openWindow) private var openWindow
    /// The one display whose controls are shown; nil until the user picks, "" when all are closed.
    @State private var expanded: String?
    private var open: String? { expanded ?? manager.displays.first(where: \.isMain)?.uuid }

    @State private var arranging = false

    var body: some View {
        Group {
            if arranging { ArrangementPage { arranging = false } } else { displayList }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear(perform: manager.rereadHardwareBrightness)
    }

    private var displayList: some View {
        VStack(spacing: 9) {
            // The popover itself is the glass surface: sections are separated by dividers, not nested cards.
            ForEach(Array(manager.displays.enumerated()), id: \.element.id) { i, info in
                if i > 0 { Divider() }
                DisplaySection(info: info, expanded: info.uuid == open) {
                    expanded = info.uuid == open ? "" : info.uuid
                }
            }
            ForEach(manager.visibleOffDisplays) { entry in
                Divider()
                OffDisplayRow(entry: entry).font(.callout)
            }

            DisplayNotice().font(.caption)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button("刷新", systemImage: "arrow.clockwise", action: manager.reload).help("刷新")
                    Button("设置", systemImage: "gearshape") {
                        NSApp.activate(ignoringOtherApps: true)
                        openWindow(id: "main")
                    }.help("设置")
                    if manager.desktops.count > 1 {
                        Button("排列", systemImage: "rectangle.3.group") { arranging = true }.help("排列屏幕")
                    }
                    Spacer()
                    Button("退出", systemImage: "power") { NSApp.terminate(nil) }
                        .keyboardShortcut("q").help("退出")
                }
                .buttonStyle(.glass)
                .labelStyle(.iconOnly)
                .controlSize(.small)
            }
        }
    }
}

/// Second page of the menu: drag the screens around.
struct ArrangementPage: View {
    @EnvironmentObject var manager: DisplayManager
    let back: () -> Void

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Button("返回", systemImage: "chevron.left", action: back)
                    .buttonStyle(.glass).labelStyle(.iconOnly).controlSize(.small)
                    .keyboardShortcut(.cancelAction).help("返回")
                Text("排列").font(.callout.weight(.semibold))
                Spacer()
            }
            if manager.desktops.count > 1 {
                ArrangementView().frame(height: 210)
            } else {
                Text("只有一块屏幕").foregroundStyle(.secondary).frame(height: 210)
            }
            DisplayNotice().font(.caption)
        }
    }
}

struct DisplaySection: View {
    @EnvironmentObject var manager: DisplayManager
    let info: DisplayInfo
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        DisplayIcon(info: info, size: 30)
                        DisplaySummary(info: info).font(.callout.weight(.semibold))
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                DisplayPowerToggle(info: info)
            }
            TwinNotice(info: info)
            if expanded {
                HStack(spacing: 6) {
                    if manager.change?.uuid == info.uuid {
                        Text("切换中…").font(.callout).foregroundStyle(.secondary)
                    } else if !info.isBuiltin, !info.hiDPIActive {
                        HiDPIToggle(info: info)
                    }
                    RatePicker(info: info)
                    InputPicker(info: info)
                    Spacer(minLength: 0)
                    MainDisplayControl(info: info).fixedSize()
                }
                .controlSize(.small)
                if info.isBuiltin || info.hiDPIActive { ScaleSlider(info: info) }
                BrightnessSlider(info: info)
            }
        }
    }
}
