import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--selftest-external") { SelfTest.startExternal(); return }
        if CommandLine.arguments.contains("--selftest-refresh") { SelfTest.startRefresh(); return }
        if CommandLine.arguments.contains("--selftest") { SelfTest.start(); return }
        DisplayManager.shared.restoreProfiles()
        LoginItem.turnOnByDefault()
    }
    func applicationWillTerminate(_ notification: Notification) {
        DisplayManager.shared.shutdown()
    }
}

@main
struct BestDisplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var manager = DisplayManager.shared

    init() {
        if CommandLine.arguments.contains("--probe") {
            Probe.run()
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra("Best Display", systemImage: "display") {
            MenuBarView().environmentObject(manager)
        }
        .menuBarExtraStyle(.window)

        Window("Best Display", id: "main") {
            MainWindow().environmentObject(manager)
                .frame(minWidth: 700, minHeight: 480)
        }
    }
}
