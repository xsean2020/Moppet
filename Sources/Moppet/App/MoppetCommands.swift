import SwiftUI

/// 真正的菜单栏。
///
/// macOS 约定（macos-app-design §4/§5）：每个有意义的动作都要出现在菜单里，
/// 并且带快捷键提示——用户是靠菜单里的 `⌘` 提示学快捷键的。之前这些快捷键
/// 只挂在 `RootView` 的隐藏按钮上，菜单里一个都看不到，等于没有；⌘K 这种
/// 键位在菜单里缺失，Mac 用户按了也只是「没反应」。
///
/// 动作本身仍然走通知 / `WindowRouter`：菜单属于 App 层，拿不到某个窗口里
/// 的 `@State`（路由、侧栏可见性），所以统一发通知，由 `RootView` 落地。
struct MoppetCommands: Commands {
    var body: some Commands {
        // App 菜单：没有 Settings scene，SwiftUI 不会自动生成「设置…」。
        CommandGroup(replacing: .appSettings) {
            Button(L("Settings…")) { navigate(.settings) }
                .keyboardShortcut(",", modifiers: .command)
        }

        // 文件：主操作 + AI 聊天。⌘S 是这个 App 一直以来的「快速扫描」。
        CommandGroup(replacing: .newItem) {
            Button(L("Quick Scan & Clean…")) { QuickScan.run() }
                .keyboardShortcut("s", modifiers: .command)
            Button(L("Open AI Chat")) { WindowRouter.shared.showChat() }
                // ⌘K 让给命令面板（2026 年的 Mac 用户预期 ⌘K = palette），
                // 聊天窗口里它原本是「新建对话」，已改成 ⌘N。
                .keyboardShortcut("k", modifiers: [.command, .shift])
        }

        // 编辑 → 查找：⌘F 聚焦当前页面的搜索框（Mac 上「搜索」就是 ⌘F）。
        CommandGroup(after: .textEditing) {
            Button(L("Find")) { post(.moppetFocusSearch) }
                .keyboardShortcut("f", modifiers: .command)
        }

        // 显示：命令面板 + 侧栏 + ⌘1…⌘9 页面跳转。
        CommandGroup(after: .sidebar) {
            Button(L("Command Palette…")) { onMainWindow(.moppetOpenPalette) }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button(L("Toggle Sidebar")) { onMainWindow(.moppetToggleSidebar) }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            ForEach(Array(RootView.numberedRoutes.enumerated()), id: \.element.id) { index, route in
                Button(route.title) { navigate(route) }
                    .keyboardShortcut(
                        KeyEquivalent(Character(String(index + 1))),
                        modifiers: .command)
            }
        }

        // 窗口：桌宠与主窗口都在这里。
        CommandGroup(after: .windowList) {
            Button(L("Show / Hide Pet")) {
                let controller = PetPanelController.shared
                controller.isVisible ? controller.hide() : controller.show()
            }
            .keyboardShortcut("p", modifiers: .command)
            Button(L("Open Main Window")) { WindowRouter.shared.showMain() }
                .keyboardShortcut("m", modifiers: .command)
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    /// 菜单命令是全局的：聊天窗口或桌宠是 key window 时也要能用，所以先把
    /// 主窗口叫到前面，再把命令交给它。
    private func onMainWindow(_ name: Notification.Name) {
        WindowRouter.shared.showMain()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { post(name) }
    }

    private func navigate(_ route: Route) {
        WindowRouter.shared.showMain()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NotificationCenter.default.post(name: .moppetNavigateRoute, object: route)
        }
    }
}

extension Notification.Name {
    /// `object` 是 `Route`。菜单栏 / 命令面板都走这一条。
    static let moppetNavigateRoute = Notification.Name("moppet.navigate.route")
    static let moppetToggleSidebar = Notification.Name("moppet.toggle.sidebar")
    static let moppetOpenPalette = Notification.Name("moppet.open.palette")
    static let moppetFocusSearch = Notification.Name("moppet.focus.search")
}
