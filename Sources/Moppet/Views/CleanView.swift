import SwiftUI

/// Cleanup-page-only copy for rule-library strings and controls that have not
/// yet been added to the app-wide catalog. Existing catalog translations win.
private enum CleanViewCopy {
    private static let chinese: [String: String] = [
        "Choose scope": "选择范围", "Scan & review": "扫描与复查",
        "Confirm clean": "确认清理", "Results": "处理结果",
        "Scan scope": "扫描范围", "This scan checks": "本次扫描检查",
        "No categories selected": "尚未选择扫描类别",
        "Search items or paths": "搜索项目或路径", "All categories": "全部类别",
        "Sort by size": "按体积排序", "Sort by name": "按名称排序",
        "Largest first": "体积从大到小", "Name A to Z": "名称排序",
        "Showing %lld of %lld items": "显示 %1$lld/%2$lld 项",
        "Selected paths": "已选路径", "Selected size": "已选体积",
        "Permanent removal": "永久删除", "Move to Trash": "移入废纸篓",
        "Scanned categories · rules": "已扫描类别 · 规则",
        "%lld categories · %lld rules": "%1$lld 个类别 · %2$lld 条规则",
        "%lld selected · %@": "已选 %lld 项 · %@",
        "Clean %lld · %@": "清理 %lld 项 · %@",
        "No matching results": "没有匹配结果",
        "Try another search or category, or clear the filters.": "请更换搜索词或类别，也可以清除筛选条件。",
        "Clear search and filters": "清除搜索与筛选",
        "%lld selected paths are hidden by the current filters.": "当前筛选条件隐藏了 %lld 个已选路径。",
        "Scanned scope": "已扫描范围", "No locations selected": "未选择位置",
        "Scanning %@…": "正在扫描 %@…", "Scanned %@ · %lld paths": "已扫描 %@ · %lld 个路径",
        "%lld of %lld locations": "%1$lld/%2$lld 个位置",
        "%lld paths · %@": "%lld 个路径 · %@",
        "%lld processed · %lld failed": "已处理 %1$lld 项 · %2$lld 项失败",
        "%lld of %lld paths": "%1$lld/%2$lld 个路径",
        "%1$@ (%2$lld/%3$lld)": "%1$@（%2$lld/%3$lld）",
        "%1$lld of %2$lld rules selected": "已选 %1$lld/%2$lld 条规则",
        "%1$lld of %2$lld categories selected": "已选 %1$lld/%2$lld 个类别",
        "Sort findings": "排序方式",
        "Path name": "路径名称", "Select all %lld matching paths": "选择全部 %lld 个匹配路径",
        "Keep all %lld matching paths": "全部保留 %lld 个匹配路径",
        "No findings match these filters": "没有符合筛选条件的结果",
        "Adjust the search or category. Existing selections stay unchanged.": "请调整搜索词或类别；当前选择保持不变。",
        "Clear filters": "清除筛选", "Scope": "范围", "Scanned": "已扫描",
        "Path": "路径", "Size": "体积", "Count": "数量",
        "Permanently remove": "永久删除", "Move to Trash · %@": "移入废纸篓 · %@",
        "Review all paths": "核对全部路径", "Search filters do not change your selection.": "搜索和筛选不会改变已选内容。",
        "Moved to Trash · %@ recoverable": "已移入废纸篓 · %@ 可恢复",
        "Permanently removed · %@ freed": "已永久删除 · 释放 %@",
        "%lld items succeeded · %lld failed": "%1$lld 项成功 · %2$lld 项失败",
        "No items were cleaned": "没有项目完成清理",
        "Some items could not be cleaned": "部分项目未能清理",
        "All selected paths were processed": "已处理全部已选路径",
        "Retry means a fresh scan and a new confirmation.": "重试会重新扫描并再次显示确认清单。",
        "Rescan remaining paths": "重新扫描剩余路径", "Return to scope": "返回范围选择",
        "Actual space freed: %@": "实际释放空间：%@",
        "One or more outcomes are incomplete.": "仍有部分项目未完成。",
        "This item was selected, but no scanned paths currently match.": "已选中此类别，但当前扫描未发现匹配路径。",
        "Search names or paths": "搜索名称或路径",
        "Permanently remove · %@": "永久删除 · %@",
        "Remove %lld items (%@)?": "移除 %1$lld 项（%2$@）？",
        "%lld of %lld categories selected": "已选 %1$lld/%2$lld 个类别",
        "%lld of %lld rules selected": "已选 %1$lld/%2$lld 条规则",
        "System & User": "系统与用户", "User Caches": "用户缓存",
        "User Logs": "用户日志", "Developer": "开发",
        "Xcode DerivedData": "Xcode 构建缓存", "iOS Device Support": "iOS 设备支持",
        "Xcode Archives": "Xcode 归档", "Simulator Caches": "模拟器缓存",
        "npm Cache": "npm 缓存", "pnpm Store": "pnpm 存储",
        "Yarn Cache": "Yarn 缓存", "Gradle Cache": "Gradle 缓存",
        "Cargo Registry Cache": "Cargo 注册缓存", "pip Cache": "pip 缓存",
        "uv Cache": "uv 缓存", "Go Build Cache": "Go 构建缓存",
        "Homebrew Cache": "Homebrew 缓存", "Browsers": "浏览器",
        "Safari Cache": "Safari 缓存", "Chrome Cache": "Chrome 缓存",
        "Edge Cache": "Edge 缓存", "Brave Cache": "Brave 缓存",
        "Arc Cache": "Arc 缓存", "Installers": "安装包",
        "DMG Images": "DMG 映像", "Packages": "安装包", "ISO Images": "ISO 映像",
        "User caches, logs and the Trash": "用户缓存、日志与废纸篓",
        "Build artifacts, toolchains and package caches": "构建产物、工具链与软件包缓存",
        "Cache subtrees only — history, cookies and profiles stay": "仅扫描缓存目录——保留历史记录、Cookie 与个人资料",
        "Leftover disk images & packages in Downloads": "下载目录中的遗留磁盘映像与安装包",
        "Regenerable app caches in ~/Library/Caches": "~/Library/Caches 中可重新生成的应用缓存",
        "Rotated logs in ~/Library/Logs": "~/Library/Logs 中轮换保存的日志",
        "Everything currently in the Trash": "当前废纸篓中的所有内容",
        "Build products & index — rebuilt on next build": "构建产物与索引——下次构建时重新生成",
        "Symbol files for devices you no longer connect": "不再连接的设备所用符号文件",
        "Archived builds (.xcarchive)": "归档构建（.xcarchive）",
        "CoreSimulator caches (simulators themselves untouched)": "CoreSimulator 缓存（不触碰模拟器本身）",
        "~/.npm download cache": "~/.npm 下载缓存",
        "Content-addressable store (~/Library/pnpm/store)": "内容寻址存储（~/Library/pnpm/store）",
        "Yarn package cache": "Yarn 软件包缓存",
        "~/.gradle/caches artifacts & transforms": "~/.gradle/caches 中的产物与转换缓存",
        "Downloaded .crate archives only": "仅已下载的 .crate 归档",
        "Pip wheel cache": "Pip wheel 缓存", "Astral uv wheel cache": "Astral uv wheel 缓存",
        "Compiled package cache (go clean -cache equivalent)": "已编译软件包缓存（相当于 go clean -cache）",
        "Downloaded bottles & source tarballs": "已下载的二进制包与源码压缩包",
        "com.apple.Safari caches (no history/cookies)": "com.apple.Safari 缓存（不含历史记录或 Cookie）",
        "Google Chrome caches": "Google Chrome 缓存", "Microsoft Edge caches": "Microsoft Edge 缓存",
        "Brave caches": "Brave 缓存", "Arc caches": "Arc 缓存",
        "~/**/*.dmg (whole home, protected dirs skipped)": "~/**/*.dmg（扫描主目录并跳过受保护目录）",
        "~/**/*.pkg (whole home, protected dirs skipped)": "~/**/*.pkg（扫描主目录并跳过受保护目录）",
        "~/**/*.iso (whole home, protected dirs skipped)": "~/**/*.iso（扫描主目录并跳过受保护目录）",
        "PERMANENTLY empties the Trash — anything you parked there \"just in case\" is unrecoverable.": "永久清空废纸篓——其中内容无法恢复。",
        "Moved to Trash — recover it if you still ship these builds.": "移入废纸篓；如果仍需发布这些构建，请先恢复。",
        "Projects will re-download dependencies on next install.": "项目下次安装时将重新下载依赖。",
        "Deep-scans the whole home folder — the first scan may take a while.": "深度扫描整个主目录——首次扫描可能需要一些时间。"
    ]

