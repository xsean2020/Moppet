import SwiftUI

/// Status-only presentation. All readings and histories come from the existing
/// engine; this layer never samples hardware or invents missing measurements.
struct StatusDashboardContent: View {
    let engine: StatusEngine
    @Binding var selectedMetric: StatusQuadrant?
    let killFeedback: String?
    let isProbe: Bool
    let onKill: (SystemStatus.ProcessEntry) -> Void
    var onAnalyzeDisk: (() -> Void)? = nil

    @FocusState private var focusedMetric: StatusQuadrant?
    @State private var hoveredMetric: StatusQuadrant?
    @State private var showingExplanation = false
    @State private var inspectedProcess: SystemStatus.ProcessEntry?
    @State private var columnWidth: CGFloat = 760
    @State private var awaitingMetricRefresh = false
    @State private var awaitingProcessRefresh = false

    private var snapshot: StatusSample { engine.sample }
    private var hasSample: Bool { snapshot.availability.hasSample }
    private var networkAvailable: Bool {
        hasSample && snapshot.availability.networkRates
            && StatusDashboardFormat.validRate(snapshot.network.rateIn)
            && StatusDashboardFormat.validRate(snapshot.network.rateOut)
    }
    private var ioAvailable: Bool {
        hasSample && snapshot.availability.diskIO
            && StatusDashboardFormat.validRate(snapshot.diskReadRate)
            && StatusDashboardFormat.validRate(snapshot.diskWriteRate)
    }
    private var partiallyAvailable: Bool {
        guard hasSample else { return false }
        let availability = snapshot.availability
        return !available(.cpu) || !available(.memory) || !available(.disk)
            || !ioAvailable || !availability.networkTotals || !networkAvailable
            || !availability.battery || (snapshot.battery.present && !available(.battery))
    }

