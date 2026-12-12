import SwiftUI
import MarkdownUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Transcript (real Brain engine, prototype styling)

extension AssistantView {

    var displayItems: [BrainResponseItem] { preview?.items ?? brain.displayItems() }
    var displayIsWorking: Bool { preview?.isWorking ?? brain.isRunning }
    var displayError: String? { preview.map(\.lastError) ?? brain.lastError }

    var transcript: some View {
        let history = AssistantHistoryProjection.chat(rows: displayRows)
        return AssistantHistoryScrollView(
            sessionID: store.currentSessionID ?? "chat-empty",
            coordinateSpace: "chat-transcript-scroll", bottomID: "brain-bottom",
            entries: history.entries, navigation: chatTranscriptNavigation
        ) { height in
            LazyVStack(spacing: 14) {
                if showsWelcome {
                    assistantWelcome
                } else {
                    brainTranscript
                }
                Color.clear.frame(height: 1).id("brain-bottom")
            }
            .frame(maxWidth: assistantColumnWidth)
            .frame(minHeight: max(0, height - 32), alignment: showsWelcome ? .center : .top)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .onAppear {
            if displayIsWorking && thinkingStartedAt == nil { thinkingStartedAt = Date() }
        }
        .onChange(of: displayIsWorking) { _, working in
            if working {
                if thinkingStartedAt == nil { thinkingStartedAt = Date() }
            } else {
                thinkingStartedAt = nil
            }
            chatTranscriptNavigation.contentChanged()
        }
        .onChange(of: displayItems.count) { _, _ in chatTranscriptNavigation.contentChanged() }
    }

    /// Chat only presents results; original row identities and card indexes survive filtering.
    var displayRows: [AssistantTranscriptRow] {
        projectionStore.rows(for: displayItems, resultsOnly: true, isWorking: displayIsWorking)
    }


    private var showsWelcome: Bool {
        displayItems.isEmpty && !hasStreamingText && displayError == nil && notices.isEmpty
            && !displayIsWorking && !store.scheduler.hasActive && store.scheduler.tasks.isEmpty
            && store.scheduler.pendingPerson.isEmpty
            && (preview != nil || TaskLedger.shared.unacknowledgedCount == 0)
    }

    @ViewBuilder
    private var brainTranscript: some View {
        if preview == nil, !TaskLedger.shared.unacknowledged().isEmpty {
            taskInboxBanner
        }
        // Keep the original item snapshot for durable card selection callbacks.
        let items = displayItems
        let rows = projectionStore.rows(for: items, resultsOnly: true, isWorking: displayIsWorking)
        let cardOnlyIndices = AssistantChatTranscriptProjector.cardOnlyMessageIndices(
            in: items, isWorking: displayIsWorking)
        let latestMessageRowID = rows.last(where: { row in
            if case .item(_, .message) = row.content { return true }
            return false
        })?.id
        let history = AssistantHistoryProjection.chat(rows: rows)
        ForEach(rows) { row in
            transcriptRow(row, items: items, cardOnlyIndices: cardOnlyIndices)
                .id(row.id)
                .modifier(AssistantHistoryRowMarker(id: row.id, entryID: history.rowEntries[row.id],
                    coordinateSpace: "chat-transcript-scroll"))
                .modifier(AssistantMessageEntrance(
                    isLatestMessage: row.id == latestMessageRowID))
        }
        let visibleTasks = store.scheduler.tasks.filter { store.scheduler.stage(of: $0) == .awaitingUser }
        ForEach(visibleTasks) { task in
            BrainTaskCard(
                task: task,
                stage: store.scheduler.stage(of: task),
                onCancel: { store.scheduler.cancelTask(id: task.id) }
            )
            .equatable()
        }
        ForEach(store.scheduler.pendingPerson) { message in
            pendingPersonRow(message)
        }
        AssistantStreamingSection(
            brain: brain,
            preview: preview,
            thinkingStartedAt: thinkingStartedAt
        )
        if let error = displayError {
            let cancelled = error == BrainAgent.cancelledError
            Label(cancelled ? L("Turn cancelled") : error,
                  systemImage: cancelled ? "stop.circle" : "exclamationmark.triangle.fill")
                .font(Airi.footnoteFont)
                .foregroundStyle(cancelled ? Airi.neutral500 : Airi.danger)
                .id("brain-error")
        }
        // 审批内联在对话流里（不弹窗）：做出选择后 ApprovalCenter.pending
        // 清空，卡片自动消失，队列里被阻塞的回合继续。
        if let request = ApprovalCenter.shared.pending {
            ApprovalSheet(request: request,
                          sourceLabel: assistantSourceLabel(request.source))
                .background(Airi.cardBackground,
                            in: RoundedRectangle(cornerRadius: Airi.radiusCard,
                                                 style: .continuous))
                .id("brain-approval")
            // P0-7：排队可见性——之前只看得到当前这一张，“还有 N 个”无从得知。
            if ApprovalStore.shared.queuedCount > 0 {
                Text(String(format: L("还有 %lld 个待审批"), ApprovalStore.shared.queuedCount))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
            // P0-7：切会话后旧审批仍在队列里等回答——若它属于别的会话，
            // 明确标出，避免在新会话里误批旧会话的破坏性动作。
            // （dismiss 落地后主 agent 的旧审批在切会话时即被否决，这条
            // 警告退化为安全网，只针对跨会话继续跑的任务子 agent 审批。）
            if let requestSessionID = ApprovalStore.shared.sessionID(for: request),
               requestSessionID != store.currentSessionID {
                Label(L("该审批属于另一个会话，批准前请确认。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.warning)
            }
        }
        ForEach(notices) { item in
            noticeCard(item)
        }
    }

    @ViewBuilder
    private func transcriptRow(_ row: AssistantTranscriptRow,
                               items: [BrainResponseItem], cardOnlyIndices: Set<Int>) -> some View {
        switch row.content {
        case .activity(let group):
            AssistantActivityRow(
                group: group,
                isExpanded: expandedActivity.contains(group.id) || assistantActivityForcedExpanded,
                onToggle: {
                    if expandedActivity.contains(group.id) {
                        expandedActivity.remove(group.id)
                    } else {
                        expandedActivity.insert(group.id)
                    }
                },
                openOutputs: $expandedActivityResults,
                forceOpenResults: assistantActivityResultsForcedOpen)
                // PERF: 活动组数据在流式期间不变；父 body 重求值时直接短路。
            .equatable()
        case .item(let index, let item):
            brainBubble(item, index: index, items: items, cardsOnly: cardOnlyIndices.contains(index))
                .overlay {
                    // 定位落点：短暂描一圈主色，长会话里一眼认出跳到了哪。
                    if chatTranscriptNavigation.highlightedID == row.id {
                        RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .padding(-3)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    /// DEBUG 探针用：强制展开活动分组，便于截图验证展开态。
    private var assistantActivityForcedExpanded: Bool {
        #if DEBUG
        AssistantView.debugExpandActivity
        #else
        false
        #endif
    }

    /// DEBUG 探针用：连工具结果一起展开（二级展开态）。
    private var assistantActivityResultsForcedOpen: Bool {
        #if DEBUG
        AssistantView.debugExpandActivityResults
        #else
        false
        #endif
    }

    @ViewBuilder
    private func brainBubble(_ item: BrainResponseItem, index: Int,
                             items: [BrainResponseItem], cardsOnly: Bool) -> some View {
        switch item {
        case .message(let role, let content):
            if role == "user" {
                userBubble(content, provenance: nil)
            } else {
                markdownBubble(content, showHeader: !Self.isConsecutiveAssistantMessage(at: index, in: items),
                               itemIndex: index, cardsOnly: cardsOnly)
            }
        case .reasoning:
            // 连续活动已被投影折叠成 AssistantActivityRow；这两条分支只在
            // 投影之外的直连渲染（如旧调用点）里兜底，保持不丢内容。
            EmptyView()
        case .functionCall:
            EmptyView()
        case .functionCallOutput:
            EmptyView()
        case .plan(let steps):
            planCard(steps)
        case .imageItem(let callID, let dataURL):
            imageBubble(callID: callID, dataURL: dataURL)
        case .taskResult(let taskID, let title, let status, let summary, let usageTokens):
            taskResultCard(taskID: taskID, title: title, status: status,
                           summary: summary, usageTokens: usageTokens)
        }
    }

    @ViewBuilder
    private func userBubble(_ content: String, provenance: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(PrototypeShell.text("You", "你"))
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 8)
            }
            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(content)
                        .font(Airi.bodyFont)
                        .lineSpacing(2)   // R1：与助手正文行距策略一致
                        // R2 柔和实心蓝：底色 primary600（深色模式是浅蓝），
                        // 文字随之切换——深色下浅蓝底 + 深蓝字，保证对比度。
                        .foregroundStyle(Airi.dynamicColor(light: "#FFFFFF", dark: "#1E3A8A"))
                        .textSelection(.enabled)
                        .frame(maxWidth: Airi.bubbleMaxWidth, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            // 右下小角：对话的方向感（与左侧助手圆角卡呼应）。
                            UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12,
                                                   bottomTrailingRadius: 4, topTrailingRadius: 12,
                                                   style: .continuous)
                                .fill(Airi.primary600)
                        )
                }
            }
            if let provenance, !provenance.isEmpty {
                Text(provenance)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
            }
        }
    }

    private func markdownBubble(_ content: String, showHeader: Bool = true,
                                itemIndex: Int? = nil, cardsOnly: Bool = false) -> some View {
        let sessionID = brain.sessionID
        let displayedContent = cardsOnly ? A2UICardState.cardsOnlyMarkdown(content) : content
        return AssistantMarkdownBubble(
            content: displayedContent, authorName: preview == nil ? PetIdentity.name : "Moppet",
            showHeader: showHeader,
            cardContextID: "\(sessionID):\(itemIndex ?? -1):\(content.hashValue)",
            onCardSelection: { blockIndex, source, selection in
                guard preview == nil, let itemIndex else { return false }
                return brain.recordA2UISelection(
                    sessionID: sessionID, at: itemIndex, expectedContent: content,
                    blockIndex: blockIndex, source: source, selection: selection)
            })
            .equatable()
    }

    /// R2 连续助手消息：上一条 item 也是助手正文 ⇒ 本气泡省略作者头部。
    /// 中间夹了活动分组（工具调用）时不算连续——分组本身就是视觉分隔。
    ///
    /// 传入调用方已经取好的快照：这个方法在布局期间按行调用，之前每行
    /// 重新读 `displayItems`（锁 + @Observable + 全量比较）会被布局循环放大。
    static func isConsecutiveAssistantMessage(at index: Int,
                                              in items: [BrainResponseItem]) -> Bool {
        guard index > 0, index < items.count else { return false }
        if case .message(let prevRole, _) = items[index - 1], prevRole != "user" {
            return true
        }
        return false
    }

    private func planCard(_ steps: [BrainPlanStep]) -> some View {
        // R4：进度计数让「计划推进到哪了」一眼可见；当前项主色高亮。
        let completed = steps.filter { $0.status == "completed" }.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(L("Plan"), systemImage: "list.clipboard")
                    .font(Airi.cardTitleFont)
                Spacer(minLength: 0)
                Text("\(completed)/\(steps.count)")
                    .font(Airi.caption2Font.monospacedDigit())
                    .foregroundStyle(completed == steps.count ? Airi.success : PrototypeShell.muted)
            }
            ForEach(steps) { step in
                let isCurrent = step.status == "in_progress"
                HStack(spacing: 6) {
                    Image(systemName: step.status == "completed" ? "checkmark.circle.fill"
                          : isCurrent ? "arrow.right.circle.fill" : "circle")
                        .foregroundStyle(step.status == "completed" ? Airi.success
                                         : isCurrent ? Airi.primary : Airi.neutral400)
                    Text(step.step).font(Airi.captionFont.weight(isCurrent ? .medium : .regular))
                        .strikethrough(step.status == "completed")
                        .foregroundStyle(step.status == "completed" ? Airi.neutral500
                                         : isCurrent ? Airi.primary : Airi.neutral900)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(PrototypeShell.surface.opacity(0.8)))
    }

    private func imageBubble(callID: String, dataURL: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label(callID == "user" ? L("attached image") : "view_image",
                      systemImage: callID == "user" ? "photo" : "eye")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.neutral500)
                // R4：独立子 View（hover 态）+ 放大到 320×240。
                AssistantImageThumbnail(dataURL: dataURL, onOpen: { openImageDataURL(dataURL) })
            }
            Spacer(minLength: 48)
        }
    }

    private func openImageDataURL(_ dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else { return }
        let name = "moppet-\(UUID().uuidString.prefix(6)).png"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? data.write(to: url)
        NSWorkspace.shared.open(url)
    }

    /// 任务结果卡折叠阈值（D3 常量化）：超过该字数才显示「展开/收起」，
    /// 低于则默认 6 行内已能看全。
    private static let taskResultExpandThreshold = 160
    private static let taskResultCollapsedLineLimit = 6

    private func taskResultCard(taskID: String, title: String, status: String,
                                summary: String, usageTokens: Int?) -> some View {
        let ended = store.scheduler.recentEnded.first { $0.id == taskID }
        let isExpanded = expandedTaskResults.contains(taskID)
        let canExpand = summary.count > Self.taskResultExpandThreshold
        // R4：左缘 3px 状态色条——整卡语义先于文字（失败红条在余光里就可辨）。
        let statusColor: Color = status == "completed" ? Airi.success
            : status == "failed" ? Airi.danger : Airi.neutral400
        return HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(statusColor)
                .frame(width: 3)
                .padding(.vertical, 10)
            VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: status == "completed" ? "checkmark.circle.fill"
                      : status == "failed" ? "xmark.octagon.fill" : "stop.circle.fill")
                    .font(Airi.footnoteFont)
                    .foregroundStyle(status == "completed" ? Airi.success
                                     : status == "failed" ? Airi.danger : Airi.neutral400)
                Text(title)
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(Airi.neutral900)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let usageTokens {
                    Text("\(usageTokens) tk")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                        .monospacedDigit()
                }
            }
            Markdown(summary)
                .markdownTheme(.airiChat)
                .markdownTextStyle {
                    FontSize(12)
                    ForegroundColor(Airi.neutral700)
                }
                .lineLimit(isExpanded ? nil : Self.taskResultCollapsedLineLimit)
            if canExpand {
                Button {
                    if isExpanded { expandedTaskResults.remove(taskID) }
                    else { expandedTaskResults.insert(taskID) }
                } label: {
                    Text(isExpanded ? L("Show less") : L("Show more"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                }
                .buttonStyle(.plain)
            }
            if let ended, ended.canRetry {
                AiriButton(title: L("Retry"), icon: "arrow.clockwise", variant: .secondary) {
                    _ = store.scheduler.retry(taskID: taskID)
                }
            }
            }
            .padding(.leading, 8)
        }
        .padding(.vertical, 10)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(Airi.neutral100.opacity(0.7))
        )
    }

    private var taskStripHeader: some View {
        let tasks = store.scheduler.tasks
        let running = tasks.filter { store.scheduler.stage(of: $0) == .running }.count
        let awaiting = tasks.filter { store.scheduler.stage(of: $0) == .awaitingUser }.count
        let queued = tasks.filter { store.scheduler.stage(of: $0) == .queued }.count
        var parts: [String] = []
        if running > 0 { parts.append("\(running) " + L("Running")) }
        if awaiting > 0 { parts.append("\(awaiting) " + L("Waiting for you")) }
        if queued > 0 { parts.append("\(queued) " + L("Queued")) }
        return HStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
            Text(parts.isEmpty ? L("Tasks") : L("Tasks") + " · " + parts.joined(separator: " · "))
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(Airi.neutral500)
            Spacer(minLength: 0)
            if tasks.count > 1 {
                Button {
                    withAnimation(Airi.controlAnimation) { taskStripExpanded.toggle() }
                } label: {
                    Image(systemName: taskStripExpanded ? "chevron.up" : "chevron.down")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .help(taskStripExpanded ? L("Collapse") : L("Expand"))
            }
        }
        .padding(.horizontal, 4)
    }

    private func pendingPersonRow(_ message: BrainTaskScheduler.PendingPersonMessage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: message.claimed ? "paperplane.fill" : "clock.arrow.circlepath")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral400)
            Text(message.text.isEmpty ? L("(image message)") : message.text)
                .font(Airi.footnoteFont)
                .foregroundStyle(Airi.neutral500)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.claimed {
                Button {
                    store.scheduler.recallPendingPerson(id: message.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Airi.footnoteFont)
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .help(L("Recall"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(Airi.neutral100.opacity(0.5))
                .strokeBorder(Airi.neutral200,
                              style: StrokeStyle(lineWidth: 1, dash: message.claimed ? [] : [4, 3]))
        )
    }

    @ViewBuilder
    private var taskInboxBanner: some View {
        let attention = TaskLedger.shared.unacknowledged()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tray.full.fill")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.danger)
                Text(String(format: L("%lld question(s) never finished"), attention.count))
                    .font(Airi.footnoteFont.weight(.medium))
                    .foregroundStyle(Airi.neutral800)
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { inboxExpanded.toggle() }
                } label: {
                    Image(systemName: inboxExpanded ? "chevron.up" : "chevron.down")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
                .buttonStyle(.plain)
                .help(inboxExpanded ? L("Collapse") : L("Expand"))
                .accessibilityLabel(Text(inboxExpanded ? L("Collapse") : L("Expand")))
                Button(L("Got it")) {
                    TaskLedger.shared.acknowledge(ids: attention.map(\.id))
                }
                .buttonStyle(.plain)
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.primary)
            }
            if inboxExpanded {
                ForEach(attention.prefix(12)) { record in
                    HStack(spacing: 6) {
                        Text(record.title.isEmpty ? L("(image message)") : record.title)
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral800)
                            .lineLimit(1)
                        Text(inboxReasonLabel(record))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(L10n.relativeDate(record.endedAt ?? record.submittedAt))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                        Button(L("Retry")) {
                            if store.scheduler.retry(taskID: record.id) != nil {
                                TaskLedger.shared.acknowledge(ids: [record.id])
                            }
                        }
                        .buttonStyle(.plain)
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                    }
                }
                if attention.count > 12 {
                    Text("… +\(attention.count - 12)")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(Airi.danger.opacity(0.06))
                .strokeBorder(Airi.danger.opacity(0.35), lineWidth: 1)
        )
    }

    private func inboxReasonLabel(_ record: TaskRecord) -> String {
        let key: String
        switch record.outcome {
        case "interrupted": key = "Interrupted (app quit / relaunch)"
        case "dropped":
            switch record.reason {
            case "session-switch": key = "Dropped (session switched)"
            case "user-recalled": key = "Recalled by you"
            default: key = "Dropped (app quit)"
            }
        case "cancelled":
            switch record.reason {
            case "session-deleted": key = "Cancelled (chat deleted)"
            case "dependency-cancelled": key = "Cancelled (prerequisite stopped)"
            case "app-close": key = "Cancelled (app quit)"
            default: key = "Cancelled by you"
            }
        default: key = record.reason ?? record.outcome ?? "?"
        }
        return L(key)
    }

    func noticeCard(_ item: ChatNotice) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.icon)
                .font(Airi.footnoteFont)
                .foregroundStyle(Airi.primary)
            Text(item.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Airi.neutral700)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(Airi.neutral100.opacity(0.7)))
    }

    // MARK: - Welcome (prototype assistant-welcome)

    private var assistantWelcome: some View {
        VStack(spacing: 0) {
            Group {
                if let image = Stickers.image(for: .idle) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    PrototypeIcon(name: .chat, size: 40)
                        .foregroundStyle(Airi.primary)
                }
            }
            .frame(width: 88, height: 88)
            .accessibilityHidden(true)
            Text("\(PetIdentity.name) · \(PrototypeShell.text("Normal chat", "普通聊天"))")
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .padding(.top, 10)
            Text(PrototypeShell.text("What would you like to talk about?", "有什么想一起聊聊？"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(PrototypeShell.ink)
                .padding(.top, 9)
            Text(PrototypeShell.text("Sort out questions, writing and plans.\nFiles and commands follow sandbox and approval settings.",
                                     "理清问题、写作和安排工作。\n文件与命令遵循沙盒和审批设置。"))
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 10)
            HStack(spacing: 8) {
                ForEach(welcomeSuggestions, id: \.self) { prompt in
                    Button {
                        draft = prompt
                        focusChatComposer()
                    } label: {
                        HStack(spacing: 14) {
                            Text(prompt)
                                .font(Airi.footnoteFont)
                                .foregroundStyle(PrototypeShell.ink)
                            PrototypeIcon(name: .arrow, size: 13)
                                .foregroundStyle(PrototypeShell.muted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(PrototypeShell.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 22)
        }
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)

        .padding(.vertical, 20)
    }

    private var welcomeSuggestions: [String] {
        [PrototypeShell.text("Plan my day", "帮我规划今天的工作"),
         PrototypeShell.text("Polish a paragraph", "润色一段文字"),
         PrototypeShell.text("Explain a system metric", "解释一个系统指标")]
    }

    // MARK: - Composer (normal chat)

    var chatComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chatSettings.isConfigured {
                assistantComposerHint(chatComposerHint, warning: true)
            }
            chatComposerOptions
            VStack(alignment: .leading, spacing: 0) {
                if !chatSlashMatches.isEmpty {
                    slashPalette(workspaceMode: false)
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                }
                if !attachments.isEmpty {
                    attachmentChips
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                assistantComposerField(
                    PrototypeShell.text("Message the assistant…", "向助手发送消息…"),
                    text: $draft,
                    lines: 1...6,
                    accessibility: PrototypeShell.text("Message", "消息"),
                    onSend: sendChat)
                chatComposerActions
            }
            .assistantComposerSurface(focused: inputFocused,
                                      fill: assistantComposerFill,
                                      border: assistantComposerBorder,
                                      radius: assistantComposerRadius)
            // The card grows when the slash palette or an attachment chip
            // appears. A size change on glass is a *material* change, so it
            // has to travel through the system animation instead of snapping
            // to the new height on the next frame.
            .animation(Airi.panel(reduceMotion), value: attachments.count)
            .animation(Airi.panel(reduceMotion), value: chatSlashMatches.count)
        }
        .frame(maxWidth: assistantColumnWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .onPasteCommand(of: [.image]) { providers in
            let targetSessionID = brain.sessionID
            for provider in providers {
                _ = provider.loadDataRepresentation(for: UTType.image) { data, _ in
                    guard let data, let attachment = ChatAttachment(data: data) else { return }
                    DispatchQueue.main.async {
                        guard brain.sessionID == targetSessionID, attachments.count < 4 else { return }
                        attachments.append(attachment)
                    }
                }
            }
        }
    }

    /// Pickers live in a quiet strip above the card, so the field below owns the
    /// whole card and reads as the writing surface.
    private var chatComposerOptions: some View {
        HStack(spacing: 2) {
            chatModelMenu
            chatSettingsButton
            composerToolbarDivider
            chatCapabilityMenu
            manageCapabilitiesButton
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(assistantControlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Only the actions that finish a message stay in the card, bottom-right.
    private var chatComposerActions: some View {
        HStack(spacing: 2) {
            Spacer(minLength: 8)
            if showsStopButton {
                chatStopButton
            }
            AssistantComposerIconButton(
                systemName: "paperclip",
                help: L("Attach image (or drag & drop / paste)"),
                accessibilityLabel: PrototypeShell.text("Attach image", "添加图片")) {
                pickImageAttachment()
            }
            .disabled(attachments.count >= 4)
            chatSendButton
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private var chatSettingsButton: some View {
        AssistantComposerIconButton(
            systemName: "slider.horizontal.3",
            help: PrototypeShell.text("Chat model and sandbox settings", "Chat 模型与沙盒设置")) {
            showingAgentSettings.toggle()
        }
        .popover(isPresented: $showingAgentSettings, arrowEdge: .top) { agentSettings }
    }

    var manageCapabilitiesButton: some View {
        AssistantComposerIconButton(
            systemName: "puzzlepiece.extension",
            help: PrototypeShell.text("Skills and MCP servers", "技能与 MCP 服务器"),
            accessibilityLabel: PrototypeShell.text("Manage capabilities", "管理能力")) {
            page = .capabilities
        }
    }

    private var showsStopButton: Bool {
        displayIsWorking || (!displayIsWorking && preview == nil
            && !store.scheduler.pendingPerson.isEmpty)
    }

    private var chatStopButton: some View {
        AssistantComposerIconButton(
            systemName: "stop.fill",
            help: PrototypeShell.text(
                "Stop this conversation and its queued follow-ups; parallel tasks continue",
                "停止当前对话及其排队追问；并行任务继续运行"),
            tint: PrototypeShell.danger) {
            guard preview == nil else { return }
            store.scheduler.resumeTasksAcrossSessions()
            if brain.isRunning { brain.cancel() }
        }
    }

    private var chatSendButton: some View {
        assistantAction("assistant.chat.send", action: sendChat) {
            AssistantComposerSendGlyph(enabled: canSendChat)
        }
        .disabled(!canSendChat)
        .help(canSendChat
              ? L("Send")
              : PrototypeShell.text("Write a message first. Commands starting with / work without a model.",
                                    "先输入消息；以 / 开头的命令无需模型也可使用。"))
        .accessibilityLabel(L("Send"))
        .accessibilityHint(canSendChat ? "" : PrototypeShell.text("Disabled until there is a message",
                                                                  "输入消息后才可发送"))
    }

    var canSendChat: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let canUseOfflineProbe = preview != nil && navigationProbe != nil
        return text.hasPrefix("/") || ((chatSettings.isConfigured || canUseOfflineProbe)
            && (!text.isEmpty || !attachments.isEmpty))
    }

    var canSendWork: Bool {
        guard let project = wsStore.activeProject,
              let conversation = wsStore.activeConversation else { return false }
        let prompt = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.hasPrefix("/") { return true }
        return !project.authorizedRoots.isEmpty
            && (!prompt.isEmpty || !conversation.attachments.isEmpty)
    }

    var canSend: Bool { isWorkspaceSurface ? canSendWork : canSendChat }

    var currentWorkConfiguration: AssistantWorkConfiguration {
        if preview != nil {
            guard let conversationID = wsStore.activeConversation?.id else {
                return workConfiguration
            }
            return previewWorkConfigurations[conversationID] ?? AssistantWorkConfiguration()
        }
        return resolveWorkConfiguration(for: wsStore.activeConversation?.id)
    }

    /// 配置读取的唯一真相源解析（P1-2 状态收敛）：原来散在各处的四级回退
    /// 收进这一个函数，顺序固定——会话级呈示记录 → 项目级上次配置 →
    /// 内存中的当前选择。注意末级返回 workConfiguration 而不是全新默认
    /// 值：Work 设置可能在项目/会话出现前就被改过，返回全新默认值会把
    /// 刚改的值弹回（旧 bug）。
    /// 与 restoreWorkConfiguration(for:) 的区别是末级：切换会话时恢复用
    /// 全新默认值（不把上个会话的配置漏进新会话），读取时用内存当前值。
    /// 两处不要合并。本函数在 body 求值里被反复调用，不得记日志/做 IO。
    func resolveWorkConfiguration(for conversationID: String?) -> AssistantWorkConfiguration {
        if let conversationID,
           let saved = AssistantWorkPresentationStore.load(conversationID: conversationID) {
            return saved
        }
        if let saved = wsStore.activeProject?.modelConfiguration {
            return saved
        }
        return workConfiguration
    }

    func restoreWorkConfiguration(for conversationID: String?) {
        if preview != nil {
            workConfiguration = conversationID.flatMap { previewWorkConfigurations[$0] }
                ?? AssistantWorkConfiguration()
            captureNavigation()
            return
        }
        if let conversationID,
           let saved = AssistantWorkPresentationStore.load(conversationID: conversationID) {
            workConfiguration = saved
        } else if let saved = wsStore.activeProject?.modelConfiguration {
            // No per-conversation record yet: inherit the project's last-used
            // configuration instead of silently resetting to the default.
            workConfiguration = saved
        } else {
            workConfiguration = AssistantWorkConfiguration()
        }
        captureNavigation()
    }

    func setWorkConfiguration(_ configuration: AssistantWorkConfiguration) {
        workConfiguration = configuration
        if preview != nil {
            if let conversationID = wsStore.activeConversation?.id {
                previewWorkConfigurations[conversationID] = configuration
            }
            captureNavigation()
            return
        }
        // Persist even when there is no active conversation (Work landing page
        // or a project without a selected conversation). Previously the guard
        // returned early, so the picker's change was thrown away and the next
        // render restored the old provider/model.
        if let conversation = wsStore.activeConversation {
            AssistantWorkPresentationStore.save(configuration, conversationID: conversation.id)
        }
        if let project = wsStore.activeProject {
            try? wsStore.updateWorkConfiguration(configuration, for: project.id)
        }
        captureNavigation()
    }

    private var chatComposerHint: String {
        if !chatSettings.isConfigured {
            return PrototypeShell.text(
                "Configure a model in Settings → AI Provider. Local /commands remain available.",
                "请在设置 → AI 服务商中配置模型；本地 /命令仍可使用。")
        }
        return PrototypeShell.text(
            "Normal chat uses tools within the sandbox and approvals · Enter to send, Shift + Enter for a new line",
            "普通聊天使用沙盒与审批约束下的工具 · Enter 发送，Shift + Enter 换行")
    }

    // MARK: - Composer control chips (prototype agent + capability rows)

    var workAddFolderButton: some View {
        AssistantComposerIconButton(
            systemName: "folder.badge.plus",
            help: PrototypeShell.text("Grant another real project directory", "授权另一个真实项目目录"),
            accessibilityLabel: PrototypeShell.text("Add folder", "添加目录")) {
            openWorkRootPanel()
        }
        .disabled(wsStore.activeProject == nil)
    }

    private var chatModelMenu: some View {
        ChipPicker(fixed: false, label: {
            AnyView(HStack(spacing: 4) {
                Text(PrototypeShell.text("Model", "模型"))
                    .font(Airi.captionFont).foregroundStyle(PrototypeShell.muted)
                Text(chatSettings.isConfigured ? chatSettings.model : PrototypeShell.text("Configure", "配置"))
                    .font(Airi.captionFont.weight(.medium)).foregroundStyle(PrototypeShell.ink).lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10).foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle()))
        }, items: chatModelOptions.map { model in
            ChipPicker.Item(id: "model:\(model)", title: model, selected: model == chatSettings.model)
        } + [ChipPicker.Item(id: "-divider-", title: "", divider: true)]
            + providerOptions.map { option in
                ChipPicker.Item(id: "provider:\(option.id)", title: option.label,
                                selected: option == chatSettings.providerOption)
            }, onSelect: { key in
                if key.hasPrefix("model:") { selectChatModel(String(key.dropFirst(6))) }
                else if key.hasPrefix("provider:") {
                    let id = String(key.dropFirst(9))
                    if let option = providerOptions.first(where: { $0.id == id }) { selectChatProvider(option) }
                }
            })
            .disabled(brain.isRunning || store.scheduler.hasActive)
            .help(PrototypeShell.text("This provider and model are saved for this Chat session only.",
                                      "服务商与模型仅保存于当前 Chat 会话。"))
    }

    var workModelMenu: some View {
        let config = currentWorkConfiguration
        let options = workModelOptions(for: config)
        return ChipPicker(label: {
            AnyView(HStack(spacing: 4) {
                Text(PrototypeShell.text("Work model", "Work 模型"))
                    .font(Airi.captionFont).foregroundStyle(PrototypeShell.muted)
                Text(config.model.isEmpty ? PrototypeShell.text("Choose", "选择模型") : config.model)
                    .font(Airi.captionFont.weight(.medium)).foregroundStyle(PrototypeShell.ink).lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10).foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle()))
        }, items: options.map { model in
            ChipPicker.Item(id: "model:\(model)", title: model, selected: model == config.model)
        } + [ChipPicker.Item(id: "-divider-", title: "", divider: true)]
            + providerOptions.map { option in
                ChipPicker.Item(id: "provider:\(option.id)", title: option.label,
                                selected: option.id == workProviderOption(config).id)
            }, onSelect: { key in
                var updated = currentWorkConfiguration
                if key.hasPrefix("model:") {
                    updated.model = String(key.dropFirst(6))
                } else if key.hasPrefix("provider:") {
                    let id = String(key.dropFirst(9))
                    guard let option = providerOptions.first(where: { $0.id == id }) else { return }
                    switch option {
                    case .builtin(let vendor):
                        updated.provider = vendor
                        updated.profileID = nil
                        updated.baseURL = vendor.defaultBaseURL ?? ""
                        updated.model = vendor.defaultModel
                    case .profile(let profileID):
                        guard let profile = providerProfiles.first(where: { $0.id == profileID }) else { return }
                        updated.provider = .custom
                        updated.profileID = profileID
                        updated.baseURL = profile.baseURL
                        updated.model = profile.defaultModel
                    }
                }
                setWorkConfiguration(updated)
            })
            .help(PrototypeShell.text("Work model settings are saved per conversation.",
                                      "Work 模型设置按会话独立保存。"))
    }

    func workProviderOption(_ configuration: AssistantWorkConfiguration) -> AIProviderOption {
        if let profileID = configuration.profileID { return .profile(profileID) }
        return .builtin(configuration.provider)
    }

    private func workModelOptions(for configuration: AssistantWorkConfiguration) -> [String] {
        var options = configuration.profileID.map(AIModelCatalog.models(forProfile:))
            ?? AIModelCatalog.models(for: configuration.provider)
        if !configuration.model.isEmpty && !options.contains(configuration.model) {
            options.insert(configuration.model, at: 0)
        }
        return options
    }

    /// Chat 的 Skills / MCP 开关：与 Work 项目策略同一套平铺开关，
    /// 但作用于当前 Chat 会话，默认全部启用。
    var chatCapabilityMenu: some View {
        Button {
            chatCapabilitiesPresented = true
        } label: {
            HStack(spacing: 4) {
                PrototypeIcon(name: .code, size: 12)
                    .foregroundStyle(PrototypeShell.muted)
                Text("Skills / MCP")
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.ink)
                    .lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $chatCapabilitiesPresented, arrowEdge: .bottom) {
            ScrollView {
                chatCapabilityPolicyContent
                    .padding(14)
            }
            .frame(width: 380)
            .frame(maxHeight: 480)
            .background(PrototypeShell.surface)
        }
        .help(PrototypeShell.text(
            "Configure Skills and MCP servers for this chat",
            "设置当前聊天使用的 Skill 与 MCP"))
        .accessibilityLabel(Text(PrototypeShell.text(
            "Chat Skills and MCP", "Chat Skill 与 MCP")))
    }

    private var chatCapabilityPolicyContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skills / MCP")
                .font(Airi.bodyFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.ink)
            Text(PrototypeShell.text(
                "Enabled by default. Turn off anything you don't need for this chat. Changes apply to new messages.",
                "默认全部启用，关闭当前聊天不需要的项即可。更改对新消息生效。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .fixedSize(horizontal: false, vertical: true)

            if skills.skills.isEmpty && mcp.servers.isEmpty {
                Text(PrototypeShell.text("No Skills or MCP servers yet.", "暂无 Skill 或 MCP。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.vertical, 6)
            }
            VStack(spacing: 0) {
                ForEach(skills.skills, id: \.id) { skill in
                    chatSkillRow(skill)
                }
                ForEach(mcp.servers) { server in
                    chatMCPRow(server)
                }
            }
        }
        .padding(.top, 2)
    }

    private func chatSkillRow(_ skill: AssistantSkill) -> some View {
        let eligible = skill.enabled && skill.allowed(inWorkspace: false)
        let detail: String
        if !skill.enabled {
            detail = PrototypeShell.text("Disabled in the Skill library", "已在 Skill 库停用")
        } else if !skill.allowed(inWorkspace: false) {
            detail = PrototypeShell.text("Not available in Chat", "不适用于 Chat")
        } else {
            detail = skills.isBuiltin(skill.id)
                ? PrototypeShell.text("Skill · Built-in", "Skill · 内置") : "Skill"
        }
        return capabilityToggle(
            name: skill.name, detail: detail,
            enabled: Binding(
                get: { eligible && !chatDisabledSkillIDs.contains(skill.id) },
                set: { enabled in
                    if enabled { chatDisabledSkillIDs.remove(skill.id) }
                    else { chatDisabledSkillIDs.insert(skill.id) }
                }))
            .disabled(!eligible)
    }

    private func chatMCPRow(_ server: MCPServerEntry) -> some View {
        capabilityToggle(
            name: server.name, detail: "MCP · \(server.transport.rawValue.uppercased())",
            enabled: Binding(
                get: { !chatDisabledMCPServerIDs.contains(server.id) },
                set: { enabled in
                    if enabled { chatDisabledMCPServerIDs.remove(server.id) }
                    else { chatDisabledMCPServerIDs.insert(server.id) }
                }))
    }

    /// 当前 Chat 生效的 Skill：全局启用、适用于 Chat、且本会话未关闭。
    func chatEnabledSkills() -> [AssistantSkill] {
        skills.skills.filter {
            $0.enabled && $0.allowed(inWorkspace: false)
                && !chatDisabledSkillIDs.contains($0.id)
        }
    }

    /// `/skill` 与能力页的「使用」仍保持单选语义：只启用指定 Skill。
    func focusChatSkill(_ skillID: String) {
        let eligible = skills.skills
            .filter { $0.enabled && $0.allowed(inWorkspace: false) }
            .map(\.id)
        chatDisabledSkillIDs = Set(eligible.filter { $0 != skillID })
        chatSelection.skillID = skillID
    }

    /// 把本会话关闭的 MCP 服务同步给 Chat agent；技能过滤在发送时生效。
    func applyChatMCPPolicy() {
        guard preview == nil else { return }
        brain.setDeniedMCPServerIDs(chatDisabledMCPServerIDs)
    }

    #if DEBUG
    /// Probe-only inline rendering of the Chat capability panel (popovers are
    /// not part of an offscreen hosting view's display tree).
    func debugChatCapabilityPolicyFixture() -> some View {
        chatCapabilityPolicyContent
            .padding(14)
            .frame(width: 380, alignment: .topLeading)
            .background(PrototypeShell.surface,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(PrototypeShell.canvas)
    }
    #endif

    private func isSkillAvailable(_ skill: AssistantSkill, workspaceMode: Bool) -> Bool {
        skills.isAvailable(
            skill,
            in: workspaceMode ? wsStore.activeProject : nil,
            workspaceMode: workspaceMode)
    }

    var selectedWorkspaceTaskIsActive: Bool {
        guard let conversation = wsStore.activeConversation, let project = wsStore.activeProject else { return false }
        guard let task = wsStore.inspectedTask(for: conversation, in: project.id) else { return false }
        return task.status == .running
    }

    // MARK: - Send

    func sendChat() {
        guard canSendChat else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^/skill(?:\s+([a-z0-9-]+))?$"#,
                         options: [.regularExpression, .caseInsensitive]) != nil {
            draft = ""
            handleSkillCommand(trimmed, workspaceMode: false)
            return
        }
        if trimmed.hasPrefix("/") {
            draft = ""
            handleSlash(trimmed)
            return
        }
        let images = attachments.map(\.dataURL)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        let canUseOfflineProbe = preview != nil && navigationProbe != nil
        guard chatSettings.isConfigured || canUseOfflineProbe else {
            notice("exclamationmark.triangle", PrototypeShell.text(
                "Configure a model before sending.", "请先配置模型后再发送。"))
            return
        }
        // Chat 的开关是会话级的：每次发送前把 MCP 过滤同步给 agent，
        // 多个 Skill 的指令合并进本回合的 instructions。
        applyChatMCPPolicy()
        let enabledSkills = chatEnabledSkills()
        let instructions = enabledSkills.isEmpty ? nil : enabledSkills.map {
            "本次回复请遵循已选技能「\($0.name)」的指令：\($0.instructions)"
        }.joined(separator: "\n\n")
        draft = ""
        attachments = []
        lastChatProvenance = CapabilitySnapshot(
            modeIsWorkspace: false, skills: enabledSkills, tools: []).provenance
        if brain.isRunning {
            let isShortFollowUp = trimmed.count <= 6
                && BrainTaskScheduler.dependencyMarkers.contains { trimmed.contains($0) }
            if isShortFollowUp {
                store.scheduler.submitPerson(trimmed, images: images, instructions: instructions)
            } else {
                store.scheduler.submitTask(trimmed, images: images, instructions: instructions)
                store.syncCurrentSession()
            }
        } else {
            store.scheduler.submitPerson(trimmed, images: images, instructions: instructions)
        }
    }

    func sendWork() {
        guard canSendWork,
              let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject,
              let workspace = wsStore.activeWorkspace else { return }
        let prompt = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.hasPrefix("/") {
            wsStore.mutateConversation(conversation.id, in: project.id) { $0.draft = "" }
            handleWorkSlash(prompt)
            captureNavigation()
            return
        }
        guard !project.authorizedRoots.isEmpty else {
            addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                "Add a project directory before starting a Work task.",
                "开始 Work 任务前，请先添加项目目录。"))
            return
        }
        let configuration = currentWorkConfiguration
        do {
            _ = try wsStore.submitWork(
                prompt: prompt,
                conversationID: conversation.id,
                projectID: project.id,
                workspaceID: workspace.id,
                attachments: conversation.attachments,
                configuration: configuration,
                selection: conversation.capabilitySelection)
            if preview == nil {
                AssistantWorkPresentationStore.save(configuration, conversationID: conversation.id)
            }
            wsStore.mutateConversation(conversation.id, in: project.id) {
                $0.draft = ""
                $0.attachments = []
            }
            captureNavigation()
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    func handleWorkSlash(_ raw: String) {
        let parts = raw.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let command = parts.first?.lowercased() else { return }
        let argument = parts.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard wsStore.activeProject != nil, wsStore.activeConversation != nil else {
            addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                "Open a project conversation before using Work commands.",
                "请先打开项目对话，再使用 Work 命令。"))
            return
        }
        if !argument.isEmpty && command != "/cd" && command != "/skill" {
            addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                "\(command) does not take arguments.", "\(command) 不接受参数。"))
            return
        }
        if command != "/new" && command != "/cd" && command != "/pwd"
            && command != "/diff" && command != "/skill" {
            addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                "Unknown Work command: \(command). Available: /new, /cd, /pwd, /diff, /skill.",
                "未知 Work 命令：\(command)。可用命令：/new、/cd、/pwd、/diff、/skill。"))
            return
        }
        switch command {
        case "/new":
            startNewWorkConversation()
        case "/cd":
            changeWorkDirectory(argument)
        case "/pwd":
            if let path = wsStore.activeConversation?.workingDirectory ?? wsStore.activeProject?.authorizedRoots.first {
                addWorkNotice("folder", path)
            } else {
                addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                    "No working directory. Add an authorized project folder first.",
                    "尚无工作目录，请先授权项目目录。"))
            }
        case "/diff":
            wsStore.drawerOpen = false
            showWorkInspector(tab: "changes")
        case "/skill":
            handleSkillCommand(raw, workspaceMode: true)
        default:
            addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                "Unknown Work command: \(command). Available: /new, /cd, /pwd, /diff, /skill.",
                "未知 Work 命令：\(command)。可用命令：/new、/cd、/pwd、/diff、/skill。"))
        }
        focusChatComposer()
    }

    private func changeWorkDirectory(_ argument: String) {
        guard let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject else { return }
        let selectedURL: URL
        if argument.isEmpty {
            let panel = NSOpenPanel()
            panel.title = PrototypeShell.text("Choose Work directory", "选择 Work 工作目录")
            panel.message = PrototypeShell.text(
                "Choose a directory already inside an authorized project folder. This does not grant access.",
                "选择已授权项目目录中的文件夹；此操作不会授予新权限。")
            panel.prompt = PrototypeShell.text("Select Directory", "选择目录")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            selectedURL = url
        } else {
            guard !project.authorizedRoots.isEmpty else {
                addWorkNotice("exclamationmark.triangle", PrototypeShell.text(
                    "Add an authorized project folder before changing the working directory.",
                    "请先授权项目目录，再更改工作目录。"))
                return
            }
            let expandedPath = (argument as NSString).expandingTildeInPath
            let basePath = conversation.workingDirectory ?? project.authorizedRoots[0]
            let baseURL = URL(fileURLWithPath: basePath, isDirectory: true)
            selectedURL = URL(fileURLWithPath: expandedPath, relativeTo: baseURL).standardizedFileURL
        }
        do {
            try wsStore.setWorkingDirectory(
                selectedURL, conversationID: conversation.id, projectID: project.id)
            addWorkNotice("folder", PrototypeShell.text(
                "Working directory: \(selectedURL.standardizedFileURL.path)",
                "工作目录：\(selectedURL.standardizedFileURL.path)"))
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    private func handleSkillCommand(_ raw: String, workspaceMode: Bool) {
        if workspaceMode {
            workSkillsPresented = wsStore.activeProject != nil
            addWorkNotice("info.circle", PrototypeShell.text(
                "Work automatically loads Skills and MCP servers allowed by the project policy. Configure them in Skills / MCP.",
                "Work 按项目策略自动加载 Skill 与 MCP，请在 Skills / MCP 中设置。"))
            return
        }
        let parts = raw.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
        let feedback: (String, String) -> Void = notice
        guard parts.count == 2 else {
            feedback("info.circle", PrototypeShell.text(
                "Pick a skill in the selector, or type /skill clear-writing.",
                "请在 Skill 选择器选择技能；或输入 /skill clear-writing。"))
            return
        }
        let command = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let skill = skills.skills.first(where: {
            $0.command.caseInsensitiveCompare(command) == .orderedSame
                || $0.id.caseInsensitiveCompare(command) == .orderedSame
        }), isSkillAvailable(skill, workspaceMode: workspaceMode) else {
            feedback("exclamationmark.triangle", PrototypeShell.text(
                "This skill is disabled or unavailable in this mode.",
                "此 Skill 未启用或不适用于当前模式。"))
            return
        }
        focusChatSkill(skill.id)
        focusChatComposer()
    }

    func slashPalette(workspaceMode: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(slashMatches(for: workspaceMode
                                 ? (wsStore.activeConversation?.draft ?? "") : draft,
                                 workspaceMode: workspaceMode), id: \.name) { command in
                Button {
                    if workspaceMode, let conversation = wsStore.activeConversation,
                       let project = wsStore.activeProject {
                        wsStore.mutateConversation(conversation.id, in: project.id) {
                            $0.draft = command.name + " "
                        }
                    } else {
                        draft = command.name + " "
                    }
                    focusChatComposer()
                } label: {
                    HStack(spacing: 8) {
                        PrototypeIcon(name: .code, size: 13)
                            .foregroundStyle(Airi.primary)
                            .frame(width: 16)
                        Text(command.name)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PrototypeShell.ink)
                        Text(command.summary)
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .background { assistantChrome }
        .overlay(alignment: .bottom) { AiriLegacyHairline(color: assistantHairline) }
    }

    private var attachmentChips: some View {
        HStack(spacing: 8) {
            ForEach(attachments) { attachment in
                HStack(spacing: 4) {
                    Image(nsImage: attachment.image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Button {
                        attachments.removeAll { $0.id == attachment.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Airi.footnoteFont)
                            .foregroundStyle(PrototypeShell.muted)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(PrototypeShell.text("Remove attachment", "移除附件"))
                }
                .help(L("attached image"))
            }
            Spacer()
        }
    }

    func pickImageAttachment() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let attachment = ChatAttachment(fileURL: url), attachments.count < 4 {
                attachments.append(attachment)
            }
        }
    }

    private var chatProviderBinding: Binding<AIProviderOption> {
        Binding(get: { chatSettings.providerOption }, set: { selectChatProvider($0) })
    }

    private var chatModelBinding: Binding<String> {
        Binding(get: { chatSettings.model }, set: { selectChatModel($0) })
    }

    // MARK: - Agent settings popover (真实设置：沙盒/审批/网络/托管搜索)

    func sandboxLabel(_ mode: BrainSandboxMode) -> String {
        switch mode {
        case .readOnly: PrototypeShell.text("Read-only", "只读")
        case .workspaceWrite: PrototypeShell.text("Workspace write", "目录内可写")
        case .dangerFullAccess: PrototypeShell.text("Full access (danger)", "完全访问（危险）")
        }
    }

    func approvalLabel(_ policy: BrainApprovalPolicy) -> String {
        switch policy {
        case .untrusted: PrototypeShell.text("Ask always (legacy)", "每次询问（旧版）")
        case .plan: PrototypeShell.text("Plan mode · read-only", "计划模式 · 只读取")
        case .onChange: PrototypeShell.text("Confirm changes", "变更前确认")
        case .onRequest: PrototypeShell.text("Autonomous · ask when risky", "自主模式 · 有风险时询问")
        case .never: PrototypeShell.text("Full access · fewer prompts", "完全访问 · 减少确认")
        }
    }

    private var workProviderBinding: Binding<AIProviderOption> {
        Binding(get: { workProviderOption(currentWorkConfiguration) }, set: { selectWorkProvider($0) })
    }

    private var workModelBinding: Binding<String> {
        Binding(get: { currentWorkConfiguration.model }, set: { selectWorkModel($0) })
    }

    private func selectWorkProvider(_ option: AIProviderOption) {
        var updated = currentWorkConfiguration
        switch option {
        case .builtin(let vendor):
            updated.provider = vendor
            updated.profileID = nil
            updated.baseURL = vendor.defaultBaseURL ?? ""
            updated.model = vendor.defaultModel
        case .profile(let profileID):
            guard let profile = providerProfiles.first(where: { $0.id == profileID }) else { return }
            updated.provider = .custom
            updated.profileID = profileID
            updated.baseURL = profile.baseURL
            updated.model = profile.defaultModel
        }
        setWorkConfiguration(updated)
    }

    private func selectWorkModel(_ model: String) {
        var updated = currentWorkConfiguration
        updated.model = model
        setWorkConfiguration(updated)
    }

    private var workModelOptionsForPicker: [String] {
        workModelOptions(for: currentWorkConfiguration)
    }

    var workAgentSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(PrototypeShell.text("Work settings", "Work 设置"), systemImage: "slider.horizontal.3")
                .font(Airi.cardTitleFont.weight(.semibold))
            Picker(PrototypeShell.text("Provider", "服务商"), selection: workProviderBinding) {
                ForEach(providerOptions) { option in
                    switch option {
                    case .builtin(let vendor): Text(vendor.shortName).tag(option)
                    case .profile: Text(option.label).tag(option)
                    }
                }
            }
            Picker(PrototypeShell.text("Model", "模型"), selection: workModelBinding) {
                ForEach(workModelOptionsForPicker, id: \.self) { model in Text(model).tag(model) }
            }
            HStack {
                Text(PrototypeShell.text("Reasoning", "推理"))
                Spacer()
                Text(PrototypeShell.text("Provider default", "服务商默认"))
                    .foregroundStyle(.secondary)
            }
            Text(PrototypeShell.text(
                "Reasoning depth is unavailable for Work in the current transport.",
                "当前传输层未向 Work 提供推理档位。"))
                .font(Airi.caption2Font)
                .foregroundStyle(.secondary)
            Divider()
            Picker(PrototypeShell.text("Sandbox", "沙盒"), selection: Binding<BrainSandboxMode>(
                get: { currentWorkConfiguration.sandboxMode == .readOnly ? .readOnly : .workspaceWrite },
                set: { mode in
                    var updated = currentWorkConfiguration
                    updated.sandboxMode = mode
                    setWorkConfiguration(updated)
                }
            )) {
                Text(sandboxLabel(.readOnly)).tag(BrainSandboxMode.readOnly)
                Text(sandboxLabel(.workspaceWrite)).tag(BrainSandboxMode.workspaceWrite)
            }
            .pickerStyle(.menu)
            Picker(PrototypeShell.text("Approval", "审批"), selection: Binding(
                get: { currentWorkConfiguration.approvalPolicy },
                set: { policy in
                    var updated = currentWorkConfiguration
                    updated.approvalPolicy = policy
                    setWorkConfiguration(updated)
                }
            )) {
                ForEach(BrainApprovalPolicy.menuCases) { policy in
                    Text(approvalLabel(policy)).tag(policy)
                }
            }
            .help(PrototypeShell.text(
                "Plan · Confirm changes · Autonomous (ask when risky) · Full access (fewer prompts)",
                "计划模式 · 变更前确认 · 自主模式（有风险时询问）· 完全访问（减少确认）"))
            if currentWorkConfiguration.sandboxMode == .workspaceWrite {
                Toggle(PrototypeShell.text("Command network access", "命令网络访问"), isOn: Binding(
                    get: { currentWorkConfiguration.networkAccess },
                    set: { enabled in
                        var updated = currentWorkConfiguration
                        updated.networkAccess = enabled
                        setWorkConfiguration(updated)
                    }
                ))
                .help(PrototypeShell.text(
                    "Controls network access for Work commands only.",
                    "仅控制 Work 命令的网络访问。"))
            }
            Text(PrototypeShell.text(
                "Settings are saved for this Work conversation and apply to new tasks. Hosted web search is unavailable in Work.",
                "设置按 Work 会话独立保存，并应用于新任务。Work 不支持托管网页搜索。"))
                .font(Airi.caption2Font)
                .foregroundStyle(.secondary)
        }
        .pickerStyle(.menu)
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(Airi.captionFont)
        .padding(18)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }

    var agentSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(PrototypeShell.text("Model & agent", "模型与 Agent"), systemImage: "slider.horizontal.3")
                .font(Airi.cardTitleFont.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                Picker(PrototypeShell.text("Provider", "服务商"), selection: chatProviderBinding) {
                    ForEach(providerOptions) { option in
                        switch option {
                        case .builtin(let vendor): Text(vendor.shortName).tag(option)
                        case .profile: Text(option.label).tag(option)
                        }
                    }
                }
                Picker(PrototypeShell.text("Model", "模型"), selection: chatModelBinding) {
                    ForEach(chatModelOptions, id: \.self) { model in Text(model).tag(model) }
                }
                HStack {
                    Text(PrototypeShell.text("Reasoning", "推理"))
                    Spacer()
                    Text(PrototypeShell.text("Provider default", "服务商默认"))
                        .foregroundStyle(.secondary)
                }
                Text(PrototypeShell.text(
                    "Reasoning depth is not configurable in the current transport. No simulated setting is sent.",
                    "当前传输层尚未接入推理深度配置，不发送模拟档位。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
                Text(PrototypeShell.text(
                    "Provider and model changes are local to this Chat session and apply to subsequent turns.",
                    "服务商与模型仅对当前 Chat 会话生效，并应用于后续回合。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
            }
            .disabled(brain.isRunning || store.scheduler.hasActive)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Picker(PrototypeShell.text("Sandbox", "沙盒"), selection: Binding(
                    get: { brain.sandboxMode },
                    set: { store.brain.sandboxMode = $0 }
                )) {
                    ForEach(BrainSandboxMode.allCases) { mode in Text(sandboxLabel(mode)).tag(mode) }
                }
                .pickerStyle(.menu)
                Picker(PrototypeShell.text("Approval", "审批"), selection: Binding(
                    get: { brain.approvalPolicy },
                    set: { store.brain.approvalPolicy = $0 }
                )) {
                    ForEach(BrainApprovalPolicy.menuCases) { policy in
                        Text(approvalLabel(policy)).tag(policy)
                    }
                }
                .help(PrototypeShell.text(
                    "Always ask · Let the model request approval · Never ask (auto-run)",
                    "每次询问 · 由模型申请审批 · 从不询问（自动执行）"))
                if brain.sandboxMode == .workspaceWrite {
                    Toggle(PrototypeShell.text("Command network access", "命令网络访问"), isOn: Binding(
                        get: { brain.networkAccess }, set: { store.brain.networkAccess = $0 }
                    ))
                    .help(PrototypeShell.text(
                        "Controls workspace-write shell commands only; model, MCP and hosted search connections are separate.",
                        "仅控制可写沙盒中的命令联网；模型、MCP 与托管搜索的连接独立。"))
                }
                if brain.settings.vendor.usesCodexResponsesTransport {
                    Toggle(PrototypeShell.text("Hosted web search", "托管网页搜索"), isOn: Binding(
                        get: { brain.webSearchEnabled }, set: { store.brain.setWebSearch($0) }
                    ))
                }
                Text(PrototypeShell.text(
                    "Read-only is not a tool-free chat. Existing sandbox and approval rules remain in force.",
                    "只读不等于无工具聊天；执行仍遵循现有沙盒与审批规则。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
            }
            .disabled(brain.isRunning || store.scheduler.hasActive)
            if brain.isRunning || store.scheduler.hasActive {
                Text(PrototypeShell.text(
                    "Stop or finish active work before changing these settings.",
                    "请先停止或完成正在进行的工作，再修改设置。"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(.secondary)
            }
            if !chatSettings.isConfigured {
                Text(PrototypeShell.text(
                    "Configure credentials or a local provider in Settings → AI Provider.",
                    "请在设置 → AI 服务商中配置凭据或本地服务。"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(.secondary)
            }
        }
        .pickerStyle(.menu)
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(Airi.captionFont)
        .padding(20)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    func notice(_ icon: String, _ text: String) {
        notices.append(ChatNotice(icon: icon, text: text))
        if notices.count > 8 { notices.removeFirst(notices.count - 8) }
    }

    private func handleSlash(_ raw: String) {
        let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts[0].lowercased()

        switch command {
        case "/new":
            confirmSessionSwitch(.new)
            return
        case "/export":
            if let url = brain.exportMarkdown() {
                notice("square.and.arrow.up", url.path)
                NSApp.activate(ignoringOtherApps: true)
                NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
            } else {
                notice("exclamationmark.triangle", L("export failed"))
            }
            return
        case "/copy":
            let last = brain.items.last {
                if case .message("assistant", _) = $0 { return true }
                return false
            }
            if case .message(_, let copiedText) = last {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copiedText, forType: .string)
                notice("doc.on.doc", String(format: L("copied %lld chars"), copiedText.count))
            } else {
                notice("exclamationmark.triangle", L("no assistant reply to copy yet"))
            }
            return
        default:
            break
        }

        let icon = SlashCommand.all.first { $0.name == command }?.icon ?? "terminal"
        if command == "/compact" { notice(icon, L("compacting…")) }
        Task {
            let result = await BrainSlash.run(raw, brain: brain, tasks: store.scheduler)
                ?? String(format: L("%@ is chat-window only"), command)
            notice(icon, result)
            if command == "/init" { store.syncCurrentSession() }
        }
    }

    /// 原型 assistant-mode-control 通用样式（此处只用于模式行占位对齐）。
    private func pickerChip(icon: PrototypeIconName, label: String,
                            options: [String], selection: Binding<String>) -> some View {
        ChipPicker(label: {
            AnyView(HStack(spacing: 4) {
                PrototypeIcon(name: icon, size: 13)
                    .foregroundStyle(PrototypeShell.muted)
                Text(label)
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(PrototypeShell.ink)
                PrototypeIcon(name: .chevrondown, size: 10)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle()))
        }, items: options.map { option in
            ChipPicker.Item(id: option, title: option,
                            selected: option == label)
        }, onSelect: { selection.wrappedValue = $0 })
    }
}

// MARK: - Image thumbnail (R4)

/// 图片缩略图：240×180 → 320×240，hover 浮现「点击放大」提示。
/// 独立 struct 承载 hover 态（父视图的函数无法持有 @State）。
struct AssistantImageThumbnail: View {
    let dataURL: String
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        if let image = NSImage(contentsOfDataURL: dataURL) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 320, maxHeight: 240)
                .clipShape(RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous))
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if hovering {
                        Label(PrototypeShell.text("Click to enlarge", "点击放大"),
                              systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(Airi.caption2Font)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.bottom, 8)
                            .allowsHitTesting(false)
                    }
                }
                .onHover { hovering = $0 }
                .onTapGesture(perform: onOpen)
                .accessibilityLabel(Text(L("Attached image")))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpen() }
        } else {
            Text(L("(unreadable image)"))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
        }
    }
}

/// Entrance for a newly appended message row: 4pt rise + fade, using the
/// shared `Airi.entranceCurve`. Only the newest message row gets it; existing
/// rows, activity groups and task cards keep their normal appearance.
private struct AssistantMessageEntrance: ViewModifier {
    let isLatestMessage: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .opacity(isLatestMessage && !appeared && !reduceMotion ? 0 : 1)
            .offset(y: isLatestMessage && !appeared && !reduceMotion ? 4 : 0)
            .onAppear {
                if isLatestMessage && !reduceMotion {
                    // Let the initial hidden state render once, then animate
                    // through the `.animation(..., value:)` below.
                    DispatchQueue.main.async { appeared = true }
                } else {
                    appeared = true
                }
            }
            .animation(isLatestMessage
                       ? Airi.motion(Airi.entranceCurve, reduceMotion: reduceMotion)
                       : nil,
                       value: appeared)
    }
}