    static func text(_ key: String) -> String {
        let catalogValue = L(key)
        guard catalogValue == key, L10n.locale.identifier.hasPrefix("zh") else {
            return catalogValue
        }
        return chinese[key] ?? key
    }
}

/// One-shot hand-off from the dashboard: "Scan for cleanable items" navigates
/// to Clean and asks it to start the read-only scan immediately. A persisted
/// flag survives the route swap (the view is rebuilt after navigation).
enum CleanLaunch {
    private static let key = "clean.autoScan"

    static func requestScan() {
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Returns true at most once per request.
    static func consumeScanRequest() -> Bool {
        guard UserDefaults.standard.bool(forKey: key) else { return false }
        UserDefaults.standard.set(false, forKey: key)
        return true
    }
}

/// The clean flow — mole's dry-run-first contract rendered as a native UI:
/// choose sections → scan (preview) → review findings → confirm → clean.
struct CleanView: View {
    var onClose: (() -> Void)?
    private let isDebugFixture: Bool

    @State private var viewModel: CleanViewModel
    @State private var showConfirmation = false
    @State private var showConfirmationReview = false
    @State private var confirmationFindings: [Finding] = []
    /// The frozen set handed to the executor. Filter/selection changes after
    /// the confirmation dialog cannot widen what actually gets cleaned.
    @State private var confirmedFindings: [Finding] = []
    @State private var pendingCleanFindings: [Finding] = []
    @State private var browserQuitFailed = false
    @State private var reviewQuery = ""
    @State private var reviewSectionFilter = "all"
    @State private var reviewSort: ReviewSort = .size
    /// Review-tree cap: findings beyond the first 30 per item are hidden
    /// until expanded — but they stay SELECTED, so the cap must be visibly
    /// disclosed (see the "show N more" row), never silent.
    @State private var expandedItems: Set<String> = []
    /// Per-item "findings visible" (the row disclosure). Kept separate from
    /// `expandedItems`, which lifts the 30-path cap once the row is open.
    @State private var openItems: Set<String> = []
    @State private var browsersToQuit: [BrowserProcesses.Browser] = []
    @State private var showBrowserPrompt = false

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.isDebugFixture = false
        _viewModel = State(initialValue: CleanViewModel())
    }

    private init(debugFixture: Bool) {
        self.onClose = nil
        self.isDebugFixture = debugFixture
        _viewModel = State(initialValue: Self.makeDebugFixtureViewModel())
    }

    #if DEBUG
    /// Deterministic review-stage render fixture. It uses synthetic paths and
    /// never consumes the dashboard's pending scan request or touches disk.
    static func debugFixture() -> CleanView {
        CleanView(debugFixture: true)
    }
    #endif

