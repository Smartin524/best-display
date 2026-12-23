import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var manager: DisplayManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 9) {
            // The popover itself is the glass surface: sections are separated by dividers, not nested cards.
            ForEach(Array(manager.displays.enumerated()), id: \.element.id) { i, info in
                if i > 0 { Divider() }
                DisplaySection(info: info)
            }

            DisplayNotice().font(.caption)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button("刷新", systemImage: "arrow.clockwise", action: manager.reload).help("刷新")
                    Button("设置", systemImage: "gearshape") {
                        NSApp.activate(ignoringOtherApps: true)
                        openWindow(id: "main")
                    }.help("设置")
                    Spacer()
                    Button("退出", systemImage: "power") { NSApp.terminate(nil) }
                        .keyboardShortcut("q").help("退出")
                }
                .buttonStyle(.glass)
                .labelStyle(.iconOnly)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 332)
    }
}

struct DisplaySection: View {
    let info: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                DisplayIcon(info: info, size: 32)
                DisplaySummary(info: info).font(.callout.weight(.semibold))
                Spacer(minLength: 2)
                MainDisplayControl(info: info)
                    .controlSize(.small)
                    .fixedSize()
            }
            ScalingControls(info: info)
            RateControls(info: info)
            BrightnessSlider(info: info)
        }
    }
}
