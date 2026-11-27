import SwiftUI
import MarkdownUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Transcript (real Brain engine, prototype styling)

extension AssistantView {

    var displayItems: [BrainResponseItem] { preview?.items ?? brain.items }
    var displayIsWorking: Bool { preview?.isWorking ?? brain.isRunning }
    var displayStreamingText: String { preview?.streamingText ?? brain.streamingText }
    var displayError: String? { preview.map(\.lastError) ?? brain.lastError }

    var transcript: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 14) {
                            if showsWelcome {
                                assistantWelcome
                            } else {
                                brainTranscript
                            }
                            Color.clear.frame(height: 1)
                                .id("brain-bottom")
                                .onAppear { autoFollow = true }
                                .onDisappear { autoFollow = false }
                        }
                        .frame(maxWidth: assistantColumnWidth)
                        .frame(minHeight: max(0, geometry.size.height - 40),
                               alignment: showsWelcome ? .center : .top)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                    }
                }
                if !autoFollow {
                    Button {
                        autoFollow = true
                        withAnimation(Airi.controlAnimation) {
                            proxy.scrollTo("brain-bottom", anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Airi.primary)
                            .background(Circle().fill(Airi.cardBackground))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, Airi.space3)
                    .padding(.bottom, Airi.space2)
                    .help(L("Back to bottom"))
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(Airi.controlAnimation, value: autoFollow)
            .onAppear { scrollProxy = proxy }
            .onChange(of: displayItems.count) { _, _ in scrollToLatest(proxy) }
            .onChange(of: displayStreamingText) { _, newValue in
                guard !newValue.isEmpty else { return }
                if autoFollow { proxy.scrollTo("brain-streaming", anchor: .bottom) }
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        guard autoFollow else { return }
        if let last = displayItems.indices.last {
            withAnimation(Airi.controlAnimation) {
                proxy.scrollTo("brain-\(last + 1)", anchor: .bottom)
            }
        }
    }

    private var showsWelcome: Bool {
        displayItems.isEmpty && displayStreamingText.isEmpty && displayError == nil && notices.isEmpty
            && !displayIsWorking && !store.scheduler.hasActive && store.scheduler.tasks.isEmpty
            && store.scheduler.pendingPerson.isEmpty
            && (preview != nil || TaskLedger.shared.unacknowledgedCount == 0)
    }

    @ViewBuilder
    private var brainTranscript: some View {
        if preview == nil, !TaskLedger.shared.unacknowledged().isEmpty {
            taskInboxBanner
        }
        ForEach(Array(displayItems.enumerated()), id: \.offset) { index, item in
            brainBubble(item, index: index)
                .id("brain-\(index + 1)")
        }
        if !store.scheduler.tasks.isEmpty {
            taskStripHeader
        }
        let visibleTasks = taskStripExpanded || store.scheduler.tasks.count < 2
            ? store.scheduler.tasks
            : store.scheduler.tasks.filter { store.scheduler.stage(of: $0) == .awaitingUser }
        ForEach(visibleTasks) { task in
            BrainTaskCard(
                task: task,
                stage: store.scheduler.stage(of: task),
                onCancel: { store.scheduler.cancelTask(id: task.id) }
            )
        }
        ForEach(store.scheduler.pendingPerson) { message in
            pendingPersonRow(message)
        }
        if !displayStreamingText.isEmpty {
            if displayIsWorking {
                streamingBubble(displayStreamingText)
                    .id("brain-streaming")
            } else {
                markdownBubble(displayStreamingText)
            }
        } else if displayIsWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(PrototypeShell.text("Thinking…", "正在思考…"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 0)
            }
            .padding(12)
            .id("brain-streaming")
        }
        if preview == nil, let toolLine = brain.lastToolLine, displayIsWorking {
            Text(toolLine)
                .font(Airi.monoCaption2Font)
                .foregroundStyle(Airi.neutral500)
                .id("brain-tool")
        }
        if let error = displayError {
            let cancelled = error == "cancelled"
            Label(cancelled ? L("Turn cancelled") : error,
                  systemImage: cancelled ? "stop.circle" : "exclamationmark.triangle.fill")
                .font(Airi.footnoteFont)
                .foregroundStyle(cancelled ? Airi.neutral500 : Airi.danger)
                .id("brain-error")
        }
        ForEach(notices) { item in
            noticeCard(item)
        }
    }

    @ViewBuilder
    private func brainBubble(_ item: BrainResponseItem, index: Int) -> some View {
        switch item {
        case .message(let role, let content):
            if role == "user" {
                userBubble(content, provenance: nil)
            } else {
                markdownBubble(content)
            }
        case .reasoning(let summary):
            reasoningBlock(summary, index: index)
        case .functionCall(let callID, let name, let arguments):
            toolCallChip(callID: callID, name: name, arguments: arguments)
        case .functionCallOutput(_, let output):
            toolResultBlock(output, isError: output.hasPrefix("error:"), index: index)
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
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.accentColor.opacity(0.92))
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

    private func markdownBubble(_ content: String) -> some View {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L("(empty response)") : content
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(preview == nil ? PetIdentity.name : "Moppet")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PrototypeShell.muted)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .buttonStyle(.plain)
                .help(PrototypeShell.text("Copy reply", "复制回答"))
                .accessibilityLabel(PrototypeShell.text("Copy reply", "复制回答"))
            }
            Markdown(text)
                .markdownTheme(.basic)
                .markdownTextStyle { FontSize(13) }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(PrototypeShell.surface)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func streamingBubble(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Markdown(text)
                .markdownTheme(.basic)
                .markdownTextStyle { FontSize(13) }
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(Airi.neutral400)
                        .frame(width: 4, height: 4)
                        .opacity(0.5)
                }
                Text(L("writing"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral400)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PrototypeShell.surface.opacity(0.8))
                .strokeBorder(Airi.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reasoningBlock(_ summary: String, index: Int) -> some View {
        let isExpanded = expandedReasoning.contains(index)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                if isExpanded { expandedReasoning.remove(index) }
                else { expandedReasoning.insert(index) }
            } label: {
                Label(L("Reasoning"), systemImage: "lightbulb")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral400)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                Text(summary)
                    .font(Airi.footnoteFont)
                    .foregroundStyle(Airi.neutral500)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolCallChip(callID: String, name: String, arguments: String) -> some View {
        let tool = AssistantToolProjection.presentation(
            callID: callID, items: displayItems,
            isWorking: displayIsWorking, lastError: displayError)
            ?? AssistantToolPresentation(callID: callID, name: name, arguments: arguments,
                                         output: nil, isWorking: false, lastError: nil)
        return HStack(spacing: 8) {
            Image(systemName: tool.status.symbol)
                .font(Airi.caption2Font)
            Text(name)
                .font(Airi.footnoteFont.weight(.medium))
                .foregroundStyle(PrototypeShell.ink)
            Text(tool.status.label)
                .font(Airi.caption2Font)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tool.status.tint)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(arguments)
    }

    private func toolResultBlock(_ output: String, isError: Bool, index: Int) -> some View {
        let isExpanded = expandedOutputs.contains(index)
        let interrupted = output.hasPrefix("error: task cancelled")
        return VStack(alignment: .leading, spacing: 3) {
            Label(interrupted ? PrototypeShell.text("Interrupted", "已中断")
                  : isError ? L("failed") : L("output"),
                  systemImage: interrupted ? "stop.circle" : isError ? "xmark.octagon" : "checkmark.circle")
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(interrupted ? PrototypeShell.muted : isError ? Airi.danger : Airi.success)
            if output.count > 120 || output.components(separatedBy: .newlines).count > 3 {
                Markdown(output)
                    .markdownTheme(.basic)
                    .markdownTextStyle {
                        FontSize(11)
                        ForegroundColor(interrupted ? PrototypeShell.muted : isError ? Airi.danger : Airi.neutral700)
                    }
                    .textSelection(.enabled)
                    .lineLimit(isExpanded ? nil : 3)
                Button {
                    if isExpanded { expandedOutputs.remove(index) }
                    else { expandedOutputs.insert(index) }
                } label: {
                    Text(isExpanded ? L("Show less") : L("Show more"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                }
                .buttonStyle(.plain)
            } else {
                Markdown(output)
                    .markdownTheme(.basic)
                    .markdownTextStyle {
                        FontSize(11)
                        ForegroundColor(interrupted ? PrototypeShell.muted : isError ? Airi.danger : Airi.neutral700)
                    }
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func planCard(_ steps: [BrainPlanStep]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(L("Plan"), systemImage: "list.clipboard")
                .font(Airi.cardTitleFont)
            ForEach(steps) { step in
                HStack(spacing: 6) {
                    Image(systemName: step.status == "completed" ? "checkmark.circle.fill"
                          : step.status == "in_progress" ? "arrow.right.circle.fill" : "circle")
                        .foregroundStyle(step.status == "completed" ? Airi.success : Airi.neutral400)
                    Text(step.step).font(Airi.captionFont)
                        .strikethrough(step.status == "completed")
                        .foregroundStyle(step.status == "completed" ? Airi.neutral500 : Airi.neutral900)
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
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Airi.neutral500)
                if let image = NSImage(contentsOfDataURL: dataURL) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous))
                        .onTapGesture { openImageDataURL(dataURL) }
                } else {
                    Text(L("(unreadable image)"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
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

    private func taskResultCard(taskID: String, title: String, status: String,
                                summary: String, usageTokens: Int?) -> some View {
        let ended = store.scheduler.recentEnded.first { $0.id == taskID }
        let isExpanded = expandedTaskResults.contains(taskID)
        let canExpand = summary.count > 160
        return VStack(alignment: .leading, spacing: 5) {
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
                        .foregroundStyle(Airi.neutral400)
                        .monospacedDigit()
                }
            }
            Markdown(summary)
                .markdownTheme(.basic)
                .markdownTextStyle {
                    FontSize(12)
                    ForegroundColor(Airi.neutral700)
                }
                .lineLimit(isExpanded ? nil : 6)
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
        .padding(10)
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
                            .foregroundStyle(Airi.neutral400)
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
                        .foregroundStyle(Airi.neutral400)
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
                        inputFocused = true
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
            if !chatSlashMatches.isEmpty { slashPalette(workspaceMode: false) }
            if !attachments.isEmpty { attachmentChips }
            TextField(PrototypeShell.text("Message the assistant…", "向助手发送消息…"),
                      text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Airi.bodyFont)
                .lineLimit(1...3)
                .padding(.horizontal, 2)
                .focused($inputFocused)
                .accessibilityLabel(Text(PrototypeShell.text("Message", "消息")))
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    sendChat()
                    return .handled
                }
                .onSubmit { sendChat() }
            chatAgentControlsRow
            capabilitiesRow(workspaceMode: false)
            HStack(spacing: 10) {
                if displayIsWorking || (!displayIsWorking && preview == nil
                    && !store.scheduler.pendingPerson.isEmpty) {
                    Button {
                        guard preview == nil else { return }
                        store.scheduler.resumeTasksAcrossSessions()
                        if brain.isRunning { brain.cancel() }
                    } label: {
                        Label(PrototypeShell.text("Stop", "停止"), systemImage: "stop.fill")
                            .font(Airi.footnoteFont.weight(.medium))
                            .foregroundStyle(PrototypeShell.danger)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 30)
                            .background(assistantControlFill, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(PrototypeShell.text(
                        "Stop this conversation and its queued follow-ups; parallel tasks continue",
                        "停止当前对话及其排队追问；并行任务继续运行"))
                }
                Spacer(minLength: 8)
                Button { pickImageAttachment() } label: {
                    Image(systemName: "paperclip")
                        .font(Airi.footnoteFont)
                        .foregroundStyle(PrototypeShell.muted)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(attachments.count >= 4)
                .help(L("Attach image (or drag & drop / paste)"))
                .accessibilityLabel(Text(PrototypeShell.text("Attach image", "添加图片")))
                chatSendButton
            }
            if !chatSettings.isConfigured {
                Text(chatComposerHint)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(assistantComposerFill,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(assistantComposerBorder, lineWidth: 1)
                .allowsHitTesting(false)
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

    private var chatSendButton: some View {
        assistantAction("assistant.chat.send", action: sendChat) {
            PrototypeIcon(name: .send, size: 16)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(canSendChat ? Airi.actionBlue : Airi.neutral500, in: Circle())
                .contentShape(Circle())
        }
        .disabled(!canSendChat)
        .help(L("Send"))
        .accessibilityLabel(L("Send"))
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
                return AssistantWorkConfiguration()
            }
            return previewWorkConfigurations[conversationID] ?? AssistantWorkConfiguration()
        }
        if let conversation = wsStore.activeConversation,
           let saved = AssistantWorkPresentationStore.load(conversationID: conversation.id) {
            return saved
        }
        return AssistantWorkConfiguration()
    }

    func restoreWorkConfiguration(for conversationID: String?) {
        if preview != nil {
            workConfiguration = conversationID.flatMap { previewWorkConfigurations[$0] }
                ?? AssistantWorkConfiguration()
            captureNavigation()
            return
        }
        workConfiguration = conversationID.flatMap {
            AssistantWorkPresentationStore.load(conversationID: $0)
        } ?? AssistantWorkConfiguration()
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
        guard let conversation = wsStore.activeConversation else {
            captureNavigation()
            return
        }
        AssistantWorkPresentationStore.save(configuration, conversationID: conversation.id)
        captureNavigation()
    }

    private var chatComposerHint: String {
        if !chatSettings.isConfigured {
            return PrototypeShell.text(
                "Configure a model in Settings → AI Provider. Local /commands remain available.",
                "请在设置 → AI 服务商中配置模型；本地 /命令仍可使用。")
        }
        return PrototypeShell.text(
            "Normal chat uses tools within the sandbox and approvals · ⌘ / Ctrl + Enter to send",
            "普通聊天使用沙盒与审批约束下的工具 · ⌘ / Ctrl + Enter 发送")
    }

    // MARK: - Composer control rows (prototype agent + capability rows)

    @ViewBuilder
    var chatAgentControlsRow: some View {
        HStack(spacing: 6) {
            chatModelMenu
            Spacer(minLength: 0)
            Button {
                showingAgentSettings.toggle()
            } label: {
                PrototypeIcon(name: .settings, size: 13)
                    .foregroundStyle(PrototypeShell.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(PrototypeShell.text("Chat model and sandbox settings", "Chat 模型与沙盒设置"))
            .accessibilityLabel(PrototypeShell.text("Chat model and sandbox settings", "Chat 模型与沙盒设置"))
            .popover(isPresented: $showingAgentSettings, arrowEdge: .top) { agentSettings }
        }
        .padding(4)
        .background(assistantControlFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    func agentControlsRow(workspaceMode: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 10) {
                if workspaceMode {
                    workModelMenu
                    workReasoningControl
                    Button(action: openWorkRootPanel) {
                        Label(PrototypeShell.text("Add folder", "添加目录"), systemImage: "folder.badge.plus")
                            .font(Airi.captionFont)
                            .foregroundStyle(PrototypeShell.muted)
                            .padding(.horizontal, 6)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(wsStore.activeProject == nil)
                    .help(PrototypeShell.text("Grant another real project directory", "授权另一个真实项目目录"))
                }
            }
        }
        .padding(4)
        .background(assistantControlFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    private var workModelMenu: some View {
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

    private var workReasoningControl: some View {
        Button {} label: {
            HStack(spacing: 4) {
                Text(PrototypeShell.text("Reasoning", "推理"))
                Text(PrototypeShell.text("Provider default", "服务商默认"))
                PrototypeIcon(name: .chevrondown, size: 10)
            }
            .font(Airi.captionFont).foregroundStyle(PrototypeShell.muted)
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(true)
        .help("当前模型接口未提供推理档位")
        .accessibilityHint("当前模型接口未提供推理档位")
    }

    private var modelMenu: some View { chatModelMenu }

    @ViewBuilder
    private func reasoningMenu(workspaceMode: Bool) -> some View {
        if workspaceMode { workReasoningControl }
        else {
            Button {} label: {
                HStack(spacing: 4) {
                    Text(PrototypeShell.text("Reasoning", "推理"))
                    Text(PrototypeShell.text("Provider default", "服务商默认"))
                }
                .font(Airi.captionFont).foregroundStyle(PrototypeShell.muted)
            }
            .buttonStyle(.plain)
            .disabled(true)
            .help("当前模型接口未提供推理档位")
            .accessibilityHint("当前模型接口未提供推理档位")
        }
    }

    /// 原型 cap-composer 行：Skill 选择 / MCP 工具选择 / 连接计数 / 管理能力。
    @ViewBuilder
    func capabilitiesRow(workspaceMode: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 10) {
                skillMenu(workspaceMode: workspaceMode)
                mcpMenu(workspaceMode: workspaceMode)
                HStack(spacing: 4) {
                    Text("MCP \(mcp.connectedCount) 已连接")
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .help(PrototypeShell.text("Connect servers in Skills & MCP", "在 Skills 与 MCP 页连接服务器"))
                Button {
                    page = .capabilities
                } label: {
                    Text(PrototypeShell.text("Manage capabilities", "管理能力"))
                        .font(Airi.captionFont.weight(.medium))
                        .foregroundStyle(Airi.primary)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func skillMenu(workspaceMode: Bool) -> some View {
        ChipPicker(label: {
            AnyView(HStack(spacing: 4) {
                PrototypeIcon(name: .code, size: 12)
                    .foregroundStyle(PrototypeShell.muted)
                Text(selectedSkillTitle(workspaceMode))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.ink)
                    .lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle()))
        }, items: [ChipPicker.Item(
            id: "", title: PrototypeShell.text("No skill", "不使用 Skill"),
            selected: chatSelectionKey(workspaceMode).isEmpty)]
            + skills.skills.filter { $0.enabled }.map { skill in
                let allowed = skill.allowed(inWorkspace: workspaceMode)
                return ChipPicker.Item(
                    id: skill.id,
                    title: skill.name + (skill.isWorkspaceOnly ? " · Workspace" : ""),
                    selected: chatSelectionKey(workspaceMode) == skill.id,
                    disabled: !allowed)
            },
        onSelect: { id in
            if id.isEmpty {
                setSelection(workspaceMode: workspaceMode) { $0.skillID = "" }
            } else {
                setSelection(workspaceMode: workspaceMode) { $0.skillID = id }
            }
        })
        .help(workspaceMode
              ? PrototypeShell.text(
                    "The selected skill is saved with this Work conversation but is not applied by the live Work runtime yet.",
                    "所选 Skill 会保存到此 Work 会话，但目前不会应用于真实 Work 运行时。")
              : PrototypeShell.text("Pick a reusable skill", "选择可复用技能"))
    }

    private func mcpMenu(workspaceMode: Bool) -> some View {
        var items: [ChipPicker.Item] = [ChipPicker.Item(
            id: "", title: PrototypeShell.text("MCP tools unavailable in Work", "Work 暂不支持 MCP 工具"),
            selected: true, disabled: true)]
        if !workspaceMode {
            items = [ChipPicker.Item(
                id: "", title: PrototypeShell.text("MCP · Workspace only", "MCP · 仅 Workspace"),
                selected: true, disabled: true)]
        }
        return ChipPicker(label: {
            AnyView(HStack(spacing: 4) {
                PrototypeIcon(name: .box, size: 12)
                    .foregroundStyle(PrototypeShell.muted)
                Text(mcpMenuTitle(workspaceMode))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle()))
        }, items: items, onSelect: { _ in })
        .disabled(true)
        .help(workspaceMode
              ? PrototypeShell.text("Work tasks cannot execute MCP tools yet.", "Work 任务目前不能执行 MCP 工具。")
              : PrototypeShell.text("MCP tools are unavailable in Chat.", "Chat 中不可使用 MCP 工具。"))
    }


    // MARK: - Selection helpers

    private func setSelection(workspaceMode: Bool, _ mutate: (inout CapabilitySelection) -> Void) {
        if workspaceMode {
            guard let conversation = wsStore.activeConversation,
                  let project = wsStore.activeProject else { return }
            wsStore.mutateConversation(conversation.id, in: project.id) {
                mutate(&$0.capabilitySelection)
            }
        } else {
            mutate(&chatSelection)
        }
    }

    private func chatSelectionKey(_ workspaceMode: Bool) -> String {
        workspaceMode
            ? (wsStore.activeConversation?.capabilitySelection.skillID ?? "")
            : chatSelection.skillID
    }

    private func selectedSkillTitle(_ workspaceMode: Bool) -> String {
        let id = chatSelectionKey(workspaceMode)
        guard let skill = skills.skill(id), skill.enabled else {
            return PrototypeShell.text("No skill", "不使用 Skill")
        }
        if !skill.allowed(inWorkspace: workspaceMode) {
            return PrototypeShell.text("Previous skill out of scope", "原 Skill 已停用或超出范围")
        }
        return skill.name
    }

    private func mcpMenuTitle(_ workspaceMode: Bool) -> String {
        workspaceMode
            ? PrototypeShell.text("MCP unavailable", "MCP 暂不可用")
            : "MCP · \(PrototypeShell.text("Workspace only", "仅 Workspace"))"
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
        let skill = skills.skill(chatSelection.skillID)
        let allowedSkill = skill.flatMap { $0.allowed(inWorkspace: false) ? $0 : nil }
        let instructions = allowedSkill.map {
            "本次回复请遵循已选技能「\($0.name)」的指令：\($0.instructions)"
        }
        draft = ""
        attachments = []
        lastChatProvenance = CapabilitySnapshot(
            modeIsWorkspace: false, skill: allowedSkill, tools: []).provenance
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
        inputFocused = true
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
        let parts = raw.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
        let feedback: (String, String) -> Void = workspaceMode ? addWorkNotice : notice
        guard parts.count == 2 else {
            feedback("info.circle", workspaceMode ? PrototypeShell.text(
                "Pick a skill in the selector, or type /skill clear-writing. Work saves this selection only; the live runtime does not apply skill instructions yet.",
                "请在选择器中选择技能，或输入 /skill clear-writing。Work 仅保存选择，真实运行时暂不应用 Skill 指令。") : PrototypeShell.text(
                "Pick a skill in the selector, or type /skill clear-writing.",
                "请在 Skill 选择器选择技能；或输入 /skill clear-writing。"))
            return
        }
        let command = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let skill = skills.skills.first(where: {
            $0.command.caseInsensitiveCompare(command) == .orderedSame
                || $0.id.caseInsensitiveCompare(command) == .orderedSame
        }), skill.allowed(inWorkspace: workspaceMode) else {
            feedback("exclamationmark.triangle", PrototypeShell.text(
                "This skill is disabled or unavailable in this mode.",
                "此 Skill 未启用或不适用于当前模式。"))
            return
        }
        setSelection(workspaceMode: workspaceMode) { $0.skillID = skill.id }
        if workspaceMode {
            addWorkNotice("wand", PrototypeShell.text(
                "Selected \(skill.name) for this Work conversation. Selection is saved only; the live Work runtime does not apply skill instructions yet.",
                "已为当前 Work 对话选择 \(skill.name)。仅保存选择，真实 Work 运行时暂不应用 Skill 指令。"))
        }
        inputFocused = true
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
                    inputFocused = true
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
        .overlay(alignment: .bottom) {
            Rectangle().fill(assistantHairline).frame(height: 1).allowsHitTesting(false)
        }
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
        case .untrusted: PrototypeShell.text("Ask always", "每次询问")
        case .onRequest: PrototypeShell.text("On request", "按需审批")
        case .never: PrototypeShell.text("Never ask (auto-run)", "从不询问（自动执行）")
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
                ForEach(BrainApprovalPolicy.allCases) { policy in
                    Text(approvalLabel(policy)).tag(policy)
                }
            }
            .help(PrototypeShell.text(
                "Always ask · Let the model request approval · Never ask (auto-run)",
                "每次询问 · 由模型申请审批 · 从不询问（自动执行）"))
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
                    ForEach(BrainApprovalPolicy.allCases) { policy in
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