    private static func makeDebugFixtureViewModel() -> CleanViewModel {
        let model = CleanViewModel()
        let section = CleanSection(
            id: "debug-clean-review",
            title: "System & User",
            subtitle: "Synthetic review preview — no disk scan",
            icon: "paintbrush",
            items: [
                CleanItem(id: "debug-clean-cache", name: "Example app cache",
                          detail: "Synthetic fixture path · not a real file",
                          pattern: "/Example/Cache/*", mode: .permanent),
                CleanItem(id: "debug-clean-installer", name: "Example installer",
                          detail: "Synthetic fixture path · not a real file",
                          pattern: "/Example/Downloads/*", mode: .trash)
            ])
        let state = CleanViewModel.SectionState(section: section)
        for (index, itemState) in state.items.enumerated() {
            itemState.result = ItemScanResult(item: itemState.item, findings: [
                Finding(id: "debug-clean-finding-\(index)",
                        url: URL(fileURLWithPath: index == 0
                            ? "/Example/Library/Caches/app/cache.bin"
                            : "/Example/Downloads/installer.dmg"),
                        bytes: index == 0 ? 1_250_000 : 8_400_000,
                        fileCount: index == 0 ? 12 : 1,
                        itemID: itemState.id)
            ])
        }
        model.sections = [state]
        model.phase = .review
        return model
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: title, subtitle: subtitle, onBack: onClose)
            Divider().overlay(Airi.neutral200.opacity(0.5))
            workflowStrip
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Phase swaps cross-fade instead of hard-cutting. Cheap:
                // the heavy review tree is only built in its own phase.
                .airiAnimation(Airi.entranceCurve, value: viewModel.phase)
        }
        .background(Airi.pageBackground.opacity(0.001))
        .confirmationDialog(
            Text(String(format: CleanViewCopy.text("Remove %lld items (%@)?"),
                        confirmationFindings.count,
                        confirmationFindings.reduce(Int64(0)) { $0 + $1.bytes }.bytesFormatted)),
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button(L("Review all paths")) {
                showConfirmationReview = true
            }
            .disabled(confirmationFindings.isEmpty)
            Button(L("Clean"), role: .destructive) {
                beginConfirmedClean(confirmationFindings)
            }
            .disabled(confirmationFindings.isEmpty)
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(selectionSummary(for: confirmationFindings) + "\n" + trashNotice(for: confirmationFindings))
        }
        .sheet(isPresented: $showConfirmationReview) {
            confirmationReviewSheet
        }

        .alert(
            Text(String(format: L("Quit %@ first?"),
                        browsersToQuit.map(\.name).joined(separator: ", "))),
            isPresented: $showBrowserPrompt
        ) {
            Button(L("Quit & Clean"), role: .destructive) {
                let browsers = browsersToQuit
                let frozen = confirmedFindings
                Task {
                    await BrowserProcesses.quit(browsers)
                    await viewModel.clean(findings: frozen)
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Browser caches can only be cleared while the browser is closed — a running browser keeps rewriting them. Unsaved tabs/forms may be lost (most browsers restore tabs on relaunch)."))
        }
        .onAppear {
            // Offscreen probe hook (`--probe-clean-render … expanded`): opens
            // the first section so the expanded row body is inspectable.
            if Self.debugExpandFirstSection, let first = viewModel.sections.first {
                first.expanded = true
            }
            // Dashboard CTA: start the same scan the page's Scan button runs,
            // but only when there is a selection to measure.
            guard !isDebugFixture,
                  CleanLaunch.consumeScanRequest(),
                  !viewModel.selectedItems.isEmpty else { return }
            viewModel.startScan()
        }
        .onChange(of: viewModel.phase) { _, phase in
            if phase == .done { UXFeedback.success() }
        }
    }

    /// Resolve a finding's owning clean item — the deletion mode lives on
    /// the item (rule), not on the finding.
    private func cleanItem(for itemID: String) -> CleanItem? {
        for section in viewModel.sections {
            for state in section.items where state.id == itemID { return state.item }
        }
        return nil
    }

    /// Freeze the confirmed set, quit blocking browsers if any selected item
    /// needs one closed, then run. `CleanViewModel.clean(findings:)` executes
    /// exactly this snapshot — later UI state cannot widen the confirmed list.
    private func beginConfirmedClean(_ findings: [Finding]) {
        guard !findings.isEmpty else { return }
        confirmedFindings = findings
        let browsers = BrowserProcesses.running(for: Set(findings.map(\.itemID)))
        if browsers.isEmpty {
            Task { await viewModel.clean(findings: findings) }
        } else {
            browsersToQuit = browsers
            showBrowserPrompt = true
        }
    }

    /// Full-path review of the confirmed list before the destructive step.
    /// Every path scrolls; nothing is summarized away.
    private var confirmationReviewSheet: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Review all paths")).font(Airi.titleFont).foregroundStyle(Airi.neutral950)
                    Text(selectionSummary(for: confirmationFindings))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
                Spacer(minLength: 0)
                CircleIconButton(icon: "xmark", label: L("Close")) { showConfirmationReview = false }
            }
            .padding(Airi.space4)
            Divider().overlay(Airi.neutral200.opacity(0.5))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(confirmationFindings) { finding in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: cleanItem(for: finding.itemID)?.mode == .trash
                                    ? "trash" : "folder.badge.minus")
                                .font(Airi.footnoteFont)
                                .foregroundStyle(cleanItem(for: finding.itemID)?.mode == .trash
                                        ? Airi.warning : Airi.neutral500)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(finding.url.path)
                                    .font(Airi.monoCaption2Font)
                                    .foregroundStyle(Airi.neutral800)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Text(finding.bytes.bytesFormatted)
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(Airi.neutral500)
                                    .monospacedDigit()
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                        Divider().overlay(Airi.hairline)
                    }
                }
                .padding(.horizontal, Airi.space4)
                .padding(.vertical, Airi.space2)
            }
            Divider().overlay(Airi.neutral200.opacity(0.5))
            HStack(spacing: Airi.space2) {
                Text(trashNotice(for: confirmationFindings))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AiriButton(title: L("Cancel")) { showConfirmationReview = false }
                AiriButton(title: L("Clean"), icon: "trash", variant: .destructive) {
                    showConfirmationReview = false
                    beginConfirmedClean(confirmationFindings)
                }
                .disabled(confirmationFindings.isEmpty)
            }
            .padding(Airi.space3)
        }
        .frame(width: 640, height: 520)
        .background(Airi.pageBackground)
    }

    private var title: String {
        switch viewModel.phase {
        case .configure, .scanning: L("Cache Clean")
        case .review: L("Review")
        case .cleaning: L("Cleaning")
        case .done: L("Done")
        }
    }

    private var subtitle: String {
        switch viewModel.phase {
        case .configure: L("Pick what to look for — nothing is deleted before you confirm")
        case .scanning: L("Measuring candidates — read-only pass")
        case .review: L("Deselect anything you want to keep, then clean")
        case .cleaning: L("Removing selected items")
        case .done: L("Summary of this run")
        }
    }

    private var workflowStrip: some View {
        let step = workflowStep
        return HStack(spacing: 8) {
            ForEach(Array(workflowLabels.enumerated()), id: \.offset) { index, label in
                HStack(spacing: 6) {
                    Image(systemName: index < step ? "checkmark.circle.fill" : "\(index + 1).circle")
                        .font(Airi.bodyFont.weight(.medium))
                    Text(label)
                        .font(Airi.caption2Font.weight(index == step ? .semibold : .regular))
                        .lineLimit(1)
                }
                .foregroundStyle(index == step ? Airi.primary : index < step ? Airi.successStrong : Airi.neutral500)
                .accessibilityAddTraits(index == step ? .isSelected : [])
                if index < workflowLabels.count - 1 {
                    Rectangle().fill(Airi.neutral200).frame(height: 1).frame(maxWidth: 22)
                }
            }
            Spacer(minLength: 0)
            Text(workflowStatus)
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
                .lineLimit(1)
        }
        .padding(.horizontal, Airi.space4)
        .padding(.vertical, 9)
        .background(Airi.neutral100.opacity(0.42))
        .overlay(alignment: .bottom) { Rectangle().fill(Airi.hairline).frame(height: 1) }
    }

    private var workflowLabels: [String] {
        [CleanViewCopy.text("Choose scope"), CleanViewCopy.text("Scan & review"),
         CleanViewCopy.text("Confirm clean"), CleanViewCopy.text("Results")]
    }

    private var workflowStep: Int {
        switch viewModel.phase {
        case .configure, .scanning: 0
        case .review: 1
        case .cleaning: 2
        case .done: 3
        }
    }

    private var workflowStatus: String {
        switch viewModel.phase {
        case .configure:
            String(format: CleanViewCopy.text("%lld categories · %lld rules"),
                   viewModel.sections.filter { $0.items.contains(where: \.selected) }.count,
                   viewModel.selectedItems.count)
        case .scanning:
            String(format: CleanViewCopy.text("%lld of %lld locations"),
                   viewModel.completedItems, viewModel.totalItems)
        case .review:
            String(format: CleanViewCopy.text("%lld paths · %@"),
                   viewModel.reviewCount, viewModel.reviewBytes.bytesFormatted)
        case .cleaning:
            String(format: CleanViewCopy.text("%lld of %lld paths"),
                   viewModel.cleanProgressDone, viewModel.cleanProgressTotal)
        case .done:
            String(format: CleanViewCopy.text("%lld processed · %lld failed"),
                   viewModel.outcomes.count, viewModel.failureCount)
        }
    }

    /// Section names covered by the pending clean — the user-visible answer
    /// to "what exactly will this remove?".
    private enum ReviewSort: String {
        case size
        case name
    }

    private var selectedReviewSectionIDs: Set<String> {
        let selectedItemIDs = Set(viewModel.selectedFindings.map(\.itemID))
        return Set(viewModel.sections.compactMap { section in
            section.items.contains(where: { selectedItemIDs.contains($0.id) }) ? section.id : nil
        })
    }

    /// One row of the review list: a section plus the items/findings that
    /// survive the current query, section filter and sort.
    private struct ReviewSectionRows: Identifiable {
        let section: CleanViewModel.SectionState
        let items: [(item: CleanViewModel.ItemState, findings: [Finding])]
        var id: String { section.id }
    }

    /// The whole review presentation, built ONCE per body evaluation.
    ///
    /// PERF: this list can hold thousands of findings, and the surrounding
    /// pieces (`reviewToolbar`, `reviewFilterStatus`, `reviewBottomBar`) each
    /// read their own `visibleReview*` property. Every one of those properties
    /// re-ran the full filter + sort over every section, so a single pass over
    /// the page filtered and sorted the whole finding set about six times —
    /// and the search field triggers a pass per keystroke. Building it once
    /// and handing the result down keeps that at exactly one pass.
    private struct ReviewPresentation {
        let sections: [ReviewSectionRows]
        /// Findings currently on screen — what "select all/deselect all" acts on.
        let visibleFindingIDs: Set<String>
        var isEmpty: Bool { sections.isEmpty }
    }

    private func reviewPresentation() -> ReviewPresentation {
        let query = reviewQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [ReviewSectionRows] = []
        var visibleIDs: Set<String> = []
        for section in viewModel.reviewSections
        where reviewSectionFilter == "all" || section.id == reviewSectionFilter {
            let items = visibleReviewItems(in: section, query: query)
            guard !items.isEmpty else { continue }
            sections.append(ReviewSectionRows(section: section, items: items))
            for entry in items { visibleIDs.formUnion(entry.findings.map(\.id)) }
        }
        return ReviewPresentation(sections: sections, visibleFindingIDs: visibleIDs)
    }

    /// Per-section worker for `reviewPresentation()`. The trimmed query is
    /// passed in so it is not re-trimmed for every item.
    private func visibleReviewItems(in section: CleanViewModel.SectionState, query: String)
        -> [(item: CleanViewModel.ItemState, findings: [Finding])] {
        section.items.compactMap { itemState in
            guard itemState.selected, itemState.findingCount > 0 else { return nil }
            let allFindings = itemState.result?.findings ?? []
            let itemMatches = query.isEmpty
                || [itemState.item.name, itemState.item.detail, itemState.item.pattern]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            var findings = itemMatches || query.isEmpty
                ? allFindings
                : allFindings.filter {
                    $0.lastPathComponent.localizedCaseInsensitiveContains(query)
                        || $0.url.path.localizedCaseInsensitiveContains(query)
                }
            switch reviewSort {
            case .size:
                findings.sort { $0.bytes > $1.bytes }
            case .name:
                findings.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
            }
            return findings.isEmpty ? nil : (itemState, findings)
        }
    }

    private func hiddenSelectedFindingCount(visible: Set<String>) -> Int {
        viewModel.selectedFindings.filter { !visible.contains($0.id) }.count
    }

    /// Dialog/sheet summary for a CONFIRMED list — the distinct item names
    /// about to be acted on, not the whole rule library.
    private func selectionSummary(for findings: [Finding]) -> String {
        var seen: Set<String> = []
        let names = findings.compactMap { finding -> String? in
            guard let item = cleanItem(for: finding.itemID),
                  seen.insert(item.name).inserted else { return nil }
            return item.name
        }
        let scope = names.isEmpty
            ? viewModel.reviewSections.map(\.section.title).joined(separator: ", ")
            : names.joined(separator: ", ")
        return String(format: L("Cleaning scope: %@"), scope)
    }

    private func trashNotice(for findings: [Finding]) -> String {
        let hasTrashItem = findings.contains { cleanItem(for: $0.itemID)?.mode == .trash }
        return hasTrashItem
            ? L("Installers and archives go to the Trash (recoverable); caches and logs are removed permanently.")
            : L("Caches and logs are removed permanently. This cannot be undone.")
    }

    private var trashNotice: String { trashNotice(for: viewModel.selectedFindings) }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .configure: configurePhase
        case .scanning: scanningPhase
        case .review: reviewPhase
        case .cleaning: cleaningPhase
        case .done: donePhase
        }
    }

    // MARK: - Configure

    private var configurePhase: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Airi.space3) {
                    if !Permissions.hasFullDiskAccess {
                        fdaBanner
                    }
                    scopeSummaryCard
                    sectionGroupCard
                    // One quiet reassurance line under the list — it fills the
                    // dead space a short page always had and repeats the
                    // page's contract where the eye lands after scanning rows.
                    Text(L("Read-only scan — files are removed only after you confirm"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
                .pageColumn()
            }
            configureBar
        }
    }

    // MARK: Configure — coverage summary

    /// Coverage summary: the page's single focal point. Four identical slabs
    /// gave the eye nowhere to start and left the counts/checks stranded at
    /// the far right edge of a mostly empty row; a ring + rule count + the two
    /// bulk actions answers "what will Scan cover" before any scrolling.
    private var scopeSummaryCard: some View {
        let totalRules = viewModel.sections.reduce(0) { $0 + $1.items.count }
        let pickedRules = viewModel.selectedItems.count
        let pickedSections = viewModel.sections.filter { $0.items.contains(where: \.selected) }.count
        let fraction = totalRules > 0 ? Double(pickedRules) / Double(totalRules) : 0
        return SettingsCard(padding: 14) {
            HStack(spacing: Airi.space3) {
                ProgressRing(progress: fraction,
                             lineWidth: 4,
                             showValue: true,
                             valueText: "\(Int((fraction * 100).rounded()))%",
                             valueFontSize: 10)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(CleanViewCopy.text("Scan scope"))
                        .font(Airi.caption2Font.weight(.medium))
                        .foregroundStyle(Airi.neutral500)
                    Text(String(format: CleanViewCopy.text("%lld of %lld rules selected"),
                                pickedRules, totalRules))
                        .font(Airi.emphasisFont)
                        .foregroundStyle(Airi.neutral950)
                        .monospacedDigit()
                    Text(String(format: CleanViewCopy.text("%lld of %lld categories selected"),
                                pickedSections, viewModel.sections.count))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .monospacedDigit()
                }
                Spacer(minLength: Airi.space2)
                VStack(alignment: .trailing, spacing: 5) {
                    bulkChip(L("Select all"), tint: Airi.primary) { viewModel.selectAll() }
                    bulkChip(L("Deselect all"), tint: Airi.neutral500) { viewModel.deselectAll() }
                }
            }
            if pickedRules > 0 {
                Divider().overlay(Airi.hairline)
                VStack(alignment: .leading, spacing: 6) {
                    Text(CleanViewCopy.text("This scan checks"))
                        .font(Airi.caption2Font.weight(.medium))
                        .foregroundStyle(Airi.neutral500)
                    ForEach(viewModel.sections.filter { $0.items.contains(where: \.selected) }) { section in
                        let selected = section.items.filter(\.selected)
                        Text("\(CleanViewCopy.text(section.section.title)) · " +
                             selected.map { CleanViewCopy.text($0.item.name) }.joined(separator: ", "))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral700)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Divider().overlay(Airi.hairline)
                Label(CleanViewCopy.text("No categories selected"), systemImage: "minus.circle")
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
            }
        }
    }

    private func bulkChip(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Airi.captionFont.weight(.medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Airi.neutral100.opacity(0.9)))
                .overlay(Capsule().strokeBorder(Airi.neutral200.opacity(0.8), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }

    // MARK: Configure — grouped section list

    /// All sections in ONE grouped card with hairline seams (System Settings
    /// style). Separate cards read as four unrelated slabs, each with a wide
    /// empty middle; a single list makes the group a unit and lets the row
    /// controls sit right after the copy instead of at the window edge.
    private var sectionGroupCard: some View {
        GroupedCard {
            ForEach(Array(viewModel.sections.enumerated()), id: \.element.id) { index, section in
                if index > 0 { GroupedDivider() }
                sectionRow(section)
            }
        }
    }

    /// One section row: icon chip · title/subtitle · count pill · tri-state
    /// check · disclosure. Order runs left→right from "what is this" to "is it
    /// in scope" to "open it" — the old chevron-then-count-then-check order
    /// read backwards and floated the chevron in empty space.
    private func sectionRow(_ section: CleanViewModel.SectionState) -> some View {
        let ticked = section.items.filter(\.selected).count
        let total = section.items.count
        return VStack(spacing: 0) {
            HStack(spacing: Airi.space2) {
                Button {
                    withAnimation(Airi.controlAnimation) { section.expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.section.icon)
                            .font(Airi.bodyFont.weight(.medium))
                            .foregroundStyle(Airi.primary)
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Airi.primary.opacity(0.12))
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(CleanViewCopy.text(section.section.title))
                                .font(Airi.cardTitleFont)
                                .foregroundStyle(Airi.neutral950)
                                .lineLimit(1)
                            Text(CleanViewCopy.text(section.section.subtitle))
                                .font(Airi.captionFont)
                                .foregroundStyle(Airi.neutral500)
                                .lineLimit(2)
                                .truncationMode(.tail)
                        }
                        // Take the row's leftover width here so the count pill,
                        // tri-state check and disclosure keep their space.
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text("\(ticked)/\(total)")
                    .font(Airi.caption2Font.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(ticked == 0 ? Airi.neutral500 : Airi.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Airi.neutral100.opacity(0.9)))
                    .overlay(Capsule().strokeBorder(Airi.neutral200.opacity(0.7), lineWidth: 1))

                SectionTriState(section: section) { section.selected = $0 }

                Button {
                    withAnimation(Airi.controlAnimation) { section.expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(Airi.neutral400)
                        // Rotate instead of swapping up/down — the glyph swap
                        // was abrupt; rotation animates with the same spring.
                        .rotationEffect(.degrees(section.expanded ? 180 : 0))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(section.expanded ? L("Collapse") : L("Expand")))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            if section.expanded {
                VStack(spacing: 2) {
                    ForEach(section.items) { itemState in
                        itemRow(itemState)
                    }
                }
                .padding(8)
                // Inset panel: the expanded rules read as a sub-list of THIS
                // section instead of floating loose between two hairlines.
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Airi.neutral50.opacity(0.35))
                )
                .padding(.leading, 52)
                .padding(.trailing, 14)
                .padding(.bottom, 12)
                // Fade only. The card clips its rows (Components.GroupedCard),
                // so the panel is revealed by the card's own height animation;
                // the extra `.scale(anchor: .top)` fought that clip and made the
                // panel look like it slid out ahead of the card.
                .transition(.opacity)
            }
        }
    }

    /// One rule inside an expanded section. A checkbox, not a switch: this is
    /// a multi-select list (switches read as settings that apply immediately),
    /// and it matches the review page's per-path checkboxes.
    private func itemRow(_ itemState: CleanViewModel.ItemState) -> some View {
        HStack(spacing: Airi.space2) {
            Toggle("", isOn: Binding(
                get: { itemState.selected },
                set: { itemState.selected = $0 }
            ))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(CleanViewCopy.text(itemState.item.name))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral900)
                    .lineLimit(1)
                Text(CleanViewCopy.text(itemState.item.detail))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            Spacer(minLength: Airi.space2)
            if let warning = itemState.item.warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.warning)
                    .help(warning)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        // Out-of-scope rules recede instead of looking equally armed — but
        // stay legible: below ~0.7 the 10pt detail line disappears entirely.
        .opacity(itemState.selected ? 1 : 0.7)
        .airiAnimation(Airi.hoverAnimation, value: itemState.selected)
    }

    // MARK: Configure — action bar

    private var configureBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: Airi.space2) {
                Image(systemName: "scope")
                    .font(Airi.bodyFont.weight(.medium))
                    .foregroundStyle(Airi.neutral500)
                Text(String(format: CleanViewCopy.text("%lld categories · %lld rules"),
                            viewModel.sections.filter { $0.items.contains(where: \.selected) }.count,
                            viewModel.selectedItems.count))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral700)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 0)
                AiriButton(title: scanButtonTitle, icon: "magnifyingglass") {
                    viewModel.startScan()
                }
                .disabled(viewModel.selectedItems.isEmpty)
            }
            if viewModel.selectedItems.isEmpty {
                Text(CleanViewCopy.text("No categories selected"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.sections.filter { $0.items.contains(where: \.selected) }) { section in
                            HStack(spacing: 4) {
                                Image(systemName: section.section.icon)
                                    .font(Airi.caption2Font.weight(.medium))
                                Text(String(format: CleanViewCopy.text("%1$@ (%2$lld/%3$lld)"),
                                            CleanViewCopy.text(section.section.title),
                                            section.items.filter(\.selected).count,
                                            section.items.count))
                                    .font(Airi.caption2Font)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Airi.neutral700)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Airi.neutral100.opacity(0.8)))
                            .overlay(Capsule().strokeBorder(Airi.neutral200.opacity(0.7), lineWidth: 1))
                        }
                    }
                }
                .accessibilityLabel(CleanViewCopy.text("This scan checks"))
            }
        }
        .padding(.horizontal, Airi.space4)
        .padding(.vertical, 10)
        // Attached header chrome, not a floating control: the configure bar is
        // pinned above the list with a flat canvas behind it, so glass here has
        // nothing to refract and would only read as a tint. Material is the
        // honest choice.
        .background { Rectangle().fill(.ultraThinMaterial) }
        .overlay(alignment: .top) { Rectangle().fill(Airi.hairline).frame(height: 1) }
    }

    private var scanButtonTitle: String {
        let count = viewModel.selectedItems.count
        return count == 0 ? L("Scan") : String(format: L("Scan %lld rules"), count)
    }

    /// Full Disk Access guidance (gap-analysis P0): without FDA the TCC-
    /// protected trees are invisible, so scans "look empty" and users read
    /// the app as broken. One card at the top, one click into Settings.
    private var fdaBanner: some View {
        SettingsCard(padding: Airi.space3) {
            HStack(spacing: Airi.space3) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 18))
                    .foregroundStyle(Airi.warning)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: Airi.radiusControl).fill(Airi.neutral100))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Full Disk Access is off"))
                        .font(Airi.cardTitleFont)
                        .foregroundStyle(Airi.neutral950)
                    Text(L("Some locations (Mail, Messages, Safari data) can't be scanned without it — the scan may look emptier than reality."))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
                Spacer()
                AiriButton(title: L("Open Settings"), icon: "arrow.up.right.square") {
                    Task { @MainActor in Permissions.openFullDiskAccessSettings() }
                }
            }
        }
    }

    /// macOS-style tristate master check for one section: filled check =
    /// every item ticked, filled minus = SOME ticked, empty square = none.
    /// Click: empty → select all; partial/full → clear. A plain Toggle cannot
    /// render the mixed state, which misread partially-ticked sections as off.
    private struct SectionTriState: View {
        let section: CleanViewModel.SectionState
        let onChange: (Bool) -> Void

        @State private var hovering = false

        private var ticked: Int { section.items.filter(\.selected).count }
        private var state: Int {   // 0 none · 1 partial · 2 all
            ticked == 0 ? 0 : (ticked == section.items.count ? 2 : 1)
        }

        var body: some View {
            Button {
                // Empty → select all; partial/full → clear (partial → clear is
                // the safe direction: don't WIDEN the deletion scope by one
                // stray click). The condition used to be `state != 0`, which
                // made empty AND full sections both no-ops — clicking the
                // checkbox appeared completely dead.
                onChange(state == 0)
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(state == 0 ? Airi.neutral500 : Airi.primary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(state == 0 ? Color.clear
                                  : hovering ? Airi.primary.opacity(0.22)
                                  : Airi.primary.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(state == 0 ? Airi.neutral400 : Color.clear,
                                          lineWidth: 1.5)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(sectionHint)
            .accessibilityLabel(Text(sectionHint))
        }

        private var symbol: String {
            switch state {
            case 2: "checkmark.square.fill"
            case 1: "minus.square.fill"
            default: "checkmark.square"
            }
        }

        private var sectionHint: String {
            switch state {
            case 2: L("All items selected — click to clear")
            case 1: L("Some items selected — click to clear the section")
            default: L("No items selected — click to select all")
            }
        }
    }

    // MARK: - Scanning

    private var scanningPhase: some View {
        VStack(spacing: Airi.space3) {
            Spacer()
            ProgressRing(
                progress: viewModel.totalItems > 0
                    ? Double(viewModel.completedItems) / Double(viewModel.totalItems) : 0,
                lineWidth: 10,
                showValue: true,
                valueText: "\(Int(Double(viewModel.completedItems) / Double(max(viewModel.totalItems, 1)) * 100))%"
            )
            .frame(width: 84, height: 84)
            Text(viewModel.progressMessage.isEmpty ? L("Scanning…") : viewModel.progressMessage)
                .font(.system(size: 14))
                .foregroundStyle(Airi.neutral700)
            HStack(spacing: 4) {
                TickingNumber(value: viewModel.completedItems)
                    .foregroundStyle(Airi.neutral900)
                Text("/ \(viewModel.totalItems) \(L("locations"))")
            }
            .font(Airi.captionFont)
            .foregroundStyle(Airi.neutral500)
            .airiAnimation(.spring(response: 0.4, dampingFraction: 0.9), value: viewModel.completedItems)
            AiriButton(title: L("Cancel"), icon: "xmark", variant: .secondary) {
                viewModel.cancelScan()
            }
            .padding(.top, Airi.space2)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Review

    private var reviewPhase: some View {
        let presentation = reviewPresentation()
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: Airi.space3) {
                    totalBanner
                    reviewToolbar(visibleFindingIDs: presentation.visibleFindingIDs)
                    if !reviewQuery.isEmpty || reviewSectionFilter != "all" {
                        reviewFilterStatus(visibleCount: presentation.visibleFindingIDs.count)
                    }
                    if presentation.isEmpty {
                        EmptyStateCard(
                            icon: "line.3.horizontal.decrease.circle",
                            title: CleanViewCopy.text("No findings match these filters"),
                            hint: CleanViewCopy.text("Adjust the search or category. Existing selections stay unchanged."),
                            actionTitle: CleanViewCopy.text("Clear filters")) {
                                clearReviewFilters()
                            }
                    } else {
                        ForEach(presentation.sections) { rows in
                            reviewSection(rows.section, items: rows.items)
                        }
                    }
                }
                .pageColumn()
            }
            reviewBottomBar(visibleFindingIDs: presentation.visibleFindingIDs)
        }
    }

    private func reviewToolbar(visibleFindingIDs: Set<String>) -> some View {
        // 类别下拉只列「仍有选中项」的类别——与上方 reviewPresentation 的
        // 过滤条件保持一致，免得选了某一类却一条也匹配不到。
        var sectionOptions: [AiriMenuOption<String>] = [
            AiriMenuOption(value: "all", label: CleanViewCopy.text("All categories"))
        ]
        sectionOptions += viewModel.reviewSections
            .filter { selectedReviewSectionIDs.contains($0.id) }
            .map { AiriMenuOption(value: $0.id,
                                 label: CleanViewCopy.text($0.section.title)) }
        let sortOptions: [AiriMenuOption<ReviewSort>] = [
            AiriMenuOption(value: .size, label: CleanViewCopy.text("Largest first")),
            AiriMenuOption(value: .name, label: CleanViewCopy.text("Path name"))
        ]
        let disabled = visibleFindingIDs.isEmpty
        return SettingsCard(padding: 12) {
            AiriSearchField(
                placeholder: CleanViewCopy.text("Search names or paths"),
                text: $reviewQuery,
                accessibilityLabel: CleanViewCopy.text("Search names or paths"))
            HStack(spacing: Airi.space2) {
                AiriMenuChip(icon: "line.3.horizontal.decrease",
                             options: sectionOptions,
                             selection: $reviewSectionFilter,
                             accessibilityTitle: CleanViewCopy.text("All categories"))
                AiriMenuChip(icon: "arrow.up.arrow.down",
                             options: sortOptions,
                             selection: $reviewSort,
                             accessibilityTitle: CleanViewCopy.text("Sort findings"))
                Spacer(minLength: Airi.space2)
                AiriButton(title: L("Select all"), icon: "checkmark.circle",
                           variant: .ghost, disabled: disabled) {
                    setVisibleFindingsSelected(true)
                }
                AiriButton(title: L("Deselect all"), icon: "circle",
                           variant: .ghost, disabled: disabled) {
                    setVisibleFindingsSelected(false)
                }
            }
        }
    }

    private func reviewFilterStatus(visibleCount: Int) -> some View {
        HStack(spacing: Airi.space2) {
            Image(systemName: "info.circle")
            Text(String(format: CleanViewCopy.text("Showing %lld of %lld items"),
                        visibleCount, viewModel.reviewCount))
                .monospacedDigit()
            Spacer(minLength: 0)
            Text(CleanViewCopy.text("Search filters do not change your selection."))
                .lineLimit(1)
        }
        .font(Airi.caption2Font)
        .foregroundStyle(Airi.neutral500)
        .padding(.horizontal, 4)
    }

    private func clearReviewFilters() {
        reviewQuery = ""
        reviewSectionFilter = "all"
    }

    private func setVisibleFindingsSelected(_ selected: Bool) {
        for rows in reviewPresentation().sections {
            for (itemState, findings) in rows.items {
                let visibleIDs = Set(findings.map(\.id))
                if selected {
                    itemState.excludedFindings.subtract(visibleIDs)
                } else {
                    itemState.excludedFindings.formUnion(visibleIDs)
                }
            }
        }
    }

    private func reviewBottomBar(visibleFindingIDs: Set<String>) -> some View {
        let findings = viewModel.selectedFindings
        let permanent = findings.filter { cleanItem(for: $0.itemID)?.mode == .permanent }
        let trash = findings.filter { cleanItem(for: $0.itemID)?.mode == .trash }
        let hiddenCount = hiddenSelectedFindingCount(visible: visibleFindingIDs)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: Airi.space3) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: CleanViewCopy.text("%lld selected · %@"),
                                findings.count, findings.reduce(Int64(0)) { $0 + $1.bytes }.bytesFormatted))
                        .font(Airi.emphasisFont)
                        .foregroundStyle(Airi.neutral950)
                        .monospacedDigit()
                    HStack(spacing: 10) {
                        if !permanent.isEmpty {
                            Text(String(format: CleanViewCopy.text("Permanently remove · %@"),
                                        permanent.reduce(Int64(0)) { $0 + $1.bytes }.bytesFormatted))
                                .foregroundStyle(Airi.danger)
                        }
                        if !trash.isEmpty {
                            Text(String(format: CleanViewCopy.text("Move to Trash · %@"),
                                        trash.reduce(Int64(0)) { $0 + $1.bytes }.bytesFormatted))
                                .foregroundStyle(Airi.neutral700)
                        }
                    }
                    .font(Airi.caption2Font)
                }
                Spacer(minLength: Airi.space2)
                AiriButton(title: String(format: CleanViewCopy.text("Clean %lld · %@"),
                                         findings.count,
                                         findings.reduce(Int64(0)) { $0 + $1.bytes }.bytesFormatted),
                           icon: "trash", variant: .destructive) {
                    confirmationFindings = findings
                    showConfirmation = true
                }
                .disabled(findings.isEmpty)
            }
            if hiddenCount > 0 {
                Label(String(format: CleanViewCopy.text("%lld selected paths are hidden by the current filters."),
                             hiddenCount),
                      systemImage: "line.3.horizontal.decrease.circle")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, Airi.space4)
        .padding(.vertical, 10)
        .airiFloatingGlassBar()
    }

    private var totalBanner: some View {
        SettingsCard(padding: Airi.space4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: L("%lld paths · %@"),
                                viewModel.reviewCount, viewModel.reviewBytes.bytesFormatted))
                        .font(Airi.titleFont)
                        .foregroundStyle(Airi.neutral950)
                    Text(trashNotice)
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
                Spacer()
                Image(systemName: "trash")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Airi.danger.opacity(0.7))
            }
        }
    }

    /// Review tree: OutlineGroup over item → findings, with per-finding
    /// checkboxes (unchecking keeps that path). `items` is the FILTERED pair
    /// list — the search/category filters change what the card lists without
    /// ever touching the underlying selection.
    private func reviewSection(_ section: CleanViewModel.SectionState,
                               items: [(item: CleanViewModel.ItemState, findings: [Finding])]) -> some View {
        let activePaths = items.reduce(0) { $0 + $1.findings.count }
        return SettingsCard {
            HStack(spacing: Airi.space3) {
                Image(systemName: section.section.icon)
                    .font(.system(size: 16, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Airi.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(section.section.title).font(Airi.cardTitleFont).foregroundStyle(Airi.neutral950)
                    // Counts must read off the listed findings — a partially-
                    // selected section would otherwise label its listed paths
                    // "0 paths" (looks broken, invites toggle-mashing).
                    Text(String(format: L("%@ across %lld paths"),
                                section.scannedBytes.bytesFormatted, activePaths))
                        .font(Airi.captionFont).foregroundStyle(Airi.neutral500)
                }
                Spacer()
                // No section-level toggle on the review page: switching a
                // section off here removed its card entirely (reviewSections
                // filters on `selected`) with no way to re-include short of
                // restarting the flow — a mis-tap silently shrank the clean.
            }

            ForEach(items, id: \.item.id) { pair in
                itemTree(pair.item, findingsOverride: pair.findings)
            }
        }
    }

    /// One item's review subtree. A big, fully-clickable header row toggles
    /// the findings; a full-width "Show all N paths" lifts the 30-path cap.
    /// Replaces the old OutlineGroup, where the parent could stay collapsed
    /// while a tiny 10pt "Show all" did nothing visible and was hard to hit.
    private func itemTree(_ itemState: CleanViewModel.ItemState,
                          findingsOverride: [Finding]? = nil) -> some View {
        let findings = findingsOverride ?? (itemState.result?.findings ?? [])
        let total = findings.count
        let cap = Self.findingCap
        let isOpen = openItems.contains(itemState.id)
        let showAll = expandedItems.contains(itemState.id)
        let visible = showAll ? findings : Array(findings.prefix(cap))
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(Airi.controlAnimation) {
                    if isOpen { openItems.remove(itemState.id) }
                    else { openItems.insert(itemState.id) }
                }
            } label: {
                HStack(spacing: Airi.space2) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(Airi.neutral500)
                        .frame(width: 14)
                    Image(systemName: itemState.item.mode == .trash ? "trash" : "folder")
                        .font(Airi.footnoteFont)
                        .foregroundStyle(Airi.primary.opacity(0.7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(itemState.item.name)
                            .font(Airi.bodyFont)
                            .foregroundStyle(Airi.neutral900)
                            .lineLimit(1)
                        Text(String(format: L("%1$@ · %2$lld of %3$lld paths"),
                                    itemState.activeBytes.bytesFormatted,
                                    itemState.activeFindings.count, total))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                    }
                    Spacer()
                    if itemState.item.warning != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.warning)
                            .help(itemState.item.warning ?? "")
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())   // whole row is the hit target
            }
            .buttonStyle(.plain)

            if isOpen {
                // Bulk include/exclude for THIS item's findings — the last
                // chance to decide exactly which paths get deleted.
                HStack(spacing: 12) {
                    Button(L("Select all")) {
                        withAnimation(Airi.controlAnimation) {
                            itemState.excludedFindings.removeAll()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.primary)
                    Button(L("Deselect all")) {
                        withAnimation(Airi.controlAnimation) {
                            itemState.excludedFindings = Set(findings.map(\.id))
                        }
                    }
                    .buttonStyle(.plain)
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                    Spacer()
                    Text("\(itemState.activeFindings.count)/\(total)")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                        .monospacedDigit()
                }
                .padding(.leading, 22)
                .padding(.vertical, 3)
                ForEach(visible) { finding in
                    findingRow(finding, itemState: itemState)
                }
                if total > cap {
                    Button {
                        withAnimation(Airi.controlAnimation) {
                            if showAll { expandedItems.remove(itemState.id) }
                            else { expandedItems.insert(itemState.id) }
                        }
                    } label: {
                        Label(showAll ? L("Show less") : String(format: L("Show all %lld paths"), total),
                              systemImage: showAll ? "chevron.up" : "chevron.down")
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.primary)
                            // Full-width, padded hit target (was a 10pt label).
                            .padding(.vertical, 7)
                            .padding(.leading, 22)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Review-tree page size (see `itemTree` for the disclosure row).
    static let findingCap = 30

    /// Offscreen render probe (`--probe-clean-render … expanded`): start with
    /// the first section open so the row-body layout can be inspected.
    static var debugExpandFirstSection = false

    /// One finding row: include/exclude checkbox + name + size.
    private func findingRow(_ finding: Finding, itemState: CleanViewModel.ItemState) -> some View {
        HStack(spacing: Airi.space2) {
            Toggle("", isOn: Binding(
                get: { !itemState.excludedFindings.contains(finding.id) },
                set: { include in
                    if include {
                        itemState.excludedFindings.remove(finding.id)
                    } else {
                        itemState.excludedFindings.insert(finding.id)
                    }
                }
            ))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .labelsHidden()
            Image(systemName: "doc")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral400)
            VStack(alignment: .leading, spacing: 1) {
                Text(finding.lastPathComponent)
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral900)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(String(format: L("%@ · %lld files"),
                            finding.bytes.bytesFormatted, finding.fileCount))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
            Spacer()
        }
        .padding(.leading, 22)
        .padding(.vertical, 1)
    }

    // MARK: - Cleaning

    private var cleaningPhase: some View {
        VStack(spacing: Airi.space3) {
            Spacer()
            ProgressRing(
                progress: Double(viewModel.cleanProgressDone) / Double(max(viewModel.cleanProgressTotal, 1)),
                lineWidth: 10,
                tint: Airi.danger,
                showValue: true,
                valueText: "\(Int(Double(viewModel.cleanProgressDone) / Double(max(viewModel.cleanProgressTotal, 1)) * 100))%"
            )
            .frame(width: 84, height: 84)
            HStack(spacing: 4) {
                TickingNumber(value: viewModel.cleanProgressDone)
                    .foregroundStyle(Airi.neutral900)
                Text("/ \(viewModel.cleanProgressTotal)")
            }
            .font(.system(size: 14))
            .foregroundStyle(Airi.neutral700)
            .airiAnimation(.spring(response: 0.4, dampingFraction: 0.9), value: viewModel.cleanProgressDone)
            Text(L("Trash-routed items are recoverable from the Trash"))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Done

    private var donePhase: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Airi.space3) {
                    SettingsCard(padding: Airi.space4) {
                        VStack(alignment: .leading, spacing: Airi.space2) {
                            HStack(spacing: Airi.space2) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Airi.success)
                                Text(String(format: L("Freed %@"), viewModel.freedBytes.bytesFormatted))
                                    .font(Airi.titleFont)
                                    .foregroundStyle(Airi.neutral950)
                            }
                            Text(String(format: L("%lld items processed · %lld failed"),
                                        viewModel.outcomes.count, viewModel.failureCount))
                                .font(Airi.captionFont)
                                .foregroundStyle(Airi.neutral500)
                            if viewModel.failureCount > 0 {
                                let failures = viewModel.outcomes.filter { !$0.success }.prefix(8)
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                                        FindingRow(name: (failure.path as NSString).lastPathComponent,
                                                   detail: failure.error ?? L("failed"))
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                    }
                    if let record = viewModel.lastRecord {
                        SettingsCard {
                            Text(String(format: L("Recorded to history — %lld audited paths"),
                                        record.itemCount))
                                .font(Airi.captionFont)
                                .foregroundStyle(Airi.neutral500)
                        }
                    }
                }
                .pageColumn()
            }
            // Rows scroll under the bar so the glass refracts real content;
            // `safeAreaInset` keeps the last row clear of it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar {
                    AiriButton(title: L("Back to start"), icon: "arrow.counterclockwise",
                               variant: .secondary) { viewModel.reset() }
                    AiriButton(title: L("Done"), icon: "checkmark") { onClose?() }
                }
            }
        }
    }

    // MARK: - Bottom bar

    private func bottomBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Airi.space2) {
            Spacer()
            content()
        }
        .padding(Airi.space4)
        // Floating, rounded, inset — the shape that lets glass read as glass.
        .airiFloatingGlassBar()
    }
}
