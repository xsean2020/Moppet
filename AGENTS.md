<!-- gitnexus:start -->
# GitNexus — Code Intelligence

This project is indexed by GitNexus as **Moppet** (6431 symbols, 23422 relationships, 575 execution flows).

> Index stale? Run `node .gitnexus/run.cjs analyze --index-only` from the project root — it auto-selects an available runner. No `.gitnexus/run.cjs` yet? Bootstrap with `npx`, `bunx`, or `pnpm dlx` — e.g. `bunx gitnexus@latest analyze` (npm 11 npx crash; #1939).

## Always Do

- **MUST run impact before editing.** Use `impact({target: "symbolName", direction: "upstream"})` or `node .gitnexus/run.cjs impact "symbolName" --direction upstream --repo .`; report callers, processes, and risk. Never substitute grep for graph analysis.
- **MUST analyze graph changes before committing.** Use `detect_changes({scope: "all"})` (MCP) or `node .gitnexus/run.cjs detect-changes --scope all --repo .` (CLI fallback). `partial: true` or `truncated: true` is not a clean check — a zero means unseen, not unaffected; re-run it. For regression review: `detect_changes({scope: "compare", base_ref: "main"})` or `node .gitnexus/run.cjs detect-changes --scope compare --base-ref "main" --repo .`.
- MUST warn on HIGH/CRITICAL `risk` pre-edit; never use `riskSharedAxes` to waive a HIGH/CRITICAL `risk` warning. Compare File/symbol: MCP File omits axes; Graph-RAG expands File.
- **MUST treat `risk: UNKNOWN` as unresolved, not as low.** An empty caller set is not evidence the symbol is unused — it can also mean the callers are not resolvable by the index (plain-object property access, dynamic dispatch, cross-language calls). `impact` pairs `UNKNOWN` with a `riskNote` saying so. Confirm with a text search before treating the symbol as safe to change or delete; do not proceed on the strength of a zero.
- **MUST use `query({search_query: "concept"})` for concepts/flows, `context({name: "symbolName"})` for a named symbol, or `impact` for blast radius, on read-only callers, dependencies, imports, or execution flow.** Graph first; text search only for empty/`UNKNOWN`/literals.
- For security review, `explain({target: "fileOrSymbol"})` lists taint findings (source→sink flows; needs `analyze --pdg`).

## Never Do

- NEVER edit a function, class, or method before MCP/CLI impact analysis.
- NEVER ignore HIGH or CRITICAL risk warnings from impact analysis, and never read `UNKNOWN` as an all-clear — it means the walk could not answer, which is the one verdict that requires confirming by other means.
- NEVER rename symbols with find-and-replace — use `rename` which understands the call graph.
- NEVER commit before MCP/CLI graph change analysis.

## Resources

| Resource | Use for |
| --- | --- |
| `gitnexus://repo/Moppet/context` | Codebase overview, check index freshness |
| `gitnexus://repo/Moppet/clusters` | All functional areas |
| `gitnexus://repo/Moppet/processes` | All execution flows |
| `gitnexus://repo/Moppet/process/{name}` | Step-by-step execution trace |

## CLI

| Task | Read this skill file |
| --- | --- |
| Understand architecture / "How does X work?" | `.claude/skills/gitnexus-exploring/SKILL.md` |
| Blast radius / "What breaks if I change X?" | `.claude/skills/gitnexus-impact-analysis/SKILL.md` |
| Trace bugs / "Why is X failing?" | `.claude/skills/gitnexus-debugging/SKILL.md` |
| Rename / extract / split / refactor | `.claude/skills/gitnexus-refactoring/SKILL.md` |
| Tools, resources, schema reference | `.claude/skills/gitnexus-guide/SKILL.md` |
| Index, status, clean, wiki CLI commands | `.claude/skills/gitnexus-cli/SKILL.md` |

<!-- gitnexus:end -->

<!-- Assistant 状态收敛规矩（2026-12-01 审计 P1-2 落地，勿删） -->
# Assistant 状态规矩

- **共享 Store 一律单例 + 按类型持有**：`@Observable` 类型（ChatSessionStore）用 `@State`；`ObservableObject` 类型（AssistantWorkspaceStore / SkillsStore / MCPCapabilityCenter）用 `@StateObject`。两者不可互换。
- **同一份事实只在一处持有**：草稿的真相源是 Conversation.draft（Work）与当前会话草稿（Chat），View 层只做 Binding 透传；配置的读取走 `resolveWorkConfiguration(for:)`（会话记录 → 项目配置 → 内存当前值），切换会话时恢复走 `restoreWorkConfiguration(for:)`（末级是全新默认值，两处不要合并）。
- **状态机进 Store，不进 View**：审批、任务步骤终态、会话切换、drain 取消，全部是 Store 的方法 + 可测试的状态转移；View 只渲染状态、不推导状态。
- **View 不做 IO**：不直接调 `NSOpenPanel.runModal()` / `Data(contentsOf:)` / `NSWorkspace.open`，一律走 Service 的 async 方法。
- **探针隔离**：`--probe-*` 启动参数、`debug*` 静态开关、`seed*` 演示数据只在 `#if DEBUG` 的调用点使用；声明本身不包 `#if DEBUG`，新使用点必须在用点包 `#if DEBUG`（见 AssistantView.swift 的探针收拢注释）。
- **持久化三原则**：写盘前先备份（`.bak`）、解码失败保留损坏文件并禁写（`persistenceLoadFailed`）、关闭路径先落盘再置 `isClosed`（`persist(force: true)`）。
- **审批纪律**：审批请求的唯一真相源是 `ApprovalCenter`（pending + 私有 queued 队列 + 15 分钟超时）；UI 只读 `ApprovalStore` 的派生视图，不自建第二份队列；`ApprovalRequest.respond` 单赢，不可二次调用。
