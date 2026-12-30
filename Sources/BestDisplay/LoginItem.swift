import Foundation
import ServiceManagement

enum LoginItem {
    private static let decidedKey = "BestDisplay.loginItemDecided"

    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool, defaults: UserDefaults = .standard) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        defaults.set(true, forKey: decidedKey)
    }

    /// On by default, but only once: turning it off, here or in System Settings, must stick.
    /// A copy outside Applications is a build being tried out, so it doesn't register itself.
    static func shouldTurnOn(decided: Bool, path: String) -> Bool {
        !decided && (path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/"))
    }

    static func turnOnByDefault(defaults: UserDefaults = .standard) {
        guard shouldTurnOn(decided: defaults.bool(forKey: decidedKey), path: Bundle.main.bundlePath) else { return }
        try? set(true, defaults: defaults)
    }
}
