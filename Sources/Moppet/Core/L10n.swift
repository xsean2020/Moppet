import Foundation

/// Lightweight i18n: keys are the English literals; `t()` maps them to the
/// active language. Language override persists in UserDefaults.
enum L10n {

    enum Language: String, CaseIterable, Identifiable {
        case system, english = "en", chinese = "zh-Hans"
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .system: "System"
            case .english: "English"
            case .chinese: "中文"
            }
        }
    }

    static let languageKey = "app.language"

    static var current: Language {
        get { Language(rawValue: UserDefaults.standard.string(forKey: languageKey) ?? "system") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: languageKey)
            // Language switch: drop the cached formatters. Keying on the
            // resolved code already stops old entries being hit — this just
            // frees them right away.
            dateLock.lock()
            dateFormatters.removeAll()
            relativeFormatters.removeAll()
            dateLock.unlock()
        }
    }

    /// Cached per (resolved code, dateStyle, timeStyle) — DateFormatter
    /// construction is expensive and every history/session row formats a
    /// date. Guarded by a lock: callers exist off the main thread
    /// (ToolRegistry, ChatSessionStore) and DateFormatter is not
    /// thread-safe, so formatting is serialized under the same lock.
    private static let dateLock = NSLock()
    private static var dateFormatters: [String: DateFormatter] = [:]

    /// Same deal for the relative-age formatter (one per resolved code).
    private static var relativeFormatters: [String: RelativeDateTimeFormatter] = [:]

    private static var resolvedCode: String {
        switch current {
        case .system:
            return Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-Hans" : "en"
        case .english: return "en"
        case .chinese: return "zh-Hans"
        }
    }

    static func t(_ key: String) -> String {
        resolvedCode == "zh-Hans" ? (zh[key] ?? key) : key
    }

    /// Locale that follows the in-app language switch, NOT the system one.
    /// `Date.formatted(...)` reads the system locale, so an English macOS with
    /// the app set to 中文 produced "Oct 30, 2026" inside a Chinese sentence.
    static var locale: Locale { Locale(identifier: resolvedCode) }

    /// Localized date/time for every UI surface (history, modifications,
    /// session titles). Always route through here instead of
    /// `Date.formatted(date:time:)`.
    static func date(_ date: Date,
                     dateStyle: DateFormatter.Style = .medium,
                     timeStyle: DateFormatter.Style = .short) -> String {
        dateLock.lock(); defer { dateLock.unlock() }
        let key = "\(resolvedCode)-\(dateStyle.rawValue)-\(timeStyle.rawValue)"
        if let cached = dateFormatters[key] {
            return cached.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        dateFormatters[key] = formatter
        return formatter.string(from: date)
    }

    /// "3 小时前" / "3 hours ago" for recent timestamps; absolute date once the
    /// event is older than a week (relative ages stop being useful there).
    static func relativeDate(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        guard interval >= 0, interval < 7 * 24 * 60 * 60 else {
            return self.date(date)
        }
        // Cached per resolved code under the same lock as `date` —
        // RelativeDateTimeFormatter construction is not cheap either and
        // this runs on every history row. The lock is taken here only (the
        // fallback above delegates to `date`, which takes it itself).
        dateLock.lock(); defer { dateLock.unlock() }
        let key = resolvedCode
        if let cached = relativeFormatters[key] {
            return cached.localizedString(for: date, relativeTo: Date())
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        relativeFormatters[key] = formatter
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// Forces the zh table to initialize and sanity-checks known mappings.
    /// A duplicate key in the literal traps at first init (Swift runtime) —
    /// calling this from SmokeTest surfaces that in CI instead of crashing
    /// the app on the user's first settings click.
    static func selfCheck() -> Bool {
        guard zh.count > 50 else { return false }
        return zh["Settings"] == "设置" && zh["Scan"] == "扫描"
            && zh["Permanent"] == "永久删除" && zh["Deleted items"] == "已删除项目"
            && zh["Select sessions"] == "多选会话"
    }
}

/// Convenience used across views: Text(L("Scan")).
func L(_ key: String) -> String { L10n.t(key) }

private let zh: [String: String] = [
    // uninstall batch + history source
    "+%lld more": "另 %lld 个",
    "%1$@ apps · %2$@ data": "App %1$@ · 数据 %2$@",
    " · %lld leftover files": " · %lld 个残留文件",
    // App Management (macOS 15+ TCC) — FDA is read-only, bundle deletes need this
    "Permission denied — macOS 15+ needs the App Management permission (Full Disk Access is not enough). System Settings → Privacy & Security → App Management":
        "没有权限——macOS 15+ 删除其他 App 需要「App 管理」权限（「完全磁盘访问权限」只提供读取权限，并不够）。系统设置 → 隐私与安全性 → App 管理",
    "App Management permission required": "需要「App 管理」权限",
    "On macOS 15+, deleting other apps requires the App Management permission. Full Disk Access only grants read access and is not enough.":
        "macOS 15+ 删除其他 App 需要「App 管理」权限。「完全磁盘访问权限」只提供读取权限，不覆盖删除操作。",
    "If you previously clicked Don't Allow, macOS will not show the prompt again — turn it on in System Settings.":
        "如果之前点过「不允许」，系统不会再弹窗——请在系统设置中手动打开。",
    "Grant App Management…": "去授权「App 管理」…",
    // dashboard lifetime stats
    "Cleaned so far": "累计清理",
    "Open the cleanup history": "打开清理历史",
    "Reading history…": "正在读取历史…",
    "No runs yet — your first clean will show up here.": "还没有清理记录——第一次清理后会出现在这里。",
    "%lld runs": "%lld 次清理",
    "%lld paths": "%lld 个路径",
    "last %@": "最近 %@",
    // scan-scope round (clean/quick scan must never widen)
    "%1$lld / %2$lld": "%1$lld / %2$lld",
    "%1$@ (%2$lld/%3$lld)": "%1$@（%2$lld/%3$lld）",
    "All items selected — click to clear": "已选全部——点击取消",
    "Some items selected — click to clear the section": "已选部分——点击清空该分区",
    "No items selected — click to select all": "未选——点击全选",
    "Scanned %1$lld categories · found %2$lld paths (%3$@)": "已扫描 %1$lld 个类别 · 找到 %2$lld 个路径(%3$@)",
    "%1$lld of %2$lld categories selected": "已选 %1$lld / %2$lld 个类别",
    // clean-configure layout round (coverage summary + grouped list)
    "%1$lld of %2$lld rules selected": "已选 %1$lld / %2$lld 条规则",
    "Scan %lld rules": "扫描 %lld 条规则",
    "Read-only scan — files are removed only after you confirm": "只读扫描——确认后才会删除文件",
    // optimize page layout round (grouped list + task summary)
    "%1$lld tasks · %2$lld need administrator rights": "共 %1$lld 个任务 · %2$lld 个需要管理员权限",
    "Needs administrator rights": "需要管理员权限",
    "Nothing selected — open Clean and pick what to scan.": "没有选中任何项目——请到「清理」页勾选要扫描的内容。",
    // audit-round additions (agent/Brain + status + slim)
    "Uninstall %1$lld apps (%2$@)": "卸载 %1$lld 个应用(%2$@)",
    "Oops, error:": "哎呀，出错了：",
    "Needs your approval:": "需要你批准：",
    "loaded": "已加载",
    "Slimming": "正在瘦身",
    "Kill process (SIGTERM): %@ (pid %lld)?": "结束进程(SIGTERM)：%@（pid %lld）？",
    "Refusing to walk the whole disk / home folder": "拒绝扫描整个磁盘或整个主目录",
    "Unsaved work in that process is lost. System daemons refuse the signal (owned by root).": "该进程中未保存的工作会丢失；系统守护进程会拒绝信号（属 root）。",
    "Move to Trash failed:": "移到废纸篓失败：",
    "selected": "已选",
    "universal binaries": "个通用二进制",
    "Remove Intel code from universal apps (mo slim)": "移除通用应用中的 Intel 代码（mo slim）",
    "Live system health · uptime %@": "实时系统状态 · 已运行 %@",
    "Regenerable build artifacts in your project folders": "项目目录中可再生的构建产物",
    "Maintenance tasks — Finder, DNS, memory and stale state": "维护任务——访达、DNS、内存与过期状态",
    // navigation
    "Dashboard": "仪表盘", "Clean": "清理", "Uninstall": "卸载", "Optimize": "优化",
    "Analyze": "分析", "Status": "状态", "Purge": "项目清理", "History": "历史",
    // sidebar bands — umbrella labels, deliberately different from row titles
    "Space Cleanup": "空间清理", "Maintenance": "系统维护", "Insights": "洞察",
    "Settings": "设置",
    // Network diagnostics (sidebar Insights row + menu bar + NetworkView)
    "Network Diagnostics": "网络诊断", "Network Diagnostics…": "网络诊断…",
    "Run probe": "运行探测", "Self-test": "自检",
    "Never measured on this Mac": "本机尚未测量过",
    "Run a probe to see DNS, TCP, TLS and first-byte latency with a reference from your own history.":
        "运行探测，查看 DNS、TCP、TLS 与首字节延迟，并对照你自己的历史记录。",
    "Read-only — no network setting is changed.": "只读探测——不会修改任何网络设置。",
    "Throughput": "吞吐量", "Downloads ~16 MB — off by default": "将下载约 16 MB——默认关闭",
    "samples": "样本数", "Findings": "发现", "Results": "结果",
    "No obvious bottleneck": "未发现明显瓶颈",
    "Phase timeline": "阶段时间线", "current": "本次", "history": "历史",
    "no history yet": "暂无历史", "Monitoring": "监控",
    "Daily medians · last 7 days": "每日中位数 · 最近 7 天", "Weekly checkup": "每周自检",
    "Install": "安装", "On": "开启", "Off": "关闭", "no samples yet": "暂无样本",
    "Details": "详情", "Environment": "环境", "Interface": "接口", "Gateway": "网关",
    "MTU": "MTU", "Proxy": "代理", "Wi-Fi": "Wi-Fi",
    "Control (fixed IP)": "对照（固定 IP）", "Cold DNS": "冷 DNS",
    "App path (proxy-aware)": "应用路径（含代理）", "Process traffic": "进程流量",
    "Optimizations": "优化动作",
    "Plan first — nothing changes until you confirm": "先看计划——确认前不会修改任何设置",
    "Review plan": "查看计划", "Apply & measure": "应用并测量",
    "DNS target": "DNS 目标", "verdict metric: %@": "判定指标：%@",
    "Switch DNS servers": "切换 DNS 服务器", "Flush DNS cache": "刷新 DNS 缓存",
    "Turn off stale PAC/proxy": "关闭失效的 PAC/代理", "Lower interface MTU": "降低接口 MTU",
    "No-op (self test)": "空操作（自检）",
    "history · n=%lld": "历史 · n=%lld",
    "A measurement decides: if the change does not improve its verdict metric, the rollback above runs automatically.":
        "由测量决定：如果改动没有改善判定指标，上面的回滚命令会自动执行。",
    // one-click: findings → measured actions
    "One-click optimize": "一键优化", "Batch optimization": "批量优化",
    "Applying optimization": "正在应用优化", "Reading current settings…": "正在读取当前设置…",
    "Measuring baseline…": "正在测量基线…", "Applying: %@": "正在应用：%@",
    "Applying…": "正在应用…", "Verifying: %@": "正在验证：%@", "Verifying…": "正在验证…",
    "Measuring after the change…": "正在复测…", "Deciding what to keep…": "正在判定保留项…",
    "Finished": "已完成",
    "Preparing…": "正在准备…", "No safe action matches these findings": "没有与检查结果匹配的安全动作",
    "Combined edits cannot be attributed to one action. Each is kept only if its own verdict metric improves; the rest are rolled back.":
        "多项改动无法精确归因到单个动作。只有判定指标改善的动作会被保留，其余自动回滚。",
    "cold DNS %@ is slow": "冷 DNS %@ 偏慢",
    "resolver stays slow after a cold lookup": "解析器持续偏慢",
    "app path is much slower than the direct path": "应用路径明显慢于直连路径",
    "TCP connects show SYN retransmissions": "TCP 连接出现 SYN 重传",
    "TLS handshake is amplifying far beyond TCP": "TLS 握手耗时远超 TCP",
    "first byte is slow without a specific cause": "首字节偏慢但没有明确原因",
    "Wi-Fi signal %lld dBm — move closer to the access point": "Wi-Fi 信号 %lld dBm——请靠近路由器",
    "Wi-Fi noise %lld dBm — interference needs a channel or placement change":
        "Wi-Fi 噪声 %lld dBm——干扰需要调整信道或位置",
    "%@ is using most of the uplink — stop it before changing settings":
        "%@ 占用了大部分上行带宽——先停止它再改设置",
    "plan only — nothing changed": "仅预览计划——未修改任何设置",
    "no safe action to apply": "没有可安全执行的动作",
    "baseline measurement failed — nothing was changed": "基线测量失败——未修改任何设置",
    "no change survived verification": "没有改动通过验证",
    "after measurement failed — all changes restored": "复测失败——所有改动已恢复",
    "kept only actions whose verdict metric improved; the rest were restored":
        "只保留判定指标改善的动作，其余已恢复",
    "kept only actions whose verdict metric improved; reversible actions were restored":
        "只保留判定指标改善的动作；可逆的改动已恢复",
    "no improvement; this action has no inverse": "没有改善；该动作没有反向操作",
    "kept %1$lld of %2$lld actions": "保留 %1$lld / %2$lld 个动作",
    "Current": "当前", "Target": "目标",
    "Apply command": "执行命令", "Rollback command": "回滚命令",
    "measurement": "测量", "kept": "保留", "rolled back": "已回滚",
    "unchanged": "无变化", "improved": "改善", "regressed": "变差",
    "inconclusive": "无法判定", "Copy report": "复制报告", "Copied": "已复制",
    "Open sample log": "打开样本日志",
    "A/A self-test: nothing changes — every row should read unchanged":
        "A/A 自检：不做任何改变——每一行都应显示无变化",
    "Source: ~/.moppet/network/samples.jsonl": "来源：~/.moppet/network/samples.jsonl",
    // dashboard
    "Zome · desktop pet": "Zome · 桌宠",
    "Show / hide the pet": "显示 / 隐藏宠物",
    "Quick Clean": "快速清理",
    "Scan caches, logs, dev artifacts & installers, then review": "扫描缓存、日志、开发产物与安装包，然后复查",
    "Start here": "从这里开始",
    "Ask the Brain": "问问大脑",
    "Uninstall Apps": "卸载应用",
    "Trash apps and sweep their leftovers": "移入废纸篓并清扫残留",
    "Purge Projects": "清理项目",
    "node_modules & friends across your code folders": "代码目录里的 node_modules 们",
    "chat sessions": "个聊天会话", "rollout JSONL history": "rollout JSONL 历史",
    "MCP server": "MCP 服务器", "AI not configured": "AI 未配置",
    "Settings → AI Provider": "设置 → AI 服务商",
    "Hi Sean 👋": "嗨 Sean 👋",
    "Zome is on the desktop. Everything below is previewed before anything is deleted.": "Zome 就在桌面上。以下所有操作都会先预览，确认后才删除。",
    "%@ used · %@ free of %@": "已用 %@ · 剩余 %@ / 共 %@",
    "Codex-style agent with shell, patches & cleaning tools": "Codex 风格智能体——可执行命令、打补丁、调用清理工具",
    "Add an API key in Settings to enable the agent": "在设置里添加 API Key 即可启用智能体",
    "tools": "个工具",
    // dashboard round 2 — primary action, disk pressure, plain-language status
    "Scan for cleanable items": "扫描可清理项",
    "Open the clean page and scan the current selection": "打开清理页并扫描当前勾选内容",
    "Tight": "空间偏紧",
    "Very low": "空间不足",
    "Available": "可用空间",
    "%@ used of %@": "已用 %@ · 共 %@",
    "Chat history": "聊天记录",
    "%lld tools available": "%lld 个工具可用",
    "Custom endpoint": "自定义端点",
    // sidebar rows — concrete verbs, so the band label is not repeated
    "Cache Clean": "缓存清理",
    "App Uninstall": "应用卸载",
    "Project Cleanup": "项目清理",
    // clean flow
    "Pick what to look for — nothing is deleted before you confirm": "选择要查找的内容——确认前不会删除任何东西",
    "Measuring candidates — read-only pass": "测量候选——只读扫描",
    "Deselect anything you want to keep, then clean": "取消勾选想保留的内容，然后清理",
    "Removing selected items": "正在移除所选内容",
    "Summary of this run": "本次运行汇总",
    "Scan": "扫描", "Rescan": "重新扫描",
    "Back to start": "回到开始", "Done": "完成",
    "locations": "个位置", "Scanning…": "扫描中…",
    "Review": "复查", "Cleaning": "清理中",
    "Installers and archives go to the Trash (recoverable); caches and logs are removed permanently.": "安装包与归档进废纸篓（可恢复）；缓存与日志将永久移除。",
    "Caches and logs are removed permanently. This cannot be undone.": "缓存与日志将永久移除，无法撤销。",
    "Remove %lld items (%@)?": "移除 %1$lld 项（%2$@）？",
    "Clean %@": "清理 %@",
    "%lld paths · %@": "%1$lld 个路径 · %2$@",
    "%@ across %lld paths": "%@ · 共 %lld 个路径",
    "%1$@ · %2$lld of %3$lld paths": "%1$@ · %2$lld/%3$lld 个路径",
    "%@ · %lld files": "%@ · %lld 个文件",
    "Trash-routed items are recoverable from the Trash": "进废纸篓的项目可从废纸篓找回",
    "Freed %@": "已释放 %@",
    "%lld items processed · %lld failed": "已处理 %1$lld 项 · %2$lld 项失败",
    "Recorded to history — %lld audited paths": "已记入历史——共审计 %lld 个路径",
    "operation failed": "操作失败",
    "%lld failed": "%lld 项失败",
    // analyze / status / purge
    "Expand folders to size them — tick paths to trash": "展开目录测量大小——勾选路径进废纸篓",
    "Move %lld to Trash": "移 %lld 项入废纸篓",
    "Measuring your home folder…": "正在测量主目录…",
    "sizing…": "测量中…",
    "Uninstall + data (%@)": "卸载并清数据（%@）",
    "Finding related files…": "正在查找相关文件…",
    "No user leftovers found.": "未发现用户级残留。",
    "Related user files": "相关用户文件",
    "Select an app to see its leftovers.": "选择应用查看残留。",
    "Run": "运行", "Reload": "刷新", "Clear": "清除",
    // history audit trail
    "Audit log of every clean run": "每次清理的审计日志",
    "No runs recorded yet — your first clean will show up here": "还没有清理记录——首次清理后会显示在这里",
    "runs": "次清理", "freed in total": "累计释放", "paths": "个路径",
    "failed": "失败", "Deleted items": "已删除项目",
    "Trash": "废纸篓", "Permanent": "永久删除",
    // permanent-delete round (Uninstall / Analyze no longer route through Trash)
    "Delete apps and sweep their leftovers": "删除应用并清扫残留",
    "Deleted": "已删除",
    "Delete %@ permanently?": "永久删除 %@？",
    "Delete %@ and its data permanently?": "永久删除 %@ 及其数据？",
    "Delete permanently": "永久删除",
    "The app is deleted permanently. This cannot be undone.": "应用将被永久删除，无法撤销。",
    "The app and its selected related files are deleted permanently. This cannot be undone.": "应用及其勾选的关联文件将被永久删除，无法撤销。",
    "%@ deleted": "已删除 %@",
    "%lld related files deleted": "已删除 %lld 个关联文件",
    "Expand folders to size them — tick paths to delete": "展开目录测量大小——勾选路径永久删除",
    "Measuring…": "测量中…",
    "Opening %@…": "正在打开 %@…",
    "Measuring big-file locations…": "正在测量大文件目录…",
    "Measuring %@…": "正在测量 %@…",
    "Measuring %lld / %lld…": "测量中 %1$lld / %2$lld…",
    "Delete %lld": "删除 %lld",
    "Delete %lld items (%@) permanently?": "永久删除 %lld 个项目（%@）？",
    "Items are deleted permanently. This cannot be undone.": "项目将被永久删除，无法撤销。",
    "Deleted %lld paths 🗑": "已删除 %lld 个路径 🗑",
    "kept whitelisted content: %@": "已保留白名单内容：%@",
    // chat
    "Chats": "会话", "New chat": "新会话", "Delete session": "删除会话",
    "Delete chat?": "删除会话？",
    "Select sessions": "多选会话", "Delete chats?": "删除会话？", "Delete": "删除",
    "sessions · rollout JSONL": "会话 · rollout JSONL",
    "No sessions yet": "还没有会话",
    "Send": "发送", "Stop": "停止", "Cancel": "取消", "Save": "保存", "Add": "添加",
    // chat control-strip tooltips
    "AI provider — applies app-wide (Settings syncs)": "AI 厂商——全局生效（与设置页同步）",
    "Model — type a custom id in Settings → AI Provider": "模型——自定义 id 请到 设置 → AI 厂商 填写",
    "Approval — Ask always: confirm every command · On request: the model decides when to escalate · Never ask: auto-run": "审批——每次询问：每条命令都要确认 · 按需询问：模型自行判断何时征求批准 · 从不询问：自动执行",
    "Sandbox — Read-only · Workspace write: edits limited to the working directory · Full access (danger)": "沙箱——只读 · 工作区可写：仅限当前工作目录 · 完全访问（危险）",
    "Sandbox network — on: commands may reach the network in workspace-write; off: fully offline": "沙箱联网——开：工作区可写模式下命令可访问网络；关：完全离线",
    "Web search — server-side search on the ChatGPT backend (codex hosted web_search)": "网页搜索——ChatGPT 后端的服务端搜索（codex hosted web_search）",
    "Attach image (or drag & drop / paste)": "附加图片（也可拖拽 / 粘贴）",
    "attached image": "已附加图片", "Attached image": "已附加图片",
    "Toggle details": "展开或收起详情",
    "A quick question": "一个小问题",
    "Quick question": "小问题",
    "Answer": "回答", "Skip": "跳过",
    "Answer in chat…": "去聊天窗回答…",
    // startup items
    "Startup": "启动项", "Enable": "启用", "Disable": "禁用",
    "user agent": "用户代理", "global agent": "全局代理", "daemon": "守护进程",
    "Needs administrator rights to change": "修改需要管理员权限",
    "Yours — no password needed": "你的项目——无需密码",
    // slim (mo slim parity)
    "Slim": "瘦身",
    "No universal apps with Intel code found": "没有发现含 Intel 代码的通用二进制应用",
    "Sign in with ChatGPT": "使用 ChatGPT 登录",
    "Waiting for authorization…": "等待授权…", "Waiting…": "等待…",
    // settings
    "Pet Identity": "宠物身份", "Name": "名字",
    "Save identity": "保存身份",
    "Codex Subscription (ChatGPT plan)": "Codex 订阅（ChatGPT 套餐）",
    "AI Provider": "AI 服务商", "Vendor": "厂商", "Model": "模型",
    "Test connection": "测试连接", "Saved ✓": "已保存 ✓",
    "Model list": "模型清单", "Refresh from API": "从 API 刷新", "Remove from list": "从清单移除",
    // provider cards (ZCode-style)
    "Provider Name": "Provider 名称", "Rename": "重命名",
    "Name already exists": "名称已存在", "Name cannot be empty": "名称不能为空",
    "New Provider": "新 Provider", "Active provider": "当前使用的 Provider",
    "Add model": "添加模型", "API format": "API 格式",
    "Show key": "显示密钥", "Hide key": "隐藏密钥",
    "No models configured — add one to use this provider in chat": "还没有配置模型——添加后即可在聊天中使用",
    "No custom providers yet": "还没有自定义 Provider",
    "Custom Providers": "自定义 Provider", "Add provider": "添加 Provider",
    "Edit provider": "编辑 Provider", "Delete provider": "删除 Provider",
    "Desktop Pet": "桌宠", "Launch at login": "开机自启",
    "Whitelist": "白名单", "Always protected": "始终保护",
    "Scan Result Cache": "扫描结果缓存", "Clear cache": "清除缓存", "entries": "条",
    "About": "关于",
    // uninstall
    "Select all": "全选", "Deselect all": "取消全选", "sizing": "测量中",
    "Uninstall (app only)": "卸载（仅应用）", "Search apps": "搜索应用",
    "System leftovers": "系统残留",
    "Remove system leftovers…": "移除系统残留…",
    // misc buttons
    "Quick Scan": "快速扫描", "Main Window": "主窗口", "Sleep": "睡觉", "Chat": "聊天",
    // menu bar extra / pet quick menu
    "Show / Hide Pet": "显示 / 隐藏宠物",
    // 菜单栏（.commands）与命令面板
    "Command Palette…": "命令面板…",
    "Appearance": "外观",
    "Follow System": "跟随系统",
    "Light": "浅色",
    "Dark": "深色",
    "Find": "查找",
    "Toggle Sidebar": "显示 / 隐藏侧栏",
    "Show Sidebar": "显示侧栏",
    "Hide Sidebar": "隐藏侧栏",
    "Pages": "页面",
    "Actions": "动作",
    "Pet": "桌宠",
    "Search pages and actions": "搜索页面与动作",
    "No commands match “%@”": "没有匹配「%@」的命令",
    "Try a page name — Clean, Analyze, Settings — or an action.": "试试页面名（清理、分析、设置）或一个动作。",
    "Quick Scan & Clean": "快速扫描清理",
    "Copy Path": "拷贝路径",
    "Path copied": "已拷贝路径",
    "Open Main Window": "打开主窗口",
    "Open AI Chat": "打开 AI 聊天",
    "Quick Scan & Clean…": "快速扫描清理…",
    "Quit": "退出",
    "Quit %@ first?": "先退出 %@？",
    "Quit & Clean": "退出并清理",
    "Browser caches can only be cleared while the browser is closed — a running browser keeps rewriting them. Unsaved tabs/forms may be lost (most browsers restore tabs on relaunch).": "浏览器运行时无法彻底清理缓存——运行中的浏览器会持续重写缓存。未保存的标签页/表单可能丢失（多数浏览器重开后可恢复）。",
    "Double-click me to chat": "双击我直接聊天",
    "Login cancelled": "已取消登录",
    // quick chat on the pet
    "Ask me anything…": "问点什么…",
    "Approve": "批准", "Deny": "拒绝",
    "Thinking…": "思考中…",
    // Brain 并行任务：任务卡阶段标签 / 摘要头 / 气泡公告
    "Tasks": "任务",
    "Running": "运行中",
    "Queued": "排队中",
    "Waiting for you": "等你处理",
    "Collapse": "收起",
    "Expand": "展开",
    "Cancel task": "取消任务",
    "Starting task:": "开始任务：",
    "Task done:": "任务完成：",
    "Task failed:": "任务失败：",
    "Task cancelled:": "任务已取消：",
    "Busy — routed to a parallel task; result lands in the chat window.": "忙——已转并行任务，结果见聊天窗口。",
    "Previous task result": "上一个任务结果",
    "Next task result": "下一个任务结果",
    "Elapsed time": "已用时",
    "Answers stream here · full history lives in the chat window": "回答会在这里流式显示 · 完整历史在聊天窗",
    "⏎ send · Esc close": "⏎ 发送 · Esc 关闭",
    "Provider": "服务商",
    "Close": "关闭",
    // codex login
    "Use device code instead": "改用设备码登录",
    "Browser opened — finish signing in, then come back…": "已打开浏览器——请在页面完成登录后回来…",
    // status / optimize / purge
    "Output": "输出", "Disk · %@": "磁盘 · %@", "Top processes": "进程资源占用",
    // status dashboard round (metric cards + disk scale + process legend)
    "CPU": "CPU", "Memory": "内存", "Network": "网络", "Battery": "电池",
    "Charging": "充电中", "On battery": "使用电池", "Process": "进程",
    "Last 2 minutes": "近 2 分钟",
    "%1$@ used · %2$@ total": "%1$@ 已用 · 共 %2$@",
    "Scanning project folders…": "正在扫描项目目录…", "Search roots": "搜索根目录",
    "Restore default folders": "恢复默认目录",
    "%@ free": "%@ 可用",
    "Process data unavailable": "暂时拿不到进程数据",
    // ring dashboard round: disk became a quadrant, so it needs its own label
    "Disk": "磁盘",
    "Sorted by CPU · refreshed every 2 seconds": "按 CPU 排序 · 每 2 秒刷新",
    "No battery": "无电池",
    // status engine round: quadrant curves + click-through detail panel
    "Disk I/O": "磁盘 I/O",
    "Waiting for samples…": "等待采样…",
    "Current usage": "当前使用率",
    "User share": "用户态",
    "System share": "系统态",
    "Cores": "核心数",
    "Used memory": "已用内存",
    "Available memory": "可用内存",
    "Compressed memory": "压缩内存",
    "Memory pressure": "内存压力",
    "Basis": "口径",
    "Used = active + wired + compressed − purgeable": "已用 = 活跃 + 联动 + 压缩 − 可清除",
    "Volume": "卷",
    "Total capacity": "总容量",
    "Used capacity": "已用容量",
    "Available capacity": "可用容量",
    "read": "读", "write": "写",
    "Current charge": "当前电量",
    "Charge state": "充电状态",
    "Fully charged": "已充满",
    "Discharging": "放电中",
    "Power source": "电源状态",
    "AC power": "电源适配器",
    "Battery power": "电池供电",
    "This Mac has no battery": "这台 Mac 没有电池",
    "Click the quadrant again to collapse": "再次点击象限收起",
    "avg": "平均",
    "%1$lld active · %2$lld disabled": "%1$lld 个启用 · %2$lld 个已禁用",
    "%lld Apple system items hidden": "已隐藏 %lld 个 Apple 系统项",
    "newer apps may register via System Settings → Login Items": "新应用可能通过 系统设置 → 登录项 注册",
    // startup
    "Scanning launch folders…": "正在扫描启动项…",
    "No third-party launch items found": "未发现第三方启动项",
    "How this works": "工作原理",
    "Each row is a launchd plist from ~/Library/LaunchAgents, /Library/LaunchAgents or /Library/LaunchDaemons. Disabling sets its Disabled flag (persistent) and unloads it right away — reversible, nothing is deleted. Global items need administrator rights. Apple system items are hidden (disabling boot daemons can wedge macOS).": "每一行对应 ~/Library/LaunchAgents、/Library/LaunchAgents 或 /Library/LaunchDaemons 中的一个 launchd 配置。禁用会写入 Disabled 标志（持久生效）并立即卸载——完全可逆，不删除任何东西。全局项目需要管理员权限。Apple 系统项已隐藏（禁用系统守护进程可能搞挂 macOS）。",
    // slim
    "Scanning applications…": "正在扫描应用…",
    "%1$lld selected · %2$@": "已选 %1$lld 个 · %2$@",
    "How slimming works": "瘦身原理",
    "Each selected app is copied, its Intel slices (x86_64/i386) removed with lipo, re-signed and code-signature-verified — only then does the original move to the Trash and the slimmed copy takes its place. App Store, Apple and running apps are never touched. An app update restores the Intel code. %@.": "每个选中的应用都会先复制副本，用 lipo 移除 Intel 切片（x86_64/i386），重签并校验代码签名——通过后原件才移入废纸篓、瘦身版就位。App Store、Apple 与运行中的应用绝不动。应用更新会带回 Intel 代码。%@。",
    "Intel code": "Intel 代码",
    "Slim %lld apps?": "瘦身 %lld 个应用？",
    "Intel slices (%@) will be removed from verified copies; originals move to the Trash as the rollback. Apps re-signed ad-hoc may ask for confirmation on first launch.": "将从校验通过的副本中移除 Intel 切片（%@）；原件移入废纸篓作为回滚保障。ad-hoc 重签的应用首次启动可能要求确认。",
    "Apple Silicon — removing Intel code is safe after verification": "Apple Silicon——校验通过后移除 Intel 代码是安全的",
    "Intel Mac — slimming is disabled (removing x86_64 would leave apps unusable here)": "Intel Mac——瘦身已禁用（移除 x86_64 会让应用在这台机器上无法使用）",
    // chat transcript
    "writing": "写入中", "Other": "其他", "Plan": "计划", "output": "输出",
    "\"%@\" and its rollout history will be removed. This cannot be undone.": "“%@”及其 rollout 历史将被删除，无法撤销。",
    "type your own answer…": "输入自定义回答…",
    // settings
    "Persona · system prompt soul": "人设 · 系统提示词的灵魂",
    "Written to %@. Prepend-style: it becomes the first section of the agent's system prompt on every turn. Markdown supported.": "写入 %@。前缀式：它会成为每轮 agent 系统提示词的第一节。支持 Markdown。",
    "Takes effect immediately on visible texts.": "对界面文案立即生效。",
    "Sign in with your ChatGPT account (Plus/Pro/Team). A browser window opens auth.openai.com; the token is stored in the Keychain and the chat runs on the ChatGPT codex backend — no API key needed.": "用 ChatGPT 账号（Plus/Pro/Team）登录。将打开浏览器进入 auth.openai.com；令牌存入钥匙串，聊天运行在 ChatGPT codex 后端——无需 API Key。",
    "active · %@": "已启用 · %@",
    "Model list is empty — add an id or refresh from the API": "模型清单为空——添加 id 或从 API 刷新",
    "Powered by swift-ai-sdk — one agent, many vendors. Each provider keeps its own API key (stored in ~/.moppet/ai-keys.json, chmod 0600 — no keychain prompts); switching providers loads that provider's key.": "基于 swift-ai-sdk——一个智能体，多家厂商。各 Provider 的 API Key 独立保存（~/.moppet/ai-keys.json，权限 0600——不再弹钥匙串）；切换时自动载入对应 Key。",
    "ZCode-style: add any OpenAI-compatible endpoint (vLLM, LM Studio, one-api, new gateways). Config lives at ~/.moppet/ai-providers.json; each provider keeps its own key and model list. Names must be unique — duplicates are rejected.": "ZCode 式：添加任意 OpenAI 兼容端点（vLLM、LM Studio、one-api、各类新网关）。配置位于 ~/.moppet/ai-providers.json；每个 Provider 有自己的 Key 与模型清单。名称必须唯一——重名会被拒绝。",
    "Expose all %lld tools to external AI agents. Toggle runs an HTTP MCP server inside this app; clients connect over the network — no stdio wiring.": "把全部 %lld 个工具暴露给外部 AI 智能体。开关会在应用内启动 HTTP MCP 服务器；客户端经网络连接——无需 stdio 接线。",
    "or stdio: Moppet --mcp": "或 stdio：Moppet --mcp",
    "Heavy directory measurements are cached (3-day TTL, invalidated when a folder changes) — warm Analyze/Uninstall runs are instant.": "重型目录测量有缓存（3 天有效，目录一变即失效）——缓热后的分析/卸载瞬间完成。",
    "One glob per line. Matching paths are never scanned or deleted. Lines starting with # are ignored.": "每行一个 glob。匹配路径不会被扫描或删除。# 开头的行会被忽略。",
    "Regardless of whitelist or rules, this app refuses to delete anything outside your home directory and never touches:": "无论白名单或规则如何，本应用都拒绝删除主目录之外的任何内容，并且绝不触碰：",
    "Moppet 1.0 — a SwiftUI experiment pairing AIRI's design language with a mole-style cleaning engine. Clean previews everything before deleting; installers and archives are moved to the Trash.": "Moppet 1.0——AIRI 设计语言 × mole 式清理引擎的 SwiftUI 实验。清理前先完整预览；安装包与归档移入废纸篓。",
    "Saved": "已保存", "Save whitelist": "保存白名单", "Language": "语言",
    "Start %@ with your Mac (SMAppService)": "开机时随 macOS 启动 %@（SMAppService）",
    "Run MCP server (HTTP)": "运行 MCP 服务器（HTTP）",
    "listening on %@": "监听中 %@", "stopped": "已停止",
    "MCP Server": "MCP 服务器",
    "Saved ✓ — applies to the next message": "已保存 ✓——下一条消息生效",
    "sk-… (optional for local servers)": "sk-…（本地服务可留空）",
    "model id, e.g. glm-4.6": "模型 id，如 glm-4.6",
    // protected categories
    "Preferences & safety configuration": "偏好与安全配置",
    "Keychains": "钥匙串", "Cookies": "Cookie", "Messages": "信息", "Mail": "邮件",
    "iCloud Drive": "iCloud 云盘", "Device Backups": "设备备份",
    "Group Containers": "群组容器", "Preferences": "偏好设置", "Accounts": "账户",
    "Safari Data": "Safari 数据", "Browser Profiles": "浏览器配置", "Login Items": "登录项",
    "Base URL": "接口地址（Base URL）", "API Key": "API Key",
    "Base URL (profile)": "接口地址", "API Key (profile)": "API Key",
    // MARK: v15.30 UX round
    // navigation / app chrome
    "System": "系统", "General": "通用", "All": "全部", "Size": "大小",
    "Settings…": "设置…",
    "%@ · desktop pet": "%@ · 桌宠",
    "Good morning": "早上好", "Good afternoon": "下午好", "Good evening": "晚上好",
    "%@ is on the desktop. Everything below is previewed before anything is deleted.":
        "%@ 就在桌面上。以下所有操作都会先预览，确认后才删除。",
    // clean flow
    "Nothing to clean": "没有可清理项",
    "The scan found no reclaimable space in the selected sections.": "所选分区里没有可回收的空间。",
    "Adjust selection": "调整选择",
    "Show less": "收起", "Show more": "展开",
    "Show all %lld paths": "显示全部 %lld 个路径",
    "Found %lld paths (%@)": "找到 %1$lld 个路径（%2$@）",
    "Nothing to clean ✨": "没有需要清理的 ✨",
    // uninstall
    "Move apps to the Trash and sweep their leftovers": "把应用移入废纸篓并清扫残留",
    "No apps installed": "没有已安装的应用",
    "No apps match your search": "没有匹配搜索的应用",
    "Try a shorter or different name.": "试试更短或别的名字。",
    "Clear search": "清除搜索",
    "Uninstall %lld apps + data (%@)": "卸载并清数据 %1$lld 个应用（%2$@）",
    "Uninstall %lld apps + data (%@)?": "卸载并清数据 %1$lld 个应用（%2$@）？",
    "Uninstall %lld apps + data": "卸载并清数据 %lld 个应用",
    "The apps and their user data (preferences, caches, containers, saved state, logs…) are deleted permanently. This cannot be undone.": "App 与其用户数据（偏好设置、缓存、容器、恢复状态、日志等）将被永久删除，无法撤销。",
    "Uninstalling…": "卸载中…",
    "Moved to Trash": "已移入废纸篓",
    "Uninstalled %lld apps 🗑": "已卸载 %lld 个应用 🗑",
    "Uninstalled %@": "已卸载 %@",
    "%@ moved to Trash": "%@ 已移入废纸篓",
    "app removal failed": "应用移除失败",
    "%lld related files trashed": "%lld 个关联文件已入废纸篓",
    "removed %lld system items": "已移除 %lld 个系统级项目",
    // history / analyze
    "Clear all history?": "清空全部历史？",
    "All %lld run records are erased. This cannot be undone.": "将擦除全部 %lld 条运行记录，无法撤销。",
    "No runs recorded yet": "还没有运行记录",
    "Your first clean will show up here — every removed path is audited.": "第一次清理会显示在这里——每个被移除的路径都有审计。",
    "Start a clean": "去清理",
    "Move %lld items (%@) to Trash?": "把 %1$lld 项（%2$@）移入废纸篓？",
    "Move to Trash": "移入废纸篓",
    "Items go to the Trash and stay recoverable until it is emptied.": "项目将进入废纸篓，清空前都可恢复。",
    "Trashed %lld paths 🗑": "已把 %lld 个路径移入废纸篓 🗑",
    // optimize / purge
    "Run “%@”?": "运行“%@”？",
    "This maintenance task changes system state and needs administrator rights.":
        "此维护任务会更改系统状态，需要管理员权限。",
    "This maintenance task changes system state.": "此维护任务会更改系统状态。",
    "Purge %lld directories (%@)?": "清理 %1$lld 个目录（%2$@）？",
    "Build artifacts are regenerated on the next build — but deletion here is immediate and NOT routed through the Trash.":
        "构建产物会在下次构建时重新生成——但这里的删除是立即的，不经过废纸篓。",
    "Removed %lld directories · %@ freed": "已移除 %1$lld 个目录 · 释放 %2$@",
    "Found %lld artifact dirs (%@)": "找到 %1$lld 个产物目录（%2$@）",
    "Found %lld artifact folders — measuring sizes…": "找到 %1$lld 个产物目录——正在测量体积…",
    "No regenerable build artifacts found": "未发现可再生的构建产物",
    "The scanned folders contain no regenerable build directories (node_modules, build, target, DerivedData…) right now.":
        "当前扫描的文件夹里没有可再生的构建目录（node_modules、build、target、DerivedData…）。",
    "Scanning %@…": "正在扫描 %@…",
    "No artifacts found ✨": "没有找到构建产物 ✨",
    "Purged %@": "已清理 %@",
    "Folder not found: %@": "找不到文件夹：%@",
    // pet
    "Awake! ✨": "醒啦！✨",
    "Wake": "唤醒",
    "Hi! I'm %@ 🦫  Click to chat · double-click for the full window":
        "嗨！我是 %@ 🦫 点我聊天 · 双击开完整窗口",
    "Auto-dismisses after 5 minutes": "5 分钟后自动关闭",
    // quick chat
    "No AI provider configured yet — open Settings to add an API key or sign in.":
        "还没有配置 AI 服务商——请打开设置添加 API Key 或登录。",
    "%@ is chat-window only — double-click the pet to open it": "%@ 只能在聊天窗口使用——双击宠物打开",
    "The model returned no text — open the chat window for details.":
        "模型没有返回文字内容——详情见聊天窗口。",
    "The model returned an error with no details.": "模型返回了错误，但没有给出原因。",
    "(empty response)": "（空回复）",
    // chat window
    "set an API key in Settings": "请在设置里配置 API Key",
    "sandbox": "沙盒",
    "%lld sessions": "%lld 个会话", "recent %lld": "最近 %lld 条",
    "%lld chats and their rollout history will be removed. This cannot be undone.":
        "将删除 %lld 个聊天及其 rollout 历史，无法撤销。",
    "Chat with %@ — the desktop pet with a Codex-grade agent brain: shell, resumable exec, file patches, images, plans, cleaning tools, MCP. Type / for commands.":
        "和 %@ 聊聊——这只桌宠有 Codex 级的智能体大脑：shell、可恢复执行、文件补丁、图片、计划、清理工具、MCP。输入 / 查看命令。",
    "Chat with %@ — clean, build, fix, analyze…  ( / for commands )":
        "和 %@ 聊——清理、构建、修问题、分析…（输入 / 查看命令）",
    "export failed": "导出失败",
    "copied %lld chars": "已复制 %lld 个字符",
    "no assistant reply to copy yet": "还没有可复制的回复",
    "compacting…": "压缩中…",
    "%@ is chat-window only": "%@ 只能在聊天窗口使用",
    "(unreadable image)": "（图片无法读取）",
    "Turn cancelled": "回合已取消",
    "Back to bottom": "回到底部",
    "Reasoning": "思考",
    "Question timed out — no answer was sent.": "提问超时——没有发送任何回答。",
    // slash summaries
    "list commands": "列出命令",
    "session config + token usage": "会话配置与 token 用量",
    "connected MCP servers & tools": "已连接的 MCP 服务器与工具",
    "start a new chat": "开始新聊天",
    "summarize history to free context": "总结历史以释放上下文",
    "have the agent write AGENTS.md for this folder": "让智能体为此目录写 AGENTS.md",
    "git diff of the workspace": "工作区的 git diff",
    "print working directory": "打印工作目录",
    "/cd <path> — change working directory": "/cd <路径>——切换工作目录",
    "running exec sessions": "运行中的执行会话",
    "/stop [id] — stop exec sessions": "/stop [id]——停止执行会话",
    "export chat as Markdown": "把聊天导出为 Markdown",
    "copy last reply": "复制最后一条回复",
    // settings sections / pet card
    "Data & Safety": "数据与安全",
    "Small": "小", "Medium": "中", "Large": "大",
    "Follow window screen": "跟随窗口屏幕",
    "Move the pet to the display where the main or chat window lives — turn off to keep a hand-placed pet where you put it.":
        "把宠物移到主窗口或聊天窗口所在的显示器——关闭后手动摆放的宠物会留在原地。",
    // MARK: v15.32 startup-items round
    "Disabled": "已禁用", "Enabled": "已启用",
    // Switch round: the row's switch replaces the old status pill + hover
    // buttons, so the page needs one line that says what "off" actually does.
    "Turning one off unloads it now and keeps it off — reversible, nothing is deleted.":
        "关闭会立即卸载并保持禁用——完全可逆，不会删除任何东西。",
    "Nothing registers itself at login right now — apps you install later will appear here.":
        "当前没有第三方登录项——之后安装的应用会自动出现在这里。",
    "Kill": "结束进程",
    "Kill process (SIGTERM)": "结束进程（SIGTERM）",
    "Sent TERM to %@ (pid %lld)": "已向 %1$@（pid %2$lld）发送 TERM",
    "Could not kill pid %lld — owned by root?": "无法结束 pid %lld——可能是 root 进程？",
    "Measured %lld entries (%@)": "已测量 %1$lld 项（%2$@）",
    "Cleaning scope: %@": "清理范围：%@",
    "%lld items": "%lld 个条目",
    "%@ total": "共 %@",
    "Click to enter": "点击进入",
    "Nothing measurable in this folder": "这个文件夹里没有可测量的内容",
    "Disable login agents & daemons — stop background auto-starts": "禁用登录代理与守护进程——阻止后台自启",
    // MARK: gap-analysis P0 round (FDA / hogs / orphans / large files / export / scheduler)
    "Full Disk Access is off": "未开启「完全磁盘访问权限」",
    "Some locations (Mail, Messages, Safari data) can't be scanned without it — the scan may look emptier than reality.":
        "没有它就无法扫描某些位置（邮件、信息、Safari 数据）——扫描结果可能比实际偏少。",
    "Open Settings": "打开系统设置",
    "Mail, Messages and backup sizes can't be measured without it — grant access in System Settings.":
        "没有它就无法测量邮件、信息与备份的大小——请在系统设置中授权。",
    "Space Hogs": "空间大户", "Large Files": "大文件", "Orphans": "孤立残留",
    "Snapshot, Docker and Homebrew disk usage — with warnings where it hurts":
        "快照、Docker 与 Homebrew 的磁盘占用——该警告的地方会警告",
    "APFS Local Snapshots": "APFS 本地快照",
    "%1$@ used · %2$@ reclaimable": "%1$@ 已用 · %2$@ 可回收",
    "%@ reclaimable now": "当前可回收 %@",
    "Docker prune + Homebrew cleanup — snapshots are managed by macOS": "Docker prune + Homebrew cleanup——快照由 macOS 管理",
    "macOS doesn't report per-snapshot size — it appears as purgeable space.": "macOS 不提供单个快照的大小——它体现为「可清除空间」。",
    "%1$lld snapshots · about %2$@ purgeable": "%1$lld 个快照 · 可清除空间约 %2$@",
    "Snapshots share data blocks, so macOS can't size them individually — the figure above is the whole group's purgeable space.": "快照之间共享数据块，macOS 无法逐个计量——上面显示的是整组可清除空间。",
    "Nothing stored": "无数据",
    "Type": "类型",
    "Count": "数量",
    "Homebrew is installed — no old versions to clean": "Homebrew 已安装——没有可清理的旧版本",
    "Locked": "已锁定",
    "Locked: %@": "已锁定：%@",
    "Locked: inside ~/%@ (protected user data)": "已锁定：位于 ~/%@（受保护的用户数据）",
    "Locked: on your whitelist": "已锁定：在你的白名单里",
    "Locked: protected system location": "已锁定：受保护的系统位置",
    "Locked: outside your home folder": "已锁定：不在你的主目录内",
    "Locked rows live inside protected user-data folders (Documents, Desktop, Pictures, Music, Movies) — Moppet never deletes those. Use Show in Finder to manage them.": "带锁的行位于受保护的用户数据文件夹（文档、桌面、图片、音乐、影片）内——Moppet 永不删除这些内容。请用「在访达中显示」自行处理。",
    "%lld snapshots — Time Machine hourly backups holding purgeable disk space":
        "%lld 个快照——Time Machine 的每小时备份，占着可清除的磁盘空间",
    "No local snapshots — nothing to reclaim here.": "没有本地快照——这里没有可回收的。",
    "Checking…": "检查中…",
    "…and %lld older": "…另有 %lld 个更早的",
    "Deleting a snapshot is permanent and removes that restore point.": "删除快照不可恢复，会移除对应的恢复点。",
    "Delete %lld Selected": "删除已选的 %lld 个",
    "Delete %lld local snapshots?": "删除 %lld 个本地快照？",
    "Local snapshots are Time Machine restore points on this disk. Deleted ones cannot be recovered.":
        "本地快照是这块盘上的 Time Machine 恢复点，删除后无法找回。",
    "Deleted %lld snapshots": "已删除 %lld 个快照",
    "Deleted with %lld failures": "已删除，%lld 个失败",
    "Docker": "Docker",
    "Daemon not running": "守护进程未运行",
    "Docker is not installed.": "未安装 Docker。",
    "Docker is installed but not running.": "已安装 Docker，但未在运行。",
    "%@ across images, containers, volumes and build cache": "镜像、容器、卷与构建缓存共 %@",
    "Images": "镜像", "Containers": "容器", "Volumes": "卷", "Build cache": "构建缓存",
    "Prune Unused": "清理未使用",
    // Space Hogs row actions — the size lives in the row's subtitle, so the
    // button only has to name the verb ("Prune Unused" overflowed its column).
    "Prune": "清理",
    "Clean up": "清理旧版本",
    "Reclaimable now": "可立即回收",
    "Prune removes STOPPED containers, unused networks, dangling images and build cache. Running containers and volume data are never touched.":
        "清理会删除已停止的容器、未使用的网络、悬空镜像与构建缓存。运行中的容器和卷数据绝不触碰。",
    "Run docker system prune?": "运行 docker system prune？",
    "Stopped containers, unused networks, dangling images and build cache will be removed permanently.":
        "已停止的容器、未使用的网络、悬空镜像与构建缓存将被永久删除。",
    "Docker prune finished": "Docker 清理完成",
    "Docker prune finished — nothing to remove": "Docker 清理完成——没有需要删除的",
    "Homebrew Old Versions": "Homebrew 旧版本",
    "No old versions to clean": "没有可清理的旧版本",
    "%1$@ in %2$lld items would be removed": "将移除 %2$lld 项，共 %1$@",
    "Removes old Cellar versions and expired downloads — rollback means reinstalling.":
        "移除 Cellar 旧版本与过期下载——回滚意味着重新安装。",
    "Run brew cleanup?": "运行 brew cleanup？",
    "Old Cellar versions and expired downloads are removed. Rolling back means reinstalling the formula.":
        "Cellar 旧版本与过期下载会被移除。回滚需要重新安装对应 formula。",
    "Run brew cleanup": "运行 brew cleanup",
    "brew cleanup finished — about %@ reclaimed": "brew cleanup 完成——约释放 %@",
    "Protected Data (read-only)": "受保护数据（只读）",
    "Real user data — Moppet reports the size and hands you to the tool that manages it.":
        "真实的用户数据——Moppet 只报告大小，并把管理交给对应的工具。",
    "iPhone / iPad Backups": "iPhone / iPad 备份",
    "Mail Attachments & Data": "邮件附件与数据",
    "Messages Attachments & Data": "信息附件与数据",
    "Needs Full Disk Access to measure": "需要「完全磁盘访问权限」才能测量",
    "Unknown": "未知",
    "Manage in Finder": "在访达中管理",
    "Show in Finder": "在访达中显示",
    "Orphan Residue": "孤立残留",
    "Leftovers of apps that are no longer installed — moved to the Trash, recoverable":
        "已卸载应用留下的残余——移入废纸篓，可恢复",
    "No orphan residue found": "未发现孤立残留",
    "Find leftover residue": "查找残留",
    "Nothing in the Library belongs to an app that's gone.": "资源库里没有属于已卸载应用的内容了。",
    "Library folders, preference plists and containers of apps you already removed will show up here.":
        "你已删除应用在资源库中的文件夹、偏好设置与容器会出现在这里。",
    "No orphans left": "没有孤残留下了",
    "Everything previously found has been cleared. Rescan after uninstalling more apps.":
        "之前发现的残留已清空。卸载更多应用后可重新扫描。",
    "%1$@ of orphan residue in %2$lld items": "孤立残留 %1$@，共 %2$lld 项",
    "Dirs untouched for 30+ days whose owning app is gone. Vendor helpers of installed apps are never listed.":
        "30 天以上未动、所属应用已不在的目录。已安装应用的厂商组件绝不会被列出。",
    "Scanning Library — comparing bundle ids against installed apps…": "正在扫描资源库——与已安装应用的 bundle id 比对…",
    "%lld of %lld selected": "已选 %1$lld / %2$lld",
    "Move %lld orphan items to the Trash?": "把 %lld 项孤立残留移入废纸篓？",
    "Items go to the Trash and can be restored from there. Only paths that pass the safety layer are removed.":
        "条目会移入废纸篓，可从那里恢复。只有通过安全层的路径才会被删除。",
    "Moved %1$@ of residue to the Trash (%2$@)": "已将 %1$@ 个残留移入废纸篓（%2$@）",
    "Moved %1$@ items — %2$@ failed": "已移动 %1$@ 项——%2$@ 个失败",
    "untouched since %@": "%@ 之后未动",
    "Biggest files on disk — select and move to the Trash": "磁盘上最大的文件——勾选后移入废纸篓",
    "Min size": "最小大小", "Scope": "范围",
    "User Folders": "用户文件夹", "Whole Home": "整个主目录", "Containers & Caches": "容器与缓存",
    // large files → custom scan folders
    "Custom Folder": "自定义目录",
    "Add Folder…": "添加目录…",
    "Remove folder": "移除目录",
    "Pick at least one folder to scan.": "请至少选择一个要扫描的目录",
    "Choose folders to scan": "选择要扫描的目录",
    "Folder not found": "目录不存在",
    "None of the chosen folders exist anymore — add a folder and scan again.":
        "所选目录都已不存在——请重新添加目录后再扫描。",
    "No large files found": "没有找到大文件",
    "Try a smaller size filter or another scope.": "试试调低大小门槛或换一个范围。",
    "Spotlight indexing seems off — results may be incomplete. Turn it on in System Settings → Siri & Spotlight.":
        "Spotlight 索引似乎未开启——结果可能不完整。请在系统设置 → Siri 与聚焦中开启。",
    "Select all deletable": "全选可删除项",
    "%1$@ selected of %2$@ total": "已选 %1$@ / 共 %2$@",
    "Protected by the safety layer — user data is never deleted": "受安全层保护——用户数据绝不会被删除",
    "modified %@": "修改于 %@",
    "Move %lld files to the Trash?": "把 %lld 个文件移入废纸篓？",
    "Files go to the Trash and can be restored from there.": "文件会移入废纸篓，可从那里恢复。",
    "Moved %lld files (%@) to the Trash": "已将 %1$lld 个文件（%2$@）移入废纸篓",
    "Moved %1$lld files — %2$lld failed": "已移动 %1$lld 个文件——%2$lld 个失败",
    "Trash %@": "废纸篓（%@）",
    "Confirm": "确认",
    "Scheduled Clean": "定时清理",
    "Scheduled": "定时",
    "Clean automatically": "自动清理",
    "Runs the safe set (caches, logs, dev package caches) in the background — never the Trash, installers or whole-home scans.":
        "后台只清理安全集合（缓存、日志、开发包缓存）——绝不碰废纸篓、安装包与全盘扫描。",
    "Frequency": "频率", "Every day": "每天", "Every week": "每周",
    "Sunday": "周日", "Monday": "周一", "Tuesday": "周二", "Wednesday": "周三",
    "Thursday": "周四", "Friday": "周五", "Saturday": "周六",
    "Every day at %@": "每天 %@",
    "Every %@ at %@": "每%1$@ %2$@",
    "Installed — %@": "已安装——%@",
    "Failed: %@": "失败：%@",
    "Export CSV": "导出 CSV", "Export JSON": "导出 JSON",
    "Export PDF": "导出 PDF",
    "Export history as PDF": "把历史导出为 PDF",
    "Export history as CSV": "把历史导出为 CSV", "Export history as JSON": "把历史导出为 JSON",
    "Export failed": "导出失败",
    "The PDF export did not complete.": "PDF 导出未完成",
    "Exported %@ · %lld runs": "导出于 %1$@ · %2$lld 次清理",
    "Freed %@ in %lld paths": "释放 %1$@，共 %2$lld 个路径",
    "Moppet — Clean History Export": "Moppet — 清理历史导出",
    // Brain Growth (settings tab + learning table)
    "Brain Growth": "大脑成长",
    "Growth": "成长",
    "The pet can learn from your own sessions: what it did right, where it hesitated, what you refused. Everything stays on this Mac as plain text files.":
        "宠物可以从你自己的会话里学习：做对了什么、哪里犹豫过、你拒绝了什么。全部以纯文本文件保存在这台 Mac 上。",
    "Learn from my sessions": "从我的会话中学习",
    "Record how each turn ended and reflect on the bad ones. Costs a few thousand tokens a day at most; a hard daily budget applies.":
        "记录每一轮是怎么结束的，并对表现不佳的轮次做反思。每天最多消耗几千 tokens，且有硬性每日预算。",
    "Let it rewrite its own instructions": "允许它改写自己的指令",
    "Off by default. Changes are proposed only when idle, must pass validation and a shadow-replay comparison, and anything touching the always-on prompt waits for your approval here.":
        "默认关闭。只有在空闲时才会提出改动，且必须通过校验和影子重放对比；任何涉及常驻提示词的改动都要在这里等你批准。",
    "Metric": "指标",
    "Value": "数值",
    "Usage": "占用",
    "Always-on prompt": "常驻提示词",
    "Skills": "技能",
    "Memories": "记忆",
    "Lessons": "经验",
    "Spent today": "今日消耗",
    "Waiting for your approval": "等待你的批准",
    "What it has learned": "它学到了什么",
    "Harness version": "Harness 版本",
    "Roll back": "回滚",
    "Restore the version before the last change": "恢复到上一次改动之前的版本",
    "Discard": "丢弃",
    "Forget this lesson": "忘记这条经验",
    "files": "个文件",
    "Daily spend limit": "每日消耗上限",
    "Hard cap on what the growth loop may spend per day — it stops once the cap is reached.":
        "成长循环每天可消耗的硬性上限，达到上限后立即停止。",
    "Canary: v%lld (%@) is being watched — auto-rollback fires on 2 bad turns in a row or a 20%% regression":
        "金丝雀：v%lld（%@）正在被观察——连续 2 轮表现不佳或回退超过 20%%，将自动回滚",
    "Last 7 days: %lld turns, %lld needed a retry": "最近 7 天：%lld 轮，其中 %lld 轮需要重试",
    // Analyze — delete progress overlay
    "Deleting…": "正在删除…",
    "Those paths are protected — nothing was deleted.": "这些路径受保护，没有删除任何内容。",
    "Nothing was deleted — those paths are protected or in use.":
        "没有删除任何内容 —— 这些路径受保护或正在被占用。",
    "Some contents could not be deleted": "部分内容无法删除",
    // EvolutionHeartbeat（P3 定时自我进化）
    "Evolution sweep: distilled 1 new lesson": "进化巡检完成：沉淀 1 条新经验",
    // 任务收件箱（不静默丢任务）
    "Analyzing": "分析中",
    "%lld question(s) never finished": "%lld 个问题未完成",
    "Got it": "知道了",
    "Unfinished questions in this chat": "这个对话里有未完成的问题",
    "Last time %lld question(s) never finished — see the banner in chat.":
        "上次有 %lld 个问题没完成，打开对话查看横幅。",
    "Parallel tasks keep running and deliver their results to their original chat. Queued draft follow-ups are dropped (and logged in the task inbox).":
        "并行任务会继续运行并把结果投回原对话；排队的草稿追问会被丢弃（并记入任务收件箱）。",
    "(image message)": "（图片消息）",
    "Interrupted (app quit / relaunch)": "被中断（应用退出/重启）",
    "Dropped (session switched)": "已丢弃（切换了对话）",
    "Dropped (app quit)": "已丢弃（应用退出）",
    "Recalled by you": "你撤回的",
    "Cancelled (chat deleted)": "已取消（对话被删除）",
    "Cancelled (prerequisite stopped)": "已取消（前置任务被停止）",
    "Cancelled (app quit)": "已取消（应用退出）",
    "Cancelled by you": "你取消的",
    "Unfinished (%lld) — needs your decision:": "未完成（%lld）—— 需要你处理：",
    "tip: /tasks ack clears the reminders; retry from the chat banner":
        "提示：/tasks ack 清除提醒；可在对话横幅里一键重新提交。",
    "acknowledged %lld unfinished items": "已确认 %lld 个未完成项",
    "Not sent — dropped before delivery.": "未发送——投递前被丢弃。",
    "%1$@ · %2$lld universal binaries": "%1$@ · %2$lld 个通用二进制",
    "%lld analyzed paths": "已分析 %lld 个路径",
    "%lld tasks": "%lld 个任务",
    "AI": "AI",
    "AI Agent": "AI 智能体",
    "Applies immediately across the app.": "立即在整个应用中生效。",
    "Back": "返回",
    "Bundle delete failed — app data removed": "应用包删除失败——应用数据已移除",
    "Cancelled": "已取消",
    "Head pat": "摸摸头", "More": "更多", "Sound": "声音", "Chibi": "Q 版", "Wander": "闲逛",
    "That feels nice!": "好舒服，再摸摸嘛。",
    "Hi! Over here!": "嗨，我在这儿！",
    "Dance with me!": "一起跳支舞吧！",
    "Hi, I’m %@. Right-click to play!": "我是 %@，右键找我玩吧！",
    "This conversation is too long. Shorten the message or choose a model with more context.":
        "上下文太长了。请缩短消息，或换用上下文更长的模型。",
    "Chibi Mode: Off": "Q 版模式：关",
    "Chibi Mode: On": "Q 版模式：开",
    "Completed": "已完成",
    "Dance": "跳舞",
    "Deselect": "取消选择",
    "Failed": "失败",
    "Hi! I'm %@ ✨  Click to chat · double-click for the full window": "嗨！我是 %@ ✨ 单击聊天 · 双击打开完整窗口",
    "Hide Pet": "隐藏桌宠",
    "Homebrew": "Homebrew",
    "How many tasks can run at once. Extra tasks queue until a slot opens up.": "最多同时运行多少个任务；超出的任务会排队等待空闲。",
    "Maintenance tasks — admin tasks need administrator rights": "维护任务——管理员任务需要管理员权限",
    "Max parallel tasks": "最大并行任务数",
    "Moving to the Trash…": "正在移入废纸篓…",
    "Not installed": "未安装",
    "Open session": "打开会话",
    "Open the clean page and pick a scope to scan": "打开清理页并选择扫描范围",
    "Provider actions": "Provider 操作",
    "Purging…": "正在清理…",
    "Recall": "撤回",
    "Remove": "移除",
    "Retry": "重试",
    "Review all paths": "核对全部路径",
    "Select": "选择",
    "Sound: Off": "声音：关",
    "Sound: On": "声音：开",
    "Stretch": "伸懒腰",
    "Switch": "切换",
    "Switch chat?": "切换会话？",
    "Task": "任务",
    "Task finished without a text answer.": "任务已结束，但没有文字回复。",
    "Task was cancelled while queued (never started).": "任务在排队时被取消（从未开始）。",
    "Time Machine hourly backups holding purgeable disk space": "时间机器每小时备份占用的可清除磁盘空间",
    "Toggle selection": "切换选择",
    "Wander: Off": "闲逛：关",
    "Wander: On": "闲逛：开",
    "Wave": "挥手",
    "Work": "Work",
    "no parallel tasks": "没有并行任务",
    "parallel task status": "并行任务状态",
    "person lane: %lld queued": "个人通道：%lld 个排队",
    "…and %lld more": "…还有 %lld 个",
    "Restart Finder": "重新启动访达",
    "Clears Finder cache & fixes UI glitches": "清除访达缓存并修复界面异常",
    "Restart Dock": "重新启动程序坞",
    "Refreshes Dock cache": "刷新程序坞缓存",
    "Flush DNS Cache": "刷新 DNS 缓存",
    "dscacheutil + killall -HUP mDNSResponder": "dscacheutil + killall -HUP mDNSResponder",
    "Rebuild Spotlight Index": "重建聚焦索引",
    "Reindexes the boot volume": "重新索引启动卷",
    "Purge Disk Cache": "清理磁盘缓存",
    "Asks the kernel to drop clean pages (sudo purge)": "请求内核释放干净内存页（sudo purge）",
    "Disable .DS_Store on Network Volumes": "在网络卷上禁用 .DS_Store",
    "defaults write DesktopServices": "defaults write DesktopServices",
    "Remove Stale Saved State (30d+)": "移除过期的应用恢复状态（30 天以上）",
    "Deletes app resume state older than 30 days": "删除 30 天以上的应用恢复状态",
    "Health Report": "健康报告",
    "Disk + memory + uptime summary": "磁盘、内存与运行时长摘要",
    "Finder": "访达",
    "Spotlight": "聚焦",
    "Diagnostics": "诊断",
    // MARK: one-time administrator helper (Settings → Data & Safety)
    "Administrator Authorization": "管理员授权",
    "Authorized": "已授权",
    "Not authorized": "未授权",
    "Needs repair": "需要修复",
    "Authorize Once…": "一次性授权…",
    "Reinstall…": "重新安装…",
    "Re-check": "重新检查",
    "Revoke": "撤销授权",
    "Install a one-time, limited helper so Flush DNS, purge, Spotlight reindex, network fixes, startup items and system-leftover removal stop asking for your administrator password.":
        "安装一个一次性的受限助手，让刷新 DNS、清理磁盘缓存、重建聚焦索引、网络修复、启动项和系统残留删除不再反复询问管理员密码。",
    "The helper accepts only Moppet's fixed maintenance commands — it is not a general root shell. You can revoke it at any time.":
        "助手只接受 Moppet 固定的维护命令，不是通用 root shell；你可以随时撤销。",
    "It installs /Library/PrivilegedHelperTools/moppet-admin and one user-specific rule in /etc/sudoers.d/moppet-admin.":
        "会安装 /Library/PrivilegedHelperTools/moppet-admin，并写入仅限当前用户的 /etc/sudoers.d/moppet-admin 规则。",
    "Covers: Flush DNS · Purge · Spotlight · Network fixes · Global startup items · System leftovers":
        "覆盖：刷新 DNS · 清理磁盘缓存 · 聚焦索引 · 网络修复 · 全局启动项 · 系统残留",
    "The first authorization shows the macOS administrator password dialog once.":
        "首次授权只会弹出一次 macOS 管理员密码框。",
    "The helper files exist but the sudo rule is not working. Reinstall to repair it, or revoke to clean up.":
        "助手文件还在，但 sudo 规则未生效。可重新安装修复，或撤销以清理。",
    "Helper installed. Admin tasks will run without a prompt.":
        "助手已安装，管理员操作不再询问密码。",
    "The helper was written but the sudo rule did not verify. Try Reinstall, or check /etc/sudoers.d/moppet-admin.":
        "助手已写入，但 sudo 规则校验未通过。请尝试重新安装，或检查 /etc/sudoers.d/moppet-admin。",
    "Helper removed. Admin tasks will ask for your password again.":
        "助手已移除，管理员操作会重新询问密码。",
    "Administrator authorization was not granted — the task will ask for your password.":
        "未获得管理员授权——该操作会改为询问你的密码。",
    "The helper is not installed or was modified. Use Authorize Once in Data & Safety.":
        "助手未安装或被修改。请在「数据与安全」中使用「一次性授权」。",
    "Authorization cancelled.": "已取消授权。",
    "Could not install the helper: %@": "无法安装助手：%@",
    "Could not remove the helper: %@": "无法移除助手：%@",
    // Brain: MCP tool hint appended to the Chat developer channel.
    "Connected MCP tools (call names are mcp__<server>__<tool>; call them directly):":
        "已连接的 MCP 工具（工具名即 mcp__<服务器>__<工具名>，可直接调用）：",
    "When the user names an MCP service, data source or database, call these tools — do not guess with the shell or hunt for local processes.":
        "用户点名某个 MCP 服务、数据源或数据库时，直接调用这些工具；不要改用 shell 去猜本地进程或文件路径。",
]
