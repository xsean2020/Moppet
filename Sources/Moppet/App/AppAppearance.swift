import AppKit

/// 主题偏好：跟随系统 / 浅色 / 深色。
///
/// 走 `NSApp.appearance` 而不是 SwiftUI 的 `.preferredColorScheme`：后者只改
/// SwiftUI 视图树里的 `colorScheme` 环境值，而这个 App 里有一半界面是
/// AppKit 宿主（桌宠面板的 `NSVisualEffectView`、动态 `NSColor` token、
/// `NSHostingView`），它们只认 effective appearance。`nil` 表示继续跟随系统。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    static let storageKey = "app.appearance"

    /// 读取当前偏好。默认跟随系统——用户没选过就不该替他们选。
    ///
    /// 读写都在主线程：`apply` 要动 `NSApp.appearance`，而 UI 只有主线程会改。
    @MainActor
    static var current: AppAppearance {
        get {
            AppAppearance(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "")
                ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
            apply(newValue)
        }
    }

    /// 应用到整个 App（所有窗口立即生效，不需要重启）。
    @MainActor
    static func apply(_ appearance: AppAppearance) {
        applyOnMainThread(appearance)
    }

    /// `applicationDidFinishLaunching` 对 SwiftUI 的 Window scene 来说已经太晚：
    /// 窗口先按系统外观建好，再切到深色时工具栏玻璃仍沿用创建时的浅色，
    /// 于是内容深色、标题栏一条白。AppDelegate 的 `init` 比任何窗口都早，
    /// 这里直接读偏好赋值，不需要 MainActor 切换。
    static func applyBeforeWindows() {
        let pref = AppAppearance(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "")
            ?? .system
        applyOnMainThread(pref)
    }

    private static func applyOnMainThread(_ appearance: AppAppearance) {
        NSApp.appearance = switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var displayName: String {
        switch self {
        case .system: L("Follow System")
        case .light: L("Light")
        case .dark: L("Dark")
        }
    }
}
