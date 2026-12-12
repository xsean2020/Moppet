# A2UI 集成 Handoff（交棒文档）

> 面向接手的 AI agent：目标 100% 复刻后续实施。读完本文档即可继续，无需重新调研。  
> 更新时间：2026-12-01。上一轮任务：Brain/助手聊天界面优化（已完成）+ A2UI 集成（进行中）。

* * *

## 一、任务背景与已采纳决策

用户需求：集成 [a2ui-project/a2ui](https://github.com/a2ui-project/a2ui)（Google 开源，Apache 2.0），让 AI 回答能渲染原生 SwiftUI 自定义组件。

**用户已拍板的决策**（不要重新问）：

1.  范围：**P1+P2+P3 全量**（展示闭环 + 交互回传 + Moppet 自定义组件）
2.  **Token 优化：极简 DSL 方案**（模型写缩进 DSL，客户端编译为标准 A2UI 消息，输出 token 省 70–80%）
3.  Prompt 指南：**始终开启**（不按需开关）

## 二、已完成提交（按序）

| 提交 | 内容 |
| --- | --- |
| `fde383c`~`24fd56e` | 聊天界面性能/清理/UX 六连提交（A1-A5/B/D，已完结，勿动） |
| `4c0e658`~`1202999` | 阅读体验美化四连提交（R1-R4，已完结，勿动）。**R1 建立了 `Theme.airiChat` 自定义 Markdown 主题，`AiriCodeBlockView` 在 `Sources/Moppet/Views/Assistant/AssistantMarkdownTheme.swift`** |
| `7c8548c` | P1a：Package.swift 接入 a2ui（pin `exact: "0.12.0+swift"`，resolved revision `0c08d86`） |
| `192244f` | P1b：`Sources/Moppet/Brain/A2UIDSL.swift` 编译器 + BrainSmokeTest 11 条断言 |
| `78af400` | P1c：`AssistantMarkdownTheme.swift` 里 codeBlock 拦截 `language=="a2ui"` → `A2UIBlockView`（编译→官方渲染→失败回退代码块；流式丢弃不完整尾行） |

## 三、⚠️ 进行中：提交 4（P1d prompt 指南）——代码已改完，未验证未提交

改动已落盘 3 个文件，**接手第一步：构建 + 冒烟，全绿则提交**：

```bash
timeout 500 swift build 2>&1 | grep -E "error:|Build complete"
timeout 180 .build/debug/Moppet --brain-smoke 2>&1 | grep -E "harness|a2ui|BRAIN|✗"

```

改动清单：

1.  `Sources/Moppet/Brain/Harness/HarnessSeeds.swift`：新增 `static let a2uiGuide`（~1000 字符中文指南，含 DSL 语法表 + 示例 + 规则）；`tree` 里加 `"a2ui.md": a2uiGuide`
2.  `Sources/Moppet/Brain/Harness/HarnessSurface.swift`：`alwaysOn` 加 `"a2ui.md"`（末位）；`caps` 加 `"a2ui.md": 1_600`；`totalCap` 6600 → **8\_200**
3.  `Sources/Moppet/Brain/BrainSmokeTest.swift`：delta 断言改名 `"harness compose appends only tool guidance, memory index and a2ui guide"`，期望值加 `+ "\n\n" + a2ui`

**提交信息建议**：`feat(harness): always-on A2UI DSL guide (~450 tokens) (P1d)`。若冒烟有 `✗`，先看是否 character budget 超限（a2uiGuide 实际长度 vs cap 1600）或 delta 断言拼接顺序。

## 四、剩余工作

### 提交 5（P2 交互回传）

-   接入点：`A2UIBlockView`（AssistantMarkdownTheme.swift）需持有 `actionHandler` 并传给 surface（`SurfaceViewModel.actionHandler`，协议 `ActionHandling`，见 a2ui 源码 `swift/core/Sources/A2UICore/Models/SurfaceViewModel.swift` 附近）
-   动作 → 消息：把按钮事件转为一条用户消息发回。接手时找到 `A2UIBlockView` 的宿主回调链：AssistantViewChat.swift 的 `markdownBubble` → `AssistantMarkdownBubble` → MarkdownUI codeBlock → 主题（无环境对象通道）。**建议方案**：给 `A2UIBlockView` 加 `static var onAction: ((String, [String: String]) -> Void)?` 全局钩子（AssistantView.onAppear 设置、onDisappear 置 nil），action 名+context.label 组装成中文用户消息（如「你在卡片里点击了：清理内存（动作 clean）」）交给 `ChatSessionStore.shared.scheduler.submitPerson(_, images: [], instructions: nil)`
-   冒烟断言：a2ui section 加「action 钩子收到事件名与 label」

### 提交 6（P3 Moppet 自定义 catalog）

-   DSL 已透传 `metrics`/`tasks` 两个组件名（编译器 `.custom("Metrics")/"Tasks"`，冒烟已断言透传）
-   需要注册自定义 `Catalog<ComponentImplementation>`：参考 `swift/swiftui/Sources/BasicCatalog/BasicCatalogImplementation.swift` 的 `ComponentImplementation(api:viewBuilder:)` 模式；`Surface` 构造的 `catalogs:` 参数换成 `[BasicCatalogImplementation.allCatalogs, moppetCatalog]`
-   Metrics 组件实现：读 `Airi`/系统状态数据（看 `Sources/Moppet/Core/Modules/SystemStatus.swift` 的 `topProcesses.rows` 等现成数据源）；Tasks 组件：读 `ChatSessionStore.shared.scheduler.tasks` + `stage(of:)`
-   组件名必须与编译器 `.custom` 透传的大小写一致（`"Metrics"`/`"Tasks"`）
-   冒烟：surface 含自定义组件时能建立（processor 注册了自定义 catalog 后 `surfacesMap.count == 1`）

### 终验

```bash
swift build && .build/debug/Moppet --brain-smoke | tail -1   # 必须全绿
.build/debug/Moppet --probe-sidebar /tmp/p.png dark 700       # 探针 rc=0

```

最后跑 `git log --oneline` 确认提交序；detect-changes 用 `--scope compare --base-ref b5c1192`（索引重建完成后）。

## 五、关键技术事实（已核实，勿重新调研）

### a2ui 官方 API（v0.12.0+swift，源码已读）

-   `MessageParser().parse(jsonString: String) throws -> AgentToRendererMessage`（A2UICore）
-   `MessageProcessor(catalogs:)`，**@MainActor**；`processor.process(message:)`；`processor.surfaceGroupModel.surfacesMap.values.first` 取 `SurfaceViewModel`
-   `Surface.makeWithBasicCatalogs(viewModel:)`（BasicCatalogSwiftUI，@MainActor）一行渲染
-   `BasicCatalogImplementation.allCatalogs` 覆盖 v0.9/v0.9.1/v1.0 三版本
-   消息信封**必须带顶层 `"version"` 字段**；v0.9.1 = `"v0.9.1"`（缺了会 DecodingError.keyNotFound）
-   v0.9.1 catalog URI：`https://a2ui.org/specification/v0_9_1/catalogs/basic/catalog.json`（与 `V09BasicCatalog.v091CatalogURI` 一致；选 v0.9.1 是因为其 Text variant 支持 h1–h5，v1.0 只有 body/caption）
-   组件 JSON：`{"id","component","text","variant","children":[ids],"child":id,"action":{"event":{"name","context"}}}`；Card 只有单 `child`（无 title 属性——标题靠 child Column 里第一个 h3 Text）；Button 的 label 是一个 Text child
-   组件 schema 定义是**构建时插件生成**的：读属性名去 `.build/plugins/outputs/a2ui/BasicCatalog/destination/A2UISchemaGeneratorPlugin/GeneratedBasicCatalogComponents.swift`（2828 行，v0.9/v1.0 分区标注清楚）

### DSL 语法全集（编译器 `Sources/Moppet/Brain/A2UIDSL.swift`）

```
card "标题" / text "…" / text h2 "…" / caption "…"
row / column（子行缩进 2 空格/级）
button [primary|default|ghost→borderless] "标签" -> 动作名
image "url" / divider / list ["a","b"]（客户端展开为 Text 列）
metrics / tasks（透传，P3 注册）

```

-   注释 `#`、空行跳过；缩进按空格数/2
-   `CompileError(line:message:)` —— 渲染层据此回退代码块
-   产物恒为 2 条消息：createSurface + updateComponents（root 恒为 Column id="root"）

### 渲染链路

```swift
// AssistantMarkdownTheme.swift 末尾 A2UIBlockView：
//   recompile(): 丢弃不完整尾行 → A2UIDSL.compile(+")" 补换行) → MessageParser.parse
//   → processor.process → surfacesMap.first 存入 @State surfaceVM
//   失败 → failed=true → 回退 AiriCodeBlockView(原文)

```

## 六、已知坑（全部踩过）

1.  **SwiftPM 增量缓存伪报错**：改 Swift 文件后报「符号不存在/switch 不 exhaustive」，但代码明明正确 → `rm -rf .build/debug/Modules .build/out` 后重编。另见「Another instance of SwiftPM (PID …) is already running」——等待或循环 `pgrep -f swift` 后重试。
2.  **BrainSmokeTest 无 XCTest**：用 `expect(name, condition, detail)` / `trace()` / `awaitValue` / `awaitMainValue`（自带 RunLoop.main 驱动，处理 @MainActor 对象必用）。guard else 里**不能 break 跳出 do**，用 `throw A2UIDSL.CompileError` + 外层 do-catch；`JSONSerialization` 也要 try。
3.  **compose delta 断言**（BrainSmokeTest ~193 行）：compose 追加段逐字节断言，**新增 always-on 文件必须同步更新该断言**。
4.  **字符预算**：`HarnessSurface.caps` per-file + `totalCap`；冒烟断言 `seed stays inside the always-on budget`。
5.  **编译期 MainActor**：`SurfaceViewModel`/`MessageProcessor` 是 @MainActor——冒烟同步上下文用 `awaitMainValue`，不要用 `DispatchQueue.main.sync`（可能死锁）。
6.  **用户工作区有大量未提交改动**（README、BrainAgent reasoningDelta、SidebarPanel、BrainSmokeTest 的 thinking 断言等）——**只 add 你自己的文件**，绝不能 `git add -A`/`git add .`。detect-changes 的 critical 评级混入了这些用户改动，不要据此回滚。
7.  GitNexus CLI 需要 `/opt/homebrew/bin/node`（系统 PATH 的 v16 会崩 pino）；后台索引重建曾被 Mate-Engine 拖慢——[AGENTS.md](http://AGENTS.md) 的 impact 要求用文本搜索兜底确认即可。
8.  别删 `/tmp/a2ui`（官方仓库稀疏克隆，调研参考）；不需要时也无需保留。

## 七、验证命令速查

```bash
cd /Users/yangzhiqin/Moppet
swift build 2>&1 | grep -E "error:|Build complete"
.build/debug/Moppet --brain-smoke 2>&1 | tail -1          # 必须 BRAIN SMOKE PASS
.build/debug/Moppet --probe-sidebar /tmp/p.png dark 700   # 探针，rc=0
git add <仅自己的文件> && git commit

```

## 八、验收清单（全部完成后）

-   \[ \] 提交 4 验证提交（本文件第三节）
-   \[ \] P2：点击卡片按钮 → 聊天里出现用户消息 → Brain 继续回答
-   \[ \] P3：`metrics`/`tasks` 宏在 surface 中渲染出 Moppet 原生数据卡
-   \[ \] 全量 brain-smoke PASS（含新增 a2ui 断言）
-   \[ \] 探针深浅色 rc=0
-   \[ \] 向用户汇报：完整提交清单 + 冒烟输出