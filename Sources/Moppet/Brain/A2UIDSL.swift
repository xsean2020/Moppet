import Foundation

// MARK: - A2UI 极简 DSL 编译器（P1b）
//
// 设计动机：A2UI 协议把「模型推理格式」与「传输格式」解耦——JSONL 是传输
// 格式，模型不必直接写 JSON。JSON 的引号/括号/重复 key 名都是输出 token，
// 一个简单卡片就要 ~350 token。本 DSL 用缩进 + 位置参数表达同样内容，
// ~90 token，输出成本降约 70–80%。
//
// 编译产物是标准 A2UI v0.9.1 消息（JSONL 字符串数组），交给官方
// MessageParser/MessageProcessor 渲染。组件 id、createSurface、list 展开
// 都在客户端完成——这些展开不占模型 token。
//
// DSL 语法（v1）：
//   card "标题"                     → Card(child: Column[Text h3 标题, 子内容…])
//   text "正文" / text h2 "标题"     → Text(variant)
//   caption "脚注"                   → Text(caption)
//   row / column                    → 布局容器（children = 缩进子行）
//   button primary "确认" -> clean   → Button(child: Text, action event, variant)
//   image "https://…"               → Image(url)
//   divider                         → Divider
//   list ["a","b","c"]              → 展开为 Column[Text…]（客户端展开）
//   metrics / tasks                 → Moppet 自定义组件（P3 catalog 注册）
//
// 空行与 `#` 注释跳过；未知组件/语法错误抛 CompileError（渲染侧回退代码块）。

enum A2UIDSL {

    struct CompileError: Error, CustomStringConvertible {
        let line: Int        // 1-based
        let message: String
        var description: String { "a2ui 第 \(line) 行：\(message)" }
    }

    /// Moppet 自定义 catalog URI（P3）：v0.9.1 基础组件 + `Metrics`/`Tasks`。
    ///
    /// createSurface 必须指向它：v0.9.1 下组件只在 surface 的**默认** catalog
    /// 里解析（逐组件 `catalogId` 路由是 v1.0 才有的），未知类型会成为
    /// `unknownType` 惰性节点、不渲染。所以自定义组件必须与 18 个基础组件注册
    /// 在同一本 catalog 里，见 `A2UIMoppetCatalog`。
    static let catalogURI = "https://moppet.app/a2ui/v0_9_1/catalog.json"

    /// DSL → A2UI JSONL 消息（createSurface + updateComponents）。
    static func compile(_ source: String, surfaceID: String) throws -> [String] {
        var compiler = Compiler(surfaceID: surfaceID)
        return try compiler.compile(source)
    }

    // MARK: - 中间表示

    private enum Node {
        case card(title: String?, children: [Node])
        case text(String, variant: String)
        case row([Node])
        case column([Node])
        case button(label: String, variant: String, action: String)
        case image(String)
        case divider
        case list([String])
        case custom(String)   // metrics / tasks（P3 自定义组件透传）
    }

    // MARK: - 解析 + 生成

    private struct Compiler {
        let surfaceID: String
        private var nextID = 0

        init(surfaceID: String) {
            self.surfaceID = surfaceID
        }

        mutating func newID() -> String {
            nextID += 1
            return "c\(nextID)"
        }

        mutating func compile(_ source: String) throws -> [String] {
            let lines = Self.logicalLines(source)
            guard !lines.isEmpty else { throw CompileError(line: 1, message: "空内容") }
            var index = 0
            let nodes = try parseBlock(lines, index: &index, indent: lines[0].indent)
            guard !nodes.isEmpty else { throw CompileError(line: 1, message: "空内容") }

            // root：恒为 Column 包裹顶层组件，渲染入口统一。
            var components: [[String: Any]] = []
            let rootChildren = try nodes.map { try emit($0, into: &components) }
            components.append([
                "id": "root", "component": "Column", "children": rootChildren,
            ])

            let create: [String: Any] = [
                "version": "v0.9.1",
                "createSurface": ["surfaceId": surfaceID, "catalogId": A2UIDSL.catalogURI],
            ]
            let update: [String: Any] = [
                "version": "v0.9.1",
                "updateComponents": ["surfaceId": surfaceID, "components": components],
            ]
            return try [create, update].map { try Self.jsonString($0) }
        }

        // MARK: 行解析

