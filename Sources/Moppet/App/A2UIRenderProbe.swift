import AppKit
import SwiftUI
import A2UICore
import A2UISwiftUI

/// `--probe-a2ui <png> [light|dark] [width]`: 离屏渲染一张示例 A2UI 卡片
/// （标题 + 说明 + primary/default/ghost 三种按钮），用于验收
/// `MoppetA2UIButtonStyle` —— `screencapture` 需要屏幕录制授权，终端启动的
/// 二进制通常没有，直接 NSHostingView 出图不需要任何授权。
///
/// 不走 `A2UIBlockView`：它依赖 `.onAppear` 编译 DSL，而隐形窗口里
/// SwiftUI 生命周期不触发；这里同步 build 出 SurfaceViewModel 再套同一套
/// 样式，验的就是真实渲染路径。
@MainActor
enum A2UIRenderProbe {

    static let sample = """
    card "清理确认"
      text "请选择清理范围，我会逐项执行并汇报实际回收量。"
      row
        button primary "全清缓存 31.5 GB" -> clean_all
        button default "保守版 10 GB" -> clean_safe
      row
        button default "加清 Docker 23 GB" -> clean_docker
        button ghost "先不清理" -> skip_clean
    """

    static func run(outputPath: String, appearance: String = "light",
                    width: CGFloat = 640) {
        let size = NSSize(width: width, height: 360)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)

        // 桥在闭包外保活（等同于 App 里的 @State actionBridge）。
        let bridge = A2UIActionBridge()
        let vm: SurfaceViewModel? = {
            guard let messages = try? A2UIDSL.compile(sample, surfaceID: "probe-a2ui")
            else { return nil }
            let processor = MessageProcessor(catalogs: A2UIMoppetCatalog.all,
                                             actionHandler: bridge)
            let parser = MessageParser()
            for raw in messages {
                if let message = try? parser.parse(jsonString: raw) {
                    processor.process(message: message)
                }
            }
            let vm = processor.surfaceGroupModel.surfacesMap.values.first
            // 与 A2UIBlockView.recompile 完全一致：processor 是局部变量，
            // surface 弱持有 forwarder —— 必须把保活的桥直接挂上。
            vm?.actionHandler = bridge
            return vm
        }()

        func firstButtonNode(_ node: Node?) -> Node? {
            guard let node else { return nil }
            if node.action(for: "action", userActivation: true) != nil { return node }
            for key in ["children", "child"] {
                for child in node.children(for: key) where firstButtonNode(child) != nil {
                    return firstButtonNode(child)
                }
                if let single = node.child(for: key), let hit = firstButtonNode(single) {
                    return hit
                }
            }
            return nil
        }

        // 交互自检：模拟点击第一个按钮，确认 action → ActionHandling 链路活着。
        // 输出 `probe-a2ui: action=fired:...`；nil 说明节点没有解析出 action。
        var actionReport = "none"
        if let vm, let button = firstButtonNode(vm.rootNode) {
            var fired: String?
            A2UIActionBridge.onAction = { name, context in fired = "\(name)|\(context["label"] ?? "")" }
            button.action(for: "action", userActivation: true)?()
            A2UIActionBridge.onAction = nil
            actionReport = fired.map { "fired:\($0)" } ?? "no-handler"
        } else if vm != nil {
            actionReport = "no-button"
        }

        let card: AnyView = {
            guard let vm else {
                return AnyView(Text("A2UI probe: surface build failed")
                    .foregroundStyle(PrototypeShell.danger))
            }
            return AnyView(
                Surface(viewModel: vm,
                        catalogs: A2UIMoppetCatalog.all,
                        defaultCatalogID: vm.defaultCatalogID ?? A2UIDSL.catalogURI)
                    .a2uiButtonStyle(MoppetA2UIButtonStyle())
                    .frame(maxWidth: 520, alignment: .leading))
        }()

        let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            Airi.pageBackground
            card.padding(24)
        })
        host.appearance = window.appearance
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)

        // 让 SwiftUI 完成首次布局（不依赖生命周期回调）。
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            FileHandle.standardError.write(Data("probe-a2ui: no bitmap rep\n".utf8))
            exit(1)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("probe-a2ui: PNG encode failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: outputPath))
        } catch {
            FileHandle.standardError.write(
                Data("probe-a2ui: write failed — \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        print("probe-a2ui: \(rep.pixelsWide)x\(rep.pixelsHigh) → \(outputPath) action=\(actionReport)")
        exit(0)
    }
}