    var body: some View {
        VStack(spacing: 12) {
            toolbar
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                     count: columnWidth >= 470 ? 2 : 1), spacing: 10) {
                ForEach(StatusQuadrant.allCases) { metric in
                    metricCard(metric)
                }
            }
            networkStrip
            if let selectedMetric { detailPanel(selectedMetric) }
            processTable
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { columnWidth = geometry.size.width }
                    .onChange(of: geometry.size.width) { _, width in columnWidth = width }
            }
        }
        .onChange(of: engine.sample.timestamp) { _, _ in
            awaitingMetricRefresh = false
        }
        .onChange(of: engine.processes.map(\.id)) { _, _ in
            awaitingProcessRefresh = false
        }
        .onChange(of: engine.paused) { _, paused in
            if paused {
                awaitingMetricRefresh = false
                awaitingProcessRefresh = false
            }
        }
        .onExitCommand {
            if let metric = selectedMetric { closeDetail(metric) }
        }
        .sheet(isPresented: $showingExplanation) { explanation }
        .sheet(item: $inspectedProcess) { process in processDetail(process) }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                sampleState
                Spacer(minLength: 8)
                toolbarActions
            }
            VStack(alignment: .leading, spacing: 8) {
                sampleState
                toolbarActions
            }
        }
    }

    private var sampleState: some View {
        Label {
            Text(isProbe ? StatusDashboardCopy.text("Render probe sample", "渲染探针样本")
                 : !hasSample ? StatusDashboardCopy.text("Waiting for samples…", "等待采样…")
                 : engine.paused ? StatusDashboardCopy.text("Sampling paused while hidden", "窗口隐藏时暂停采样")
                 : partiallyAvailable ? StatusDashboardCopy.text("Partially available · missing readings show —", "部分可用 · 缺失读数显示 —")
                 : StatusDashboardCopy.text("Live samples · select a card for details", "实时采样 · 点按卡片查看详情"))
        } icon: {
            Image(systemName: hasSample ? "waveform.path" : "clock")
        }
        .font(Airi.captionFont)
        .foregroundStyle(Airi.neutral500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            // 工具栏动作统一走 AiriButton 的 ghost 档：系统 `.bordered` 在这
            // 一版 macOS 上是一枚 14pt 高的灰胶囊，和页面里其它自绘按钮
            // 的字号、圆角、悬停反馈都对不上。
            AiriButton(title: StatusDashboardCopy.text("Metric guide", "指标说明"),
                       variant: .ghost) {
                showingExplanation = true
            }
            AiriButton(title: awaitingMetricRefresh || awaitingProcessRefresh
                       ? StatusDashboardCopy.text("Refreshing…", "等待更新…")
                       : StatusDashboardCopy.text("Refresh", "刷新"),
                       icon: "arrow.clockwise",
                       variant: .ghost,
                       disabled: engine.paused || isProbe
                                 || awaitingMetricRefresh || awaitingProcessRefresh) {
                // The engine's automatic task is the only sampling lane.
                // A refresh joins its next publications instead of invoking
                // sampleNow(), which races the provider's delta state.
                awaitingMetricRefresh = true
                awaitingProcessRefresh = !engine.processes.isEmpty
                engine.start() // Idempotent; also recovers a stopped sampler.
            }
            .help(StatusDashboardCopy.text("Wait for the next automatic metric and process samples without starting a second sampler", "等待下一轮自动指标与进程采样，不启动额外采样任务"))
        }
    }

    private func available(_ metric: StatusQuadrant) -> Bool {
        guard hasSample else { return false }
        switch metric {
        case .cpu:
            return snapshot.availability.cpu && snapshot.cpu.cores > 0
                && StatusDashboardFormat.validFraction(snapshot.cpu.usage)
        case .memory:
            return snapshot.availability.memory && snapshot.memory.totalBytes > 0 && snapshot.memory.usedBytes >= 0
                && StatusDashboardFormat.validFraction(snapshot.memory.pressure)
        case .disk: return snapshot.availability.diskCapacity && snapshot.disk.totalBytes > 0
        case .battery:
            return snapshot.availability.battery && snapshot.battery.present
                && StatusDashboardFormat.validFraction(snapshot.battery.percentage)
        }
    }

    private func value(_ metric: StatusQuadrant) -> String {
        guard available(metric) else { return "—" }
        switch metric {
        case .cpu: return StatusDashboardFormat.percent(snapshot.cpu.usage)
        case .memory: return StatusDashboardFormat.percent(snapshot.memory.pressure)
        case .disk: return StatusDashboardFormat.percent(snapshot.disk.usedFraction)
        case .battery: return StatusDashboardFormat.percent(snapshot.battery.percentage)
        }
    }

    private func hint(_ metric: StatusQuadrant) -> String {
        guard hasSample else { return StatusDashboardCopy.text("Not sampled yet", "尚未采样") }
        guard available(metric) else {
            if metric == .battery && snapshot.availability.battery && !snapshot.battery.present {
                return L("No battery")
            }
            if metric == .disk && ioAvailable {
                return StatusDashboardCopy.text("Capacity unavailable · I/O available", "容量不可用 · I/O 可用")
            }
            return StatusDashboardCopy.text("Data unavailable", "数据不可用")
        }
        switch metric {
        case .cpu: return StatusDashboardCopy.text("Up to 2 minutes", "最近最多 2 分钟")
        case .memory: return "\(snapshot.memory.usedBytes.bytesFormatted) / \(snapshot.memory.totalBytes.bytesFormatted)"
        case .disk: return "\(snapshot.disk.usedBytes.bytesFormatted) / \(snapshot.disk.totalBytes.bytesFormatted)"
        case .battery: return batteryState
        }
    }

    private var batteryState: String {
        let battery = snapshot.battery
        if battery.charging { return L("Charging") }
        if battery.full { return L("Fully charged") }
        if battery.plugged { return L("AC power") }
        return L("On battery")
    }

    private func histories(_ metric: StatusQuadrant) -> [[Double]] {
        guard metric == .disk ? ioAvailable : available(metric) else { return [] }
        switch metric {
        case .cpu: return [engine.cpuHistory.snapshot]
        case .memory: return [engine.memoryHistory.snapshot]
        case .battery: return [engine.batteryHistory.snapshot]
        case .disk:
            guard ioAvailable else { return [] }
            return [StatusDashboardFormat.linearRates(engine.diskReadHistory.snapshot),
                    StatusDashboardFormat.linearRates(engine.diskWriteHistory.snapshot)]
        }
    }

    private func metricLabelColor(_ metric: StatusQuadrant) -> Color {
        guard available(metric) else { return Airi.neutral500 }
        switch metric {
        case .cpu: return Airi.primary600
        case .memory: return Airi.dynamicColor(light: "#7C3AED", dark: "#A78BFA")
        case .disk: return Airi.warningStrong
        case .battery: return Airi.successStrong
        }
    }

    private func metricCard(_ metric: StatusQuadrant) -> some View {
        let series = histories(metric)
        let colors = metric == .disk
            ? [metric.tint, metric.tint.opacity(0.62)]
            : [metric.tint]
        let ceiling = metric == .disk ? StatusDashboardFormat.ceiling(series, minimum: 10_000_000) : 100
        let expanded = selectedMetric == metric
        return Button {
            selectedMetric = expanded ? nil : metric
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(metric.title, systemImage: metric.icon)
                        .font(Airi.captionFont.weight(.medium))
                        .foregroundStyle(metricLabelColor(metric))
                    Text(value(metric))
                        .font(.system(size: 27, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .airiAnimation(Airi.controlAnimation, value: value(metric))
                        .foregroundStyle(Airi.neutral950)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(hint(metric))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    StatusDashboardTrace(series: series, colors: colors, ceiling: ceiling,
                                         fillPrimary: true)
                        .frame(height: 44)
                    Text(metric == .disk
                         ? StatusDashboardCopy.text("Read / write", "读 / 写") + " · 0–\(StatusDashboardFormat.rate(ceiling))/s"
                         : StatusDashboardCopy.text("0–100% · up to 2 min", "0–100% · 最多 2 分钟"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                        .fixedSize(horizontal: false, vertical: true)
                    if series.isEmpty {
                        Text(StatusDashboardCopy.text("No trend samples", "暂无趋势样本"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StatusDashboardCardStyle(tint: available(metric) ? metric.tint : Airi.neutral500, selected: expanded,
                                              emphasized: hoveredMetric == metric))
        .onHover { hovering in hoveredMetric = hovering ? metric : nil }
        .focused($focusedMetric, equals: metric)
        .onKeyPress(.return, phases: .down) { _ in
            selectedMetric = selectedMetric == metric ? nil : metric
            return .handled
        }
        .accessibilityLabel(Text("\(metric.title), \(value(metric)), \(hint(metric))"))
        .accessibilityValue(Text(expanded ? StatusDashboardCopy.text("Expanded", "已展开") : StatusDashboardCopy.text("Collapsed", "已收起")))
        .accessibilityHint(Text(StatusDashboardCopy.text("Press Space or Return to toggle details", "按空格或回车展开或收起详情")))
        .accessibilityIdentifier("status.metric.\(String(describing: metric))")
    }

    private var networkStrip: some View {
        let series = networkAvailable
            ? [StatusDashboardFormat.linearRates(engine.netDownHistory.snapshot),
               StatusDashboardFormat.linearRates(engine.netUpHistory.snapshot)] : []
        let ceiling = StatusDashboardFormat.ceiling(series, minimum: 65_536)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    networkRates
                    networkChart(series, ceiling: ceiling).frame(minWidth: 130)
                }
                VStack(alignment: .leading, spacing: 8) {
                    networkRates
                    networkChart(series, ceiling: ceiling)
                }
            }
            if networkAvailable, let activity = StatusEngine.referenceBandwidthActivity(snapshot) {
                HStack(spacing: 8) {
                    Text(StatusDashboardCopy.text("Configured bandwidth", "已配置参考带宽"))
                    ProgressView(value: activity).frame(maxWidth: 140)
                    Text(StatusDashboardFormat.percent(activity))
                }
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(StatusDashboardSurface())
        .accessibilityIdentifier("status.network")
    }

    private var networkRates: some View {
        HStack(spacing: 12) {
            Label(L("Network"), systemImage: "network")
                .foregroundStyle(Airi.neutral500)
            VStack(alignment: .leading, spacing: 3) {
                Text("↓ \(networkAvailable ? StatusDashboardFormat.rate(snapshot.network.rateIn) + "/s" : "—")")
                    .foregroundStyle(networkAvailable ? Airi.successStrong : Airi.neutral500)
                Text("↑ \(networkAvailable ? StatusDashboardFormat.rate(snapshot.network.rateOut) + "/s" : "—")")
                    .foregroundStyle(networkAvailable ? Airi.warningStrong : Airi.neutral500)
            }
            .monospacedDigit()
            .accessibilityLabel(Text(StatusDashboardCopy.text("Download / upload", "下载 / 上传")))
            if networkAvailable {
                Circle()
                    .fill(Airi.chartGreen.opacity(0.3 + 0.7 * StatusEngine.activityBrightness(snapshot)))
                    .frame(width: 5, height: 5)
                    .help(StatusDashboardCopy.text("Traffic activity; not a bandwidth percentage", "流量活动提示，不表示带宽百分比"))
                    .accessibilityHidden(true)
            }
        }
        .font(Airi.captionFont.weight(.medium))
        .foregroundStyle(Airi.neutral950)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func networkChart(_ series: [[Double]], ceiling: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            StatusDashboardTrace(series: series,
                                 colors: [Airi.chartGreen, Airi.chartAmber],
                                 ceiling: ceiling,
                                 fillPrimary: true)
                .frame(height: 28)
            Text((networkAvailable ? StatusDashboardCopy.text("↓ Download / ↑ Upload", "↓ 下载 / ↑ 上传")
                        : StatusDashboardCopy.text("No network samples", "暂无网络样本"))
                 + " · " + StatusDashboardCopy.text("up to 60 s", "最多 60 秒")
                 + " · 0–\(StatusDashboardFormat.rate(ceiling))/s")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailPanel(_ metric: StatusQuadrant) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label(metric.title, systemImage: metric.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(metricLabelColor(metric))
                Spacer()
                Button { closeDetail(metric) } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(StatusDashboardCopy.text("Close details (Escape)", "收起详情（Esc）"))
                .accessibilityLabel(Text(StatusDashboardCopy.text("Close details", "收起详情")))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if available(metric) || metric == .disk {
                detailRows(metric).padding(.vertical, 7)
            } else if metric == .battery && snapshot.availability.battery && !snapshot.battery.present {
                Text(L("This Mac has no battery"))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
                    .padding(12)
            } else {
                Text(hint(metric) + " · " + StatusDashboardCopy.text("Unavailable does not mean 0%.", "不可用不表示使用率为 0%。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
                    .padding(12)
            }
        }
        .background(StatusDashboardSurface())
        .accessibilityIdentifier("status.detail")
    }

    @ViewBuilder private func detailRows(_ metric: StatusQuadrant) -> some View {
        switch metric {
        case .cpu:
            detailRow(L("Current usage"), value(.cpu))
            detailRow(StatusDashboardCopy.text("User / system share of busy time", "用户态 / 系统态占忙碌时间"),
                      "\(StatusDashboardFormat.percent(snapshot.cpu.userShare)) / \(StatusDashboardFormat.percent(snapshot.cpu.systemShare))")
            detailRow(StatusDashboardCopy.text("User / system usage", "用户态 / 系统态使用率"),
                      "\(StatusDashboardFormat.percent(snapshot.cpu.usage * snapshot.cpu.userShare)) / \(StatusDashboardFormat.percent(snapshot.cpu.usage * snapshot.cpu.systemShare))")
            detailRow(L("Cores"), "\(snapshot.cpu.cores)")
            detailRow(StatusDashboardCopy.text("Sample window · min–max · average", "采样窗口 · 最小–最大 · 均值"), StatusDashboardFormat.stats(engine.cpuHistory.snapshot))
        case .memory:
            detailRow(L("Used memory"), hint(.memory))
            detailRow(StatusDashboardCopy.text("Free + inactive memory", "空闲 + 非活跃内存"), snapshot.memory.freeBytes.bytesFormatted)
            detailRow(L("Compressed memory"), snapshot.memory.compressedBytes.bytesFormatted)
            detailRow(StatusDashboardCopy.text("Used / total ratio", "已用 / 总量比例"), value(.memory))
            detailRow(StatusDashboardCopy.text("Sample window · min–max · average", "采样窗口 · 最小–最大 · 均值"), StatusDashboardFormat.stats(engine.memoryHistory.snapshot))
            detailNote(StatusDashboardCopy.text("Used = active + wired + compressed − purgeable. This ratio is not macOS memory pressure. Free + inactive is reported by the provider, not total minus used.", "已用 = 活跃 + 有线 + 压缩 − 可清除。此比例并非 macOS 内存压力；空闲 + 非活跃直接来自采样器，并非总量减已用。"))
        case .disk:
            detailRow(L("Volume"), available(.disk) ? snapshot.disk.volumeName : "—")
            detailRow(L("Total capacity"), available(.disk) ? snapshot.disk.totalBytes.bytesFormatted : "—")
            detailRow(L("Used capacity"), available(.disk) ? snapshot.disk.usedBytes.bytesFormatted : "—")
            detailRow(L("Available capacity"), available(.disk) ? snapshot.disk.freeBytes.bytesFormatted : "—")
            detailRow(L("Disk I/O"), ioAvailable
                      ? "↓ \(StatusDashboardFormat.rate(snapshot.diskReadRate))/s · ↑ \(StatusDashboardFormat.rate(snapshot.diskWriteRate))/s"
                      : "—")
            detailNote(StatusDashboardCopy.text("The headline shows capacity used. The chart shows read / write throughput; dashed means write. The linear scale expands for peaks and is labeled on the card.", "大号数值为容量使用率；曲线为读 / 写吞吐，虚线为写入。线性刻度随峰值扩展，并标注在卡片上。"))
            Button(StatusDashboardCopy.text("Disk analysis", "磁盘分析")) { onAnalyzeDisk?() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(onAnalyzeDisk == nil)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .accessibilityIdentifier("status.disk.analyze")
        case .battery:
            detailRow(L("Current charge"), value(.battery))
            detailRow(L("Charge state"), batteryState)
            detailRow(L("Power source"), snapshot.battery.plugged ? L("AC power") : L("Battery power"))
            detailRow(StatusDashboardCopy.text("Sample window · min–max · average", "采样窗口 · 最小–最大 · 均值"), StatusDashboardFormat.stats(engine.batteryHistory.snapshot))
        }
        detailRow(StatusDashboardCopy.text("Snapshot time", "快照时间"), hasSample
                  ? L10n.date(snapshot.timestamp, dateStyle: .none, timeStyle: .medium) : "—")
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).foregroundStyle(Airi.neutral500)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(Airi.neutral950)
                .monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(Airi.captionFont)
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func detailNote(_ text: String) -> some View {
        Text(text).font(Airi.footnoteFont).foregroundStyle(Airi.neutral500)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func closeDetail(_ metric: StatusQuadrant) {
        selectedMetric = nil
        focusedMetric = metric
    }

    private var processTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label(L("Top processes"), systemImage: "list.bullet.rectangle")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                Text("\(engine.processes.count)").font(Airi.captionFont).monospacedDigit()
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
            detailNote(isProbe ? StatusDashboardCopy.text("Probe rows · process actions disabled", "探针进程行 · 已禁用进程操作")
                       : StatusDashboardCopy.text("CPU sorted · refreshed every 2 s · CPU is a lifetime average; memory is resident / physical RAM. Unreadable task metrics are reported as 0 by the provider.", "按 CPU 排序 · 每 2 秒更新 · CPU 为进程生存期均值，内存为驻留 / 物理内存。采样器将无法读取的任务指标报告为 0。"))
            Divider()
            if engine.processes.isEmpty {
                detailNote(StatusDashboardCopy.text("No readable process samples yet. Refresh to retry.", "暂无可读取的进程样本，可重新采样重试。"))
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Text("PID").frame(width: 62, alignment: .leading)
                            Text(L("Process")).frame(maxWidth: .infinity, alignment: .leading)
                            Text("CPU").frame(width: 66, alignment: .trailing)
                            Text(L("Memory")).frame(width: 66, alignment: .trailing)
                            Color.clear.frame(width: 54, height: 1)
                        }
                        .font(Airi.footnoteFont).foregroundStyle(Airi.neutral500)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Airi.neutral100.opacity(0.5))
                        ForEach(Array(engine.processes.enumerated()), id: \.element.pid) { index, entry in
                            if index > 0 { Divider() }
                            processRow(entry)
                        }
                    }
                    .frame(width: max(480, columnWidth))
                }
            }
            if let killFeedback { detailNote(killFeedback).padding(.vertical, 4) }
        }
        .background(StatusDashboardSurface())
        .accessibilityIdentifier("status.processes")
    }

    private func processRow(_ entry: SystemStatus.ProcessEntry) -> some View {
        HStack(spacing: 10) {
            Text("\(entry.pid)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Airi.neutral500)
                .frame(width: 62, alignment: .leading)
            Button { inspectedProcess = entry } label: {
                Text(entry.command).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Airi.neutral950)
            .help(entry.command)
            Text(StatusDashboardFormat.processPercent(entry.cpu))
                .foregroundStyle(entry.cpu > 50 ? Airi.danger : Airi.neutral950)
                .frame(width: 66, alignment: .trailing)
            Text(StatusDashboardFormat.processPercent(entry.mem))
                .foregroundStyle(Airi.neutral500)
                .frame(width: 66, alignment: .trailing)
            HStack(spacing: 6) {
                Button { inspectedProcess = entry } label: {
                    Image(systemName: "info.circle").frame(width: 22, height: 22)
                }
                .accessibilityLabel(Text(StatusDashboardCopy.text("Details for ", "查看进程详情：") + entry.command))
                // ProcessEntry does not carry a kernel process incarnation.
                // A PID/path match cannot prove this is still the sampled
                // process, so this presentation exposes no signal action.
                Button {} label: {
                    Image(systemName: "xmark.octagon").frame(width: 22, height: 22)
                }
                .foregroundStyle(Airi.neutral500)
                .disabled(true)
                .help(StatusDashboardCopy.text("Termination unavailable: this sample has no verifiable process identity", "无法终止：此快照不含可核验的进程身份"))
                .accessibilityLabel(Text(StatusDashboardCopy.text("Termination unavailable", "无法终止进程") + " · \(entry.command) · PID \(entry.pid)"))
            }
            .buttonStyle(.borderless)
            .frame(width: 54)
        }
        .font(Airi.captionFont).monospacedDigit()
        .padding(.horizontal, 12).padding(.vertical, 5)
    }

    private func processDetail(_ entry: SystemStatus.ProcessEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry.command).font(.headline).textSelection(.enabled)
            Text(StatusDashboardCopy.text("Captured process sample", "已捕获的进程快照"))
                .font(.caption).foregroundStyle(Airi.neutral500)
            detailRow("PID", "\(entry.pid)")
            detailRow("CPU", StatusDashboardFormat.processPercent(entry.cpu))
            detailRow(L("Memory"), StatusDashboardFormat.processPercent(entry.mem))
            detailNote(StatusDashboardCopy.text("CPU is cumulative CPU time divided by process lifetime and can exceed 100% across cores. Memory is resident bytes divided by physical RAM. This is a captured row, not a live process inspector.", "CPU 为累计 CPU 时间除以进程生存时间，多核下可能超过 100%；内存为驻留字节占物理内存比例。此处保留点按时的快照。"))
            HStack {
                Spacer()
                Button(L("Close")) { inspectedProcess = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 440)
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(StatusDashboardCopy.text("System metrics", "系统状态指标")).font(.headline)
            Text(StatusDashboardCopy.text("CPU, memory and battery use a fixed 0–100% scale. Disk headlines show capacity; disk curves show read / write bytes per second. Network shows download / upload bytes per second. Dashed lines are write or upload. Throughput scales expand above the labeled minimum to keep peaks visible.", "CPU、内存、电量采用固定 0–100% 刻度。磁盘数值为容量，曲线为每秒读 / 写字节；网络为每秒下载 / 上传字节。虚线代表写入或上传。吞吐刻度会在标注的最小范围之上随峰值扩展。"))
            Text(StatusDashboardCopy.text("The engine retains up to 120 metric samples and 60 network samples at a nominal 1-second cadence. Early and paused windows can cover less time; the first reading is repeated by the engine. A zero is a reported value; — means no usable reading. The current provider can also report zero on read failure and cannot distinguish that from idle traffic.", "引擎保留最多 120 个指标样本及 60 个网络样本，默认每秒采样。初始或暂停后的窗口可能不足此时长，首个读数由引擎重复一次。0 为采样器报告的值，— 表示没有可用读数。当前采样器在读取失败时也可能返回 0，无法与空闲流量区分。"))
            HStack {
                Spacer()
                Button(L("Close")) { showingExplanation = false }.keyboardShortcut(.cancelAction)
            }
        }
        .font(Airi.captionFont).foregroundStyle(Airi.neutral950)
        .padding(20).frame(width: 480)
    }
}

private enum StatusDashboardCopy {
    static func text(_ english: String, _ chinese: String) -> String {
        L10n.locale.identifier.hasPrefix("zh") ? chinese : english
    }
}

/// Formatting is deliberately defensive: missing/non-finite values never become
/// fabricated zeroes, and process CPU is not clamped to one core's 100%.
private enum StatusDashboardFormat {
    static func validFraction(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }
    static func validRate(_ value: Double) -> Bool { value.isFinite && value >= 0 }
    static func percent(_ value: Double) -> String {
        validFraction(value) ? String(format: "%.1f%%", value * 100) : "—"
    }
    static func processPercent(_ value: Double) -> String {
        validRate(value) ? String(format: "%.1f%%", value) : "—"
    }
    static func rate(_ value: Double) -> String {
        guard validRate(value), value < Double(Int64.max) else { return "—" }
        return value < 1 ? "0 KB" : Int64(value).bytesFormatted
    }
    static func linearRates(_ history: [Double]) -> [Double] {
        history.map { value in
            guard value.isFinite, value >= 0 else { return .nan }
            let bytes = pow(10, value) - 1
            return validRate(bytes) ? bytes : .nan
        }
    }
    static func ceiling(_ series: [[Double]], minimum: Double) -> Double {
        let peak = series.flatMap { $0 }.filter(validRate).max() ?? 0
        guard peak > minimum else { return minimum }
        return pow(2, ceil(log2(peak / minimum))) * minimum
    }
    static func stats(_ values: [Double]) -> String {
        let valid = values.filter { $0.isFinite && (0...100).contains($0) }
        guard valid.count >= 2, let low = valid.min(), let high = valid.max() else { return "—" }
        return String(format: "%.1f–%.1f%% · %@ %.1f%%", low, high,
                      StatusDashboardCopy.text("avg", "均值"), valid.reduce(0, +) / Double(valid.count))
    }
}

/// Canvas also works in the existing offscreen probe. Invalid values break a
/// path rather than bridging gaps, and all series share the same linear axis.
private struct StatusDashboardTrace: View {
    let series: [[Double]]
    let colors: [Color]
    let ceiling: Double
    var fillPrimary = false

    var body: some View {
        Canvas { context, size in
            guard size.width > 2, size.height > 2, ceiling.isFinite, ceiling > 0 else { return }
            let plot = CGRect(x: 1, y: 2, width: size.width - 2, height: size.height - 4)
            var grid = Path()
            for fraction in [0.0, 0.5, 1.0] {
                let y = plot.minY + plot.height * fraction
                grid.move(to: CGPoint(x: plot.minX, y: y))
                grid.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
            var traces: [(line: Path, tint: Color, index: Int)] = []
            for (index, values) in series.enumerated() {
                guard values.count >= 2 else { continue }
                var line = Path()
                var area = Path()
                var segment: [CGPoint] = []
                func appendSegment() {
                    if segment.count >= 2, let first = segment.first, let last = segment.last {
                        var path = Path()
                        path.move(to: first)
                        for point in segment.dropFirst() { path.addLine(to: point) }
                        line.addPath(path)
                        path.addLine(to: CGPoint(x: last.x, y: plot.maxY))
                        path.addLine(to: CGPoint(x: first.x, y: plot.maxY))
                        path.closeSubpath()
                        area.addPath(path)
                    }
                    segment.removeAll(keepingCapacity: true)
                }
                for (offset, value) in values.enumerated() {
                    guard value.isFinite, value >= 0 else { appendSegment(); continue }
                    segment.append(CGPoint(x: plot.minX + plot.width * Double(offset) / Double(values.count - 1),
                                           y: plot.maxY - plot.height * min(1, value / ceiling)))
                }
                appendSegment()
                let tint = colors.isEmpty ? Airi.neutral500 : colors[min(index, colors.count - 1)]
                if index == 0, fillPrimary {
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [tint.opacity(0.22), tint.opacity(0.015)]),
                        startPoint: CGPoint(x: 0, y: plot.minY),
                        endPoint: CGPoint(x: 0, y: plot.maxY)))
                }
                traces.append((line: line, tint: tint, index: index))
            }
            context.stroke(grid, with: .color(Airi.neutral200), lineWidth: 0.7)
            for trace in traces {
                context.stroke(trace.line, with: .color(trace.tint.opacity(trace.index == 0 ? 0.95 : 0.78)),
                               style: StrokeStyle(lineWidth: 1.7, lineJoin: .round,
                                                  dash: trace.index == 0 ? [] : [3, 2]))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct StatusDashboardSurface: View {
    var body: some View {
        // 走统一的表面系统，状态页的小卡片才会和仪表盘/列表页拥有同一套
        // 渐变、内高光和投影，而不是一块纯色 + 硬描边。
        Color.clear.airiSurface(.card, cornerRadius: 9)
    }
}

private struct StatusDashboardCardStyle: ButtonStyle {
    let tint: Color
    let selected: Bool
    let emphasized: Bool

    func makeBody(configuration: Configuration) -> some View {
        let active = selected || emphasized || configuration.isPressed
        configuration.label
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.075))
                } else {
                    Color.clear.airiSurface(.card, cornerRadius: 9)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(active ? tint.opacity(0.75) : .clear, lineWidth: 1))
    }
}