        private struct Line {
            let indent: Int     // 缩进层级（2 空格 = 1 级）
            let text: String    // 去缩进后的内容
            let number: Int     // 原始行号（1-based）
        }

        private static func logicalLines(_ source: String) -> [Line] {
            source.components(separatedBy: .newlines).enumerated().compactMap { offset, raw in
                let trimmedTail = raw.trimmingCharacters(in: .whitespaces)
                if trimmedTail.isEmpty || trimmedTail.hasPrefix("#") { return nil }
                let leadingSpaces = raw.prefix(while: { $0 == " " }).count
                return Line(indent: leadingSpaces / 2,
                            text: trimmedTail, number: offset + 1)
            }
        }

        /// 解析一个缩进块（同层级兄弟节点列表）。
        private mutating func parseBlock(_ lines: [Line], index: inout Int, indent: Int) throws -> [Node] {
            var nodes: [Node] = []
            while index < lines.count, lines[index].indent == indent {
                let line = lines[index]
                index += 1
                let node = try parseLine(line)
                // 有子块？子行缩进必须严格更深。
                if index < lines.count, lines[index].indent > indent {
                    let childIndent = lines[index].indent
                    let children = try parseBlock(lines, index: &index, indent: childIndent)
                    nodes.append(try attach(children: children, to: node, line: line))
                } else {
                    nodes.append(try attach(children: [], to: node, line: line))
                }
            }
            return nodes
        }

        private func attach(children: [Node], to node: Node, line: Line) throws -> Node {
            guard !children.isEmpty else {
                // 无子行的容器：row/column 允许空，card 允许只有标题。
                return node
            }
            switch node {
            case .card(let title, _): return .card(title: title, children: children)
            case .row: return .row(children)
            case .column: return .column(children)
            default:
                throw CompileError(line: line.number, message: "该组件不支持子内容")
            }
        }

        private func parseLine(_ line: Line) throws -> Node {
            var rest = Substring(line.text)
            guard let head = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first else {
                throw CompileError(line: line.number, message: "空行")
            }
            let name = head.lowercased()
            rest = rest.dropFirst(head.count).trimmingCharacters(in: .whitespaces)[...]

            switch name {
            case "card":
                let title = try parseQuoted(rest, line: line, required: false)
                return .card(title: title, children: [])
            case "text":
                // text [variant] "内容"：首 token 是变体或引号开头的内容。
                let variants: Set<String> = ["h1", "h2", "h3", "h4", "h5", "body", "caption"]
                if rest.hasPrefix("\"") {
                    return .text(try parseQuoted(rest, line: line), variant: "body")
                }
                let variant = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? "body"
                guard variants.contains(variant) else {
                    throw CompileError(line: line.number, message: "未知文本变体「\(variant)」")
                }
                let after = rest.dropFirst(variant.count).trimmingCharacters(in: .whitespaces)
                return .text(try parseQuoted(after[...], line: line), variant: variant)
            case "caption":
                return .text(try parseQuoted(rest, line: line), variant: "caption")
            case "row":
                return .row([])
            case "column":
                return .column([])
            case "button":
                // button [primary|default|borderless] "标签" -> action
                var variant = "default"
                var tail = rest
                if !tail.hasPrefix("\""), let first = tail.split(separator: " ", maxSplits: 1).first {
                    let v = String(first).lowercased()
                    // ghost 是模型惯用写法，映射到协议的 borderless。
                    let normalized = v == "ghost" ? "borderless" : v
                    guard ["primary", "default", "borderless"].contains(normalized) else {
                        throw CompileError(line: line.number, message: "未知按钮变体「\(v)」")
                    }
                    variant = normalized
                    tail = tail.dropFirst(first.count).trimmingCharacters(in: .whitespaces)[...]
                }
                let label = try parseQuoted(tail, line: line)
                guard let arrowRange = tail.range(of: "->", options: .backwards) else {
                    throw CompileError(line: line.number, message: "按钮缺少「-> 动作名」")
                }
                let action = tail[arrowRange.upperBound...]
                    .trimmingCharacters(in: .whitespaces)
                guard !action.isEmpty else {
                    throw CompileError(line: line.number, message: "动作名为空")
                }
                return .button(label: label, variant: variant, action: action)
            case "image":
                return .image(try parseQuoted(rest, line: line))
            case "divider":
                return .divider
            case "list":
                return .list(try parseStringArray(rest, line: line))
            case "metrics", "tasks":
                return .custom(name == "metrics" ? "Metrics" : "Tasks")
            default:
                throw CompileError(line: line.number, message: "未知组件「\(name)」")
            }
        }

        // MARK: 词法工具

        private func parseQuoted(_ text: Substring, line: Line, required: Bool = true) throws -> String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty, !required { return "" }
            guard trimmed.hasPrefix("\"") else {
                if required {
                    throw CompileError(line: line.number, message: "缺少引号包裹的内容")
                }
                return ""
            }
            var result = ""
            var escaped = false
            var closed = false
            for ch in trimmed.dropFirst() {
                if escaped {
                    result.append(ch == "n" ? "\n" : ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    closed = true
                    break
                } else {
                    result.append(ch)
                }
            }
            guard closed else {
                throw CompileError(line: line.number, message: "引号未闭合")
            }
            return result
        }

        private func parseStringArray(_ text: Substring, line: Line) throws -> [String] {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else {
                throw CompileError(line: line.number, message: "list 需要 [\"a\",\"b\"] 数组")
            }
            let inner = trimmed.dropFirst().dropLast()
            var items: [String] = []
            var current = Substring(inner)
            while !current.trimmingCharacters(in: .whitespaces).isEmpty {
                current = current.trimmingCharacters(in: .whitespaces)[...]
                if current.hasPrefix(",") { current = current.dropFirst(); continue }
                let item = try parseQuoted(current, line: line)
                items.append(item)
                // 跳到下一个逗号或结尾。
                if let closeQuote = findClosingQuoteEnd(in: current) {
                    current = current[closeQuote...].trimmingCharacters(in: .whitespaces)[...]
                } else { break }
            }
            guard !items.isEmpty else {
                throw CompileError(line: line.number, message: "list 数组为空")
            }
            return items
        }

        private func findClosingQuoteEnd(in text: Substring) -> Substring.Index? {
            var escaped = false
            var seenOpen = false
            for idx in text.indices {
                let ch = text[idx]
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" {
                    if seenOpen { return text.index(after: idx) }
                    seenOpen = true
                }
            }
            return nil
        }

        // MARK: 组件生成

        @discardableResult
        private mutating func emit(_ node: Node, into components: inout [[String: Any]]) throws -> String {
            switch node {
            case .text(let content, let variant):
                let id = newID()
                components.append([
                    "id": id, "component": "Text", "text": content, "variant": variant,
                ])
                return id

            case .card(let title, let children):
                // Card 只有单个 child：标题（h3）+ 内容包进 Column。
                var childIDs: [String] = []
                if let title, !title.isEmpty {
                    childIDs.append(try emit(.text(title, variant: "h3"), into: &components))
                }
                childIDs.append(contentsOf: try children.map { try emit($0, into: &components) })
                let columnID = newID()
                components.append([
                    "id": columnID, "component": "Column", "children": childIDs,
                ])
                let cardID = newID()
                components.append(["id": cardID, "component": "Card", "child": columnID])
                return cardID

            case .row(let children), .column(let children):
                let kind = {
                    if case .row = node { return "Row" }
                    return "Column"
                }()
                let ids = try children.map { try emit($0, into: &components) }
                let id = newID()
                components.append(["id": id, "component": kind, "children": ids])
                return id

            case .button(let label, let variant, let action):
                let textID = try emit(.text(label, variant: "body"), into: &components)
                let id = newID()
                components.append([
                    "id": id, "component": "Button", "child": textID,
                    "variant": variant,
                    "action": ["event": ["name": action, "context": ["label": label]]],
                ])
                return id

            case .image(let url):
                let id = newID()
                components.append(["id": id, "component": "Image", "url": url])
                return id

            case .divider:
                let id = newID()
                components.append(["id": id, "component": "Divider"])
                return id

            case .list(let items):
                // 客户端展开为 Text 列：模型只写一行，展开不占模型 token。
                return try emit(.column(items.map { .text($0, variant: "body") }), into: &components)

            case .custom(let componentName):
                let id = newID()
                components.append(["id": id, "component": componentName])
                return id
            }
        }

        private static func jsonString(_ object: [String: Any]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            guard let string = String(data: data, encoding: .utf8) else {
                throw CompileError(line: 0, message: "JSON 序列化失败")
            }
            return string
        }
    }
}
