import SwiftUI
import AppKit

/// Network Diagnostics — the GUI half of the probe that already exists as
/// `--net-probe` / `--net-fix` / `--net-report`.
///
/// Three blocks, one scroll (design §5): findings first, then a phase
/// timeline drawn against the machine's own history, then collapsible detail.
/// Monitoring (daily trend + the weekly read-only checkup) sits between the
/// timeline and the detail; fixes are behind an explicit plan → confirm →
/// measure → keep-or-roll-back flow, never a bare button that edits DNS.
///
/// The view owns no measurement code. `NetworkProbeCLI.collect` and
/// `NetworkOptimizer.run` are the same entry points the terminal uses, so the
/// card and the CLI cannot disagree about what a number means.
struct NetworkView: View {
    var onClose: (() -> Void)?
    /// Render-probe fixture. Never set in the running app.
    var fixture: NetworkProbeCLI.Report?

    @StateObject private var model = NetworkProbeModel()
    @State private var sampleCount = 5
    @State private var includeThroughput = false
    @State private var dnsTarget = "1.1.1.1"
    @State private var mtuTarget = 1400
    @State private var showDetails = false
    @State private var showFixes = false
    @State private var review: FixReview?
    @State private var oneClickReview: OneClickReview?
    @State private var oneClickReport: NetworkOptimizer.BatchReport?
    @State private var isOneClicking = false
    @State private var batchProgress: NetworkOptimizer.BatchProgress?
    @State private var copied = false
    @State private var checkupBusy = false

    private static let probeHosts = ["speed.cloudflare.com", "www.apple.com", "www.baidu.com"]

    init(onClose: (() -> Void)? = nil, fixture: NetworkProbeCLI.Report? = nil) {
        self.onClose = onClose
        self.fixture = fixture
        // Seed before the first body: the render probe snapshots the layer
        // tree synchronously and never runs the .task below.
        let model = MainActor.assumeIsolated { () -> NetworkProbeModel in
            let model = NetworkProbeModel()
            if let fixture { model.seedForProbe(fixture) }
            return model
        }
        _model = StateObject(wrappedValue: model)
        // The render fixture opens both disclosures so a screenshot covers
        // the plan rows and the detail table, not just their headers.
        if fixture != nil {
            _showDetails = State(initialValue: true)
            _showFixes = State(initialValue: true)
            // Show the in-flight progress card in the fixture as well, so
            // its bar and stage labels can be checked without a real apply.
            _isOneClicking = State(initialValue: true)
            _batchProgress = State(initialValue: NetworkOptimizer.BatchProgress(
                phase: .applying, completed: 2, total: 3,
                actionTitle: "关闭失效的 PAC/代理", detail: "2/3"))
            // Also show the one-click result card in the render fixture so
            // the confirmation/verdict layouts can be checked offline.
            let plan = NetworkOptimizer.Plan(
                action: .proxyOff, service: nil,
                currentSummary: "PAC enabled", targetSummary: "PAC disabled",
                applyCommands: ["networksetup -setautoproxystate \"Wi-Fi\" off"],
                rollbackCommands: ["networksetup -setautoproxystate \"Wi-Fi\" on"],
                requiresAdmin: true, warnings: [])
            let step = NetworkOptimizer.BatchStep(
                action: .proxyOff, reason: "app path is much slower than the direct path",
                targets: [], mtu: 1400, plan: plan, applied: true, kept: true)
            _oneClickReport = State(initialValue: NetworkOptimizer.BatchReport(
                steps: [step],
                changes: [NetworkReference.MetricChange(
                    metric: "ttfb", before: 212, after: 96, delta: -116,
                    sigma: 12, mdd: 28, n: 4, verdict: .improved)],
                notes: ["kept only actions whose verdict metric improved"]))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: PrototypeShell.text("Network Diagnostics", "网络诊断"),
                subtitle: PrototypeShell.text("Measure first · compare with your own history", "先测量 · 再与本机历史对照"),
                onBack: onClose)
            Divider().overlay(Airi.neutral200.opacity(0.5))
            ScrollView {
                VStack(spacing: Airi.space3) {
                    controls
                    if isOneClicking, let progress = batchProgress {
                        oneClickProgressCard(progress)
                    }
                    if model.isRunning { runningCard }
                    if let error = model.errorMessage { errorCard(error) }
                    if let report = model.report {
                        findingsCard(report)
                        timelineCard(report)
                        monitoringCard
                        if model.isSelfTesting || model.selfTestOutput != nil { selfTestCard }
                        optimizationsCard
                        if let fix = model.fixReport { fixResultCard(fix) }
                        if let batch = oneClickReport { oneClickResultCard(batch) }
                        detailsCard(report)
                    } else if !model.isRunning {
                        emptyState
                    }
                }
                .pageColumn()
            }
        }
        .background(Airi.pageBackground.opacity(0.001))
        .task {
            guard fixture == nil else { return }
            await model.loadContext()
        }
        .sheet(item: $review) { review in fixSheet(review) }
        .sheet(item: $oneClickReview) { review in oneClickSheet(review) }
    }

    // MARK: - Controls

    private var controls: some View {
        GroupedCard {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    reportSummary.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    probeActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 12) {
                    reportSummary
                    probeActions
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
        }
    }

    private var reportSummary: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi")
                .font(Airi.bodyFont.weight(.medium))
                .foregroundStyle(Airi.primary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Airi.primary.opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text(model.report.map { lastRunLabel($0) }
                     ?? L("Never measured on this Mac"))
                    .font(Airi.cardTitleFont)
                    .foregroundStyle(Airi.neutral950)
                Text(L("Read-only — no network setting is changed."))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
            }
        }
    }

    private var probeActions: some View {
        HStack(spacing: 12) {
            // Throughput is opt-in: it moves real bytes. Say so next to
            // the control instead of burying the cost in a tooltip.
            Toggle(isOn: $includeThroughput) {
                Text(L("Throughput"))
                    .font(Airi.captionFont)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(model.isRunning)
            .help(L("Downloads ~16 MB — off by default"))
            Text(L("samples")).font(Airi.captionFont).fixedSize()
            Picker(L("samples"), selection: $sampleCount) {
                ForEach([3, 5, 9], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 112)
            .disabled(model.isRunning)
            Button {
                Task { await runProbe() }
            } label: {
                Label(model.isRunning ? L("Measuring…") : L("Run probe"),
                      systemImage: model.isRunning ? "hourglass" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(model.isRunning || fixture != nil)
        }
    }

    private func lastRunLabel(_ report: NetworkProbeCLI.Report) -> String {
        // Environment.startedAt is ISO8601 from the CLI; show the local time
        // and the interface so two runs on different networks cannot be
        // mistaken for the same measurement.
        let formatted = NetworkViewFormat.localTime(report.environment.startedAt)
        return "\(formatted) · \(report.environment.interface ?? "?") · \(report.targets.count)"
    }

    private func runProbe() async {
        await model.runProbe(hosts: Self.probeHosts, samples: sampleCount,
                             throughput: includeThroughput)
    }

    private var runningCard: some View {
        GroupedCard {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L("Measuring…"))
                    .font(Airi.bodyFont)
                    .foregroundStyle(Airi.neutral700)
                Text("DNS → TCP → TLS → TTFB")
                    .font(Airi.monoCaption2Font)
                    .foregroundStyle(Airi.neutral500)
                Spacer()
            }
            .padding(12)
        }
    }

    private func oneClickProgressCard(_ progress: NetworkOptimizer.BatchProgress) -> some View {
        GroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(Airi.bodyFont.weight(.medium))
                        .foregroundStyle(Airi.warningStrong)
                    Text(L("Applying optimization"))
                        .font(Airi.cardTitleFont.weight(.semibold))
                        .foregroundStyle(Airi.neutral950)
                    Spacer()
                    Text(String(format: "%.0f%%", progress.fraction * 100))
                        .font(Airi.monoCaption2Font)
                        .monospacedDigit()
                        .foregroundStyle(Airi.neutral700)
                }
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.linear)
                    .tint(Airi.primary)
                HStack(spacing: 8) {
                    Text(progressLabel(progress))
                        .font(Airi.bodyFont)
                        .foregroundStyle(Airi.neutral800)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !progress.detail.isEmpty {
                        Text(progress.detail)
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.neutral500)
                    }
                }
            }
            .padding(12)
        }
    }

    private func progressLabel(_ progress: NetworkOptimizer.BatchProgress) -> String {
        switch progress.phase {
        case .preparing: return L("Reading current settings…")
        case .baseline: return L("Measuring baseline…")
        case .applying:
            return progress.actionTitle.map {
                String(format: L("Applying: %@"), $0)
            } ?? L("Applying…")
        case .verifying:
            return progress.actionTitle.map {
                String(format: L("Verifying: %@"), $0)
            } ?? L("Verifying…")
        case .measuring: return L("Measuring after the change…")
        case .deciding: return L("Deciding what to keep…")
        case .done: return L("Finished")
        }
    }

    private func errorCard(_ error: String) -> some View {
        GroupedCard {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Airi.danger)
                Text(error)
                    .font(Airi.bodyFont)
                    .foregroundStyle(Airi.neutral950)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(12)
        }
    }

    private var emptyState: some View {
        GroupedCard {
            VStack(spacing: 10) {
                Image(systemName: "wifi")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Airi.neutral400)
                Text(L("Never measured on this Mac"))
                    .font(Airi.titleFont)
                    .foregroundStyle(Airi.neutral950)
                Text(L("Run a probe to see DNS, TCP, TLS and first-byte latency with a reference from your own history."))
                    .font(Airi.bodyFont)
                    .foregroundStyle(Airi.neutral500)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(L("Run probe")) { Task { await runProbe() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button {
                        Task { await model.runSelfTest(host: Self.probeHosts[1]) }
                    } label: {
                        Label(L("Self-test"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isSelfTesting)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(28)
        }
    }

    // MARK: - Findings

    private func findingsCard(_ report: NetworkProbeCLI.Report) -> some View {
        GroupedCard {
            HStack(spacing: 8) {
                Text(L("Findings"))
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .foregroundStyle(Airi.neutral950)
                Text("\(report.findings.count)")
                    .font(Airi.caption2Font.monospacedDigit())
                    .foregroundStyle(Airi.neutral500)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Airi.neutral200.opacity(0.7)))
                Spacer()
                let steps = NetworkOneClick.steps(from: report)
                Button {
                    Task { await previewOneClick(steps) }
                } label: {
                    Label(isOneClicking ? L("Preparing…") : L("One-click optimize"),
                          systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(steps.isEmpty || isOneClicking || fixture != nil)
                .help(steps.isEmpty ? L("No safe action matches these findings") : "")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(NetworkProbeCLI.render(report),
                                                  forType: .string)
                    copied = true
                } label: {
                    Label(copied ? L("Copied") : L("Copy report"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain)
                .font(Airi.captionFont)
                .foregroundStyle(Airi.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            GroupedDivider(inset: 0)
            ForEach(Array(report.findings.enumerated()), id: \.offset) { _, finding in
                let isWarning = finding.hasPrefix("⚠")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: isWarning
                          ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(Airi.captionFont)
                        .foregroundStyle(isWarning ? Airi.warningStrong : Airi.successStrong)
                    Text(finding.replacingOccurrences(of: "⚠ ", with: ""))
                        .font(Airi.bodyFont)
                        .foregroundStyle(Airi.neutral800)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
    }

    // MARK: - Phase timeline

    private func timelineCard(_ report: NetworkProbeCLI.Report) -> some View {
        GroupedCard {
            HStack(spacing: 8) {
                Text(L("Phase timeline"))
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .foregroundStyle(Airi.neutral950)
                Spacer()
                timelineLegend(report)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            GroupedDivider(inset: 0)
            ForEach(report.targets, id: \.host) { target in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(target.host)
                            .font(Airi.bodyFont.weight(.medium))
                            .foregroundStyle(Airi.neutral950)
                            .lineLimit(1)
                        if let proto = target.proto {
                            Text(proto)
                                .font(Airi.caption2Font)
                                .foregroundStyle(Airi.neutral500)
                        }
                        Spacer()
                        Text("n=\(target.n)")
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.neutral500)
                    }
                    let reference = model.references[target.host]
                    let values = [target.dns?.median ?? 0, target.tcp?.median ?? 0,
                                  target.tls?.median ?? 0, target.ttfb?.median ?? 0]
                    let refValues = [reference?.dnsMedian ?? 0, reference?.tcpMedian ?? 0,
                                     reference?.tlsMedian ?? 0, reference?.ttfbMedian ?? 0]
                    let scale = NetworkViewFormat.timelineScale(current: values,
                                                                reference: refValues)
                    phaseRow("DNS", value: target.dns?.median, reference: reference?.dnsMedian,
                             scale: scale, color: Airi.chartPurple)
                    phaseRow("TCP", value: target.tcp?.median, reference: reference?.tcpMedian,
                             scale: scale, color: Airi.primary)
                    phaseRow("TLS", value: target.tls?.median, reference: reference?.tlsMedian,
                             scale: scale, color: Airi.chartAmber)
                    phaseRow("TTFB", value: target.ttfb?.median, reference: reference?.ttfbMedian,
                             scale: scale, color: Airi.success)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            }
        }
    }

    @ViewBuilder
    private func timelineLegend(_ report: NetworkProbeCLI.Report) -> some View {
        if let history = report.history {
            HStack(spacing: 5) {
                Circle().fill(Airi.primary).frame(width: 6, height: 6)
                Text(L("current")).font(Airi.caption2Font)
                Rectangle().fill(Airi.neutral800).frame(width: 1.5, height: 10)
                Text(String(format: L("history · n=%lld"), history.n))
                    .font(Airi.caption2Font)
            }
            .foregroundStyle(Airi.neutral500)
        } else {
            Text(L("no history yet"))
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
        }
    }

    private func phaseRow(_ label: String, value: Double?, reference: Double?,
                          scale: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(Airi.neutral500)
                .frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Airi.neutral200.opacity(0.75))
                        .frame(height: 6)
                    if let value, value > 0 {
                        Capsule()
                            .fill(color)
                            .frame(width: max(3, geo.size.width
                                              * CGFloat(min(1, value / scale))),
                                   height: 6)
                    }
                    if let reference, reference > 0 {
                        Rectangle()
                            .fill(Airi.neutral800)
                            .frame(width: 1.5, height: 13)
                            .offset(x: geo.size.width * CGFloat(min(1, reference / scale)))
                    }
                }
                .frame(height: 13)
            }
            .frame(height: 13)
            Text(NetworkViewFormat.ms(value))
                .font(Airi.monoCaption2Font)
                .monospacedDigit()
                .foregroundStyle(Airi.neutral700)
                .frame(width: 54, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(NetworkViewFormat.ms(value))")
    }

    // MARK: - Monitoring

    private var monitoringCard: some View {
        GroupedCard {
            HStack(spacing: 8) {
                Text(L("Monitoring"))
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .foregroundStyle(Airi.neutral950)
                Spacer()
                HStack(spacing: 6) {
                    Text(L("Weekly checkup"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                    if ProbeRendering.enabled {
                        ProbeSwitch(isOn: model.checkupInstalled)
                            .onTapGesture { toggleCheckup() }
                    } else {
                        Toggle("", isOn: checkupBinding)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .disabled(checkupBusy)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            GroupedDivider(inset: 0)
            if model.trend.isEmpty {
                Text(L("no samples yet"))
                    .font(Airi.bodyFont)
                    .foregroundStyle(Airi.neutral500)
                    .padding(12)
            } else {
                HStack(spacing: 6) {
                    Text(L("Daily medians · last 7 days"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                    Spacer()
                    Button(L("Open sample log")) {
                        NSWorkspace.shared.activateFileViewerSelecting(
                            [NetworkReference.NetworkSampleStore.fileURL])
                    }
                    .buttonStyle(.plain)
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.primary)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)

                trendHeader
                ForEach(model.trend, id: \.day) { day in trendRow(day) }

                Text(L("Source: ~/.moppet/network/samples.jsonl"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }

    private var checkupBinding: Binding<Bool> {
        Binding(get: { model.checkupInstalled }, set: { _ in toggleCheckup() })
    }

    private func toggleCheckup() {
        guard !checkupBusy, fixture == nil else { return }
        checkupBusy = true
        let install = !model.checkupInstalled
        Task {
            do {
                if install {
                    try await NetworkCheckup.install()
                } else {
                    await NetworkCheckup.uninstall()
                }
                await model.loadContext()
            } catch {
                model.errorMessage = error.localizedDescription
            }
            checkupBusy = false
        }
    }

    private var trendHeader: some View {
        HStack(spacing: 4) {
            Text("day").font(Airi.caption2Font.weight(.semibold))
                .foregroundStyle(Airi.neutral500).frame(width: 78, alignment: .leading)
            Text("n").font(Airi.caption2Font.weight(.semibold))
                .foregroundStyle(Airi.neutral500).frame(width: 28, alignment: .trailing)
            trendColumn("ttfb")
            trendColumn("tls")
            trendColumn("tcp")
            trendColumn("dns")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Airi.neutral100.opacity(0.65))
    }

    private func trendColumn(_ title: String) -> some View {
        Text(title)
            .font(Airi.caption2Font.weight(.semibold))
            .foregroundStyle(Airi.neutral500)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func trendRow(_ day: NetworkReference.DayTrend) -> some View {
        HStack(spacing: 4) {
            Text(day.day)
                .font(Airi.monoCaption2Font)
                .foregroundStyle(Airi.neutral800)
                .frame(width: 78, alignment: .leading)
            Text("\(day.n)")
                .font(Airi.monoCaption2Font)
                .foregroundStyle(Airi.neutral500)
                .frame(width: 28, alignment: .trailing)
            trendValue(day.ttfbP50)
            trendValue(day.tlsP50)
            trendValue(day.tcpP50)
            trendValue(day.dnsP50)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private func trendValue(_ value: Double) -> some View {
        Text(NetworkViewFormat.ms(value))
            .font(Airi.monoCaption2Font)
            .monospacedDigit()
            .foregroundStyle(Airi.neutral800)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: - A/A self-test

    private var selfTestCard: some View {
        GroupedCard {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Self-test"))
                        .font(Airi.cardTitleFont.weight(.semibold))
                        .foregroundStyle(Airi.neutral950)
                    Text(L("A/A self-test: nothing changes — every row should read unchanged"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
                Spacer()
                if model.isSelfTesting { ProgressView().controlSize(.small) }
                Button(L("Self-test")) {
                    Task { await model.runSelfTest(host: Self.probeHosts[1]) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isSelfTesting || fixture != nil)
            }
            .padding(12)
            if let output = model.selfTestOutput {
                GroupedDivider(inset: 0)
                ScrollView(.horizontal) {
                    Text(output)
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(Airi.neutral700)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(maxHeight: 190)
            }
        }
    }

    // MARK: - Optimizations (plan first, always)

    private var optimizationsCard: some View {
        GroupedCard {
            DisclosureGroup(isExpanded: $showFixes) {
                GroupedDivider(inset: 0)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(L("DNS target"), text: $dnsTarget)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        TextField(L("MTU"), value: $mtuTarget, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 76)
                        Spacer()
                    }
                    ForEach(NetworkOptimizer.Action.allCases, id: \.self) { action in
                        fixRow(action)
                        if action != NetworkOptimizer.Action.allCases.last {
                            GroupedDivider(inset: 0)
                        }
                    }
                }
                .padding(.bottom, 6)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.warningStrong)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Optimizations"))
                            .font(Airi.cardTitleFont.weight(.semibold))
                            .foregroundStyle(Airi.neutral950)
                        Text(L("Plan first — nothing changes until you confirm"))
                            .font(Airi.captionFont)
                            .foregroundStyle(Airi.neutral500)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func fixRow(_ action: NetworkOptimizer.Action) -> some View {
        let invalidTarget = action == .dnsSwitch
            && !dnsTarget.split(separator: ",").allSatisfy { NetworkOptimizer.isValidAddress(String($0)) }
        return HStack(spacing: 8) {
            Image(systemName: action == .noop ? "arrow.triangle.2.circlepath" : "wrench")
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(L(action.title))
                    .font(Airi.bodyFont)
                    .foregroundStyle(Airi.neutral950)
                Text(String(format: L("verdict metric: %@"), action.primaryMetric))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
            Spacer()
            Button(L("Review plan")) {
                Task { await previewFix(action) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(invalidTarget || model.isFixing || fixture != nil)
        }
        .padding(.vertical, 4)
    }

    private func previewFix(_ action: NetworkOptimizer.Action) async {
        let targets = dnsTarget.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        let report = await NetworkOptimizer.run(
            action: action, target: targets, rounds: 2,
            host: Self.probeHosts[1], apply: false,
            privilege: .appleScript, desiredMTU: mtuTarget)
        review = FixReview(action: action, plan: report.plan, targets: targets,
                           mtu: mtuTarget, host: Self.probeHosts[1])
    }

    private func fixSheet(_ review: FixReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(Airi.titleFont)
                    .foregroundStyle(Airi.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(review.action.title))
                        .font(Airi.titleFont)
                        .foregroundStyle(Airi.neutral950)
                    Text(L("Plan first — nothing changes until you confirm"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
            }
            Divider()
            detailRow(L("Current"), review.plan.currentSummary)
            detailRow(L("Target"), review.plan.targetSummary)
            ForEach(review.plan.applyCommands, id: \.self) { detailRow(L("Apply command"), $0) }
            ForEach(review.plan.rollbackCommands, id: \.self) { detailRow(L("Rollback command"), $0) }
            ForEach(review.plan.warnings, id: \.self) { warning in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Airi.warningStrong)
                    Text(warning)
                        .font(Airi.bodyFont)
                        .foregroundStyle(Airi.neutral800)
                }
            }
            Text(L("A measurement decides: if the change does not improve its verdict metric, the rollback above runs automatically."))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { self.review = nil }
                    .keyboardShortcut(.cancelAction)
                Button(L("Apply & measure")) {
                    let target = review
                    self.review = nil
                    Task { await model.applyFix(target) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 480, alignment: .leading)
    }

    private func fixResultCard(_ report: NetworkOptimizer.FixReport) -> some View {
        GroupedCard {
            HStack(spacing: 8) {
                Image(systemName: report.kept ? "checkmark.circle.fill"
                      : report.rolledBack ? "arrow.uturn.backward.circle.fill" : "info.circle.fill")
                    .foregroundStyle(report.kept ? Airi.successStrong : Airi.warningStrong)
                Text(report.kept ? L("kept")
                     : report.rolledBack ? L("rolled back") : L("unchanged"))
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .foregroundStyle(Airi.neutral950)
                Spacer()
                Text(L(report.plan.action.title))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
            }
            .padding(12)
            GroupedDivider(inset: 0)
            ForEach(report.changes, id: \.metric) { change in
                HStack(spacing: 6) {
                    Text(change.metric)
                        .font(Airi.bodyFont.weight(.medium))
                        .foregroundStyle(Airi.neutral800)
                        .frame(width: 50, alignment: .leading)
                    Text(NetworkViewFormat.ms(change.before))
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(Airi.neutral500)
                    Text("→").foregroundStyle(Airi.neutral400)
                    Text(NetworkViewFormat.ms(change.after))
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(Airi.neutral800)
                    Text(NetworkViewFormat.verdict(change.verdict))
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(NetworkViewFormat.verdictColor(change.verdict))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(NetworkViewFormat.verdictColor(change.verdict)
                            .opacity(0.12)))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            if !report.notes.isEmpty {
                GroupedDivider(inset: 0)
                ForEach(report.notes, id: \.self) { note in
                    Text("→ \(note)")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                }
            }
        }
    }

    // MARK: - One-click (evidence → plan → one measurement → keep/rollback)

    private func previewOneClick(_ steps: [NetworkOneClick.Step]) async {
        isOneClicking = true
        let plans = await NetworkOptimizer.planBatch(steps)
        oneClickReview = OneClickReview(steps: steps, plans: plans,
                                        host: Self.probeHosts[1])
        isOneClicking = false
    }

    private func applyOneClick(_ review: OneClickReview) async {
        isOneClicking = true
        batchProgress = NetworkOptimizer.BatchProgress(phase: .preparing,
                                                       total: review.steps.count)
        let result = await NetworkOptimizer.runBatch(
            review.steps, rounds: 4, host: review.host,
            privilege: NetworkFixCLI.privilegeForCurrentUser()) { update in
                Task { @MainActor in self.batchProgress = update }
            }
        NetworkFixCLI.writeBatchHistory(result, host: review.host)
        oneClickReport = result
        batchProgress = nil
        isOneClicking = false
    }

    private func oneClickSheet(_ review: OneClickReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill")
                    .font(Airi.titleFont)
                    .foregroundStyle(Airi.warningStrong)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Batch optimization"))
                        .font(Airi.titleFont)
                        .foregroundStyle(Airi.neutral950)
                    Text(L("Plan first — nothing changes until you confirm"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(review.plans, id: \.action) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: "wrench.and.screwdriver")
                                    .foregroundStyle(Airi.primary)
                                Text(L(step.action.title))
                                    .font(Airi.emphasisFont)
                                    .foregroundStyle(Airi.neutral950)
                                Spacer()
                            }
                            Text(step.reason)
                                .font(Airi.captionFont)
                                .foregroundStyle(Airi.neutral500)
                            detailRow(L("Current"), step.plan.currentSummary)
                            detailRow(L("Target"), step.plan.targetSummary)
                            ForEach(step.plan.applyCommands, id: \.self) {
                                detailRow(L("Apply command"), $0)
                            }
                            ForEach(step.plan.rollbackCommands, id: \.self) {
                                detailRow(L("Rollback command"), $0)
                            }
                            ForEach(step.plan.warnings, id: \.self) { warning in
                                Text("⚠ \(warning)")
                                    .font(Airi.captionFont)
                                    .foregroundStyle(Airi.warningStrong)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 300)
            Text(L("Combined edits cannot be attributed to one action. Each is kept only if its own verdict metric improves; the rest are rolled back."))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { oneClickReview = nil }
                    .keyboardShortcut(.cancelAction)
                Button(L("Apply & measure")) {
                    let target = review
                    oneClickReview = nil
                    Task { await applyOneClick(target) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 540, alignment: .leading)
    }

    private func oneClickResultCard(_ report: NetworkOptimizer.BatchReport) -> some View {
        GroupedCard {
            HStack(spacing: 8) {
                Image(systemName: report.keptCount > 0 ? "checkmark.circle.fill"
                      : "arrow.uturn.backward.circle.fill")
                    .foregroundStyle(report.keptCount > 0
                                     ? Airi.successStrong : Airi.warningStrong)
                Text(String(format: L("kept %1$lld of %2$lld actions"),
                            report.keptCount, report.steps.count))
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .foregroundStyle(Airi.neutral950)
                Spacer()
                Text(L("One-click optimize"))
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
            }
            .padding(12)
            GroupedDivider(inset: 0)
            ForEach(report.steps, id: \.action) { step in
                HStack(spacing: 6) {
                    Text(L(step.action.title))
                        .font(Airi.bodyFont.weight(.medium))
                        .foregroundStyle(Airi.neutral800)
                        .frame(width: 150, alignment: .leading)
                    Text(step.verificationProblem ?? step.reason)
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .lineLimit(1)
                    Spacer()
                    Text(step.kept ? L("kept")
                         : step.rolledBack ? L("rolled back") : L("unchanged"))
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(step.kept ? Airi.successStrong : Airi.neutral500)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            if !report.changes.isEmpty {
                GroupedDivider(inset: 0)
                ForEach(report.changes, id: \.metric) { change in
                    HStack(spacing: 6) {
                        Text(change.metric)
                            .font(Airi.bodyFont)
                            .foregroundStyle(Airi.neutral800)
                            .frame(width: 50, alignment: .leading)
                        Text(NetworkViewFormat.ms(change.before))
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.neutral500)
                        Text("→").foregroundStyle(Airi.neutral400)
                        Text(NetworkViewFormat.ms(change.after))
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.neutral800)
                        Text(NetworkViewFormat.verdict(change.verdict))
                            .font(Airi.caption2Font.weight(.semibold))
                            .foregroundStyle(NetworkViewFormat.verdictColor(change.verdict))
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
            }
            if !report.notes.isEmpty {
                GroupedDivider(inset: 0)
                ForEach(report.notes, id: \.self) { note in
                    Text("→ \(note)")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                }
            }
        }
    }

    // MARK: - Detail

    private func detailsCard(_ report: NetworkProbeCLI.Report) -> some View {
        GroupedCard {
            DisclosureGroup(isExpanded: $showDetails) {
                GroupedDivider(inset: 0)
                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle(L("Environment"))
                    detailRow(L("Interface"), [report.environment.interface,
                                               report.environment.interfaceKind]
                        .compactMap { $0 }.joined(separator: " · "))
                    detailRow(L("Gateway"), report.environment.gateway)
                    detailRow("IPv4", report.environment.ipv4)
                    detailRow(L("MTU"), report.environment.mtu.map(String.init))
                    detailRow(L("Proxy"), report.environment.proxy)
                    if let wifi = report.wifi {
                        sectionTitle(L("Wi-Fi"))
                        detailRow("SSID", wifi.ssid)
                        detailRow("RSSI", wifi.rssi.map { "\($0) dBm" })
                        detailRow("Noise", wifi.noise.map { "\($0) dBm" })
                        detailRow("Channel", wifi.channel.map {
                            "\($0)\(wifi.band5GHz == true ? " (5G)" : "")" })
                    }
                    sectionTitle(L("Control (fixed IP)"))
                    detailRow("IP", report.control?.ip)
                    detailRow("TCP p50", NetworkViewFormat.ms(report.control?.tcp?.median))
                    detailRow("SYN retries", (report.control?.synRetries).map(String.init))
                    detailRow(L("Cold DNS"), NetworkViewFormat.ms(report.coldDNS?.median))
                    if let appPath = report.appPath, !appPath.isEmpty {
                        sectionTitle(L("App path (proxy-aware)"))
                        ForEach(appPath, id: \.host) { probe in
                            detailRow(probe.host, "ttfb \(NetworkViewFormat.ms(probe.ttfbMs))"
                                      + " · proxy \(probe.proxy ? "yes" : "no")")
                        }
                    }
                    if let processes = report.processes, !processes.isEmpty {
                        sectionTitle(L("Process traffic"))
                        ForEach(processes.prefix(5), id: \.pid) { flow in
                            detailRow("\(flow.name) (\(flow.pid))",
                                      "↓ \(NetworkViewFormat.mb(flow.bytesIn))  ↑ \(NetworkViewFormat.mb(flow.bytesOut))")
                        }
                    }
                }
                .padding(.bottom, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                    Text(L("Details"))
                        .font(Airi.cardTitleFont.weight(.semibold))
                        .foregroundStyle(Airi.neutral950)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Airi.caption2Font.weight(.semibold))
            .foregroundStyle(Airi.primary)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }

    private func detailRow(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
                .frame(width: 92, alignment: .leading)
            Text(value ?? "—")
                .font(Airi.bodyFont)
                .foregroundStyle(Airi.neutral800)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }
}

// MARK: - Fix review (sheet identity)

fileprivate struct OneClickReview: Identifiable {
    let id = UUID()
    let steps: [NetworkOneClick.Step]
    let plans: [NetworkOptimizer.BatchStep]
    let host: String
}

fileprivate struct FixReview: Identifiable {
    let id = UUID()
    let action: NetworkOptimizer.Action
    let plan: NetworkOptimizer.Plan
    let targets: [String]
    let mtu: Int
    let host: String
}

// MARK: - Pure presentation helpers (smoke-tested)

enum NetworkViewFormat {
    static func ms(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }

    static func ms(_ value: Double) -> String { ms(Optional(value)) }

    static func mb(_ bytes: Int64) -> String {
        bytes >= 1_000_000
            ? String(format: "%.1f MB", Double(bytes) / 1_000_000)
            : String(format: "%.0f KB", Double(bytes) / 1_000)
    }

    /// Reference bars need one scale for all four phases of a host: a
    /// per-phase scale would make a 2ms DNS bar look identical to a 2000ms
    /// TLS bar and destroy the point of the timeline.
    static func timelineScale(current: [Double], reference: [Double]) -> Double {
        let peak = max(current.max() ?? 0, reference.max() ?? 0)
        return max(1, peak * 1.08)
    }

    static func verdict(_ value: NetworkReference.Verdict) -> String {
        switch value {
        case .improved: return L("improved")
        case .unchanged: return L("unchanged")
        case .regressed: return L("regressed")
        case .inconclusive: return L("inconclusive")
        }
    }

    static func verdictColor(_ value: NetworkReference.Verdict) -> Color {
        switch value {
        case .improved: return Airi.successStrong
        case .unchanged: return Airi.neutral500
        case .regressed: return Airi.danger
        case .inconclusive: return Airi.warningStrong
        }
    }

    static func localTime(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: iso) else { return iso }
        return L10n.date(date)
    }
}

// MARK: - Model

@MainActor
final class NetworkProbeModel: ObservableObject {
    @Published var report: NetworkProbeCLI.Report?
    @Published var trend: [NetworkReference.DayTrend] = []
    @Published var references: [String: NetworkReference.BucketStats] = [:]
    @Published var checkupInstalled = false
    @Published var isRunning = false
    @Published var isSelfTesting = false
    @Published var selfTestOutput: String?
    @Published var isFixing = false
    @Published var fixReport: NetworkOptimizer.FixReport?
    @Published var errorMessage: String?

    /// Read-only context: trend + checkup state. No sockets, safe on appear.
    func loadContext() async {
        checkupInstalled = NetworkCheckup.isInstalled
        let samples = NetworkReference.NetworkSampleStore.load()
        trend = NetworkReference.dailyTrend(from: samples, host: nil, days: 7)
        if let report {
            let hour = Calendar.current.component(.hour, from: Date())
            var next: [String: NetworkReference.BucketStats] = [:]
            for target in report.targets {
                guard let interface = report.environment.interface,
                      let bucket = NetworkReference.NetworkSampleStore.bucket(
                        interface: interface, host: target.host, hour: hour) else { continue }
                next[target.host] = bucket
            }
            references = next
        }
    }

    func seedForProbe(_ fixture: NetworkProbeCLI.Report) {
        report = fixture
        checkupInstalled = true
        var day = Calendar.current.startOfDay(for: Date())
        var rows: [NetworkReference.DayTrend] = []
        for index in 0..<7 {
            rows.append(NetworkReference.DayTrend(
                day: Self.dayFormatter.string(from: day), n: 12 - index,
                ttfbP50: 210 + Double(index) * 6, tlsP50: 170 + Double(index) * 5,
                tcpP50: 2.4, dnsP50: 4.1))
            day = Calendar.current.date(byAdding: .day, value: -1, to: day) ?? day
        }
        trend = rows
        var refs: [String: NetworkReference.BucketStats] = [:]
        for target in fixture.targets {
            refs[target.host] = NetworkReference.BucketStats(
                n: 18, ttfbMedian: 195, ttfbP10: 150, ttfbP90: 280,
                tlsMedian: 164, tcpMedian: 2.1, dnsMedian: 3.8)
        }
        references = refs
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    func runProbe(hosts: [String], samples: Int, throughput: Bool) async {
        guard !isRunning else { return }
        isRunning = true
        errorMessage = nil
        let result = await NetworkProbeCLI.collect(hosts: hosts, samples: samples,
                                                   throughput: throughput, record: true)
        report = result
        // Reload after the probe: collect() appended this run's samples, so
        // the trend and reference bars now include it.
        await loadContext()
        isRunning = false
    }

    func runSelfTest(host: String) async {
        guard !isSelfTesting else { return }
        isSelfTesting = true
        selfTestOutput = await NetworkProbeCLI.selfTest(host: host, rounds: 6)
        isSelfTesting = false
    }

    /// Plan is always previewed first (`previewFix` is done by the view);
    /// this is the only path that reaches the machine.
    fileprivate func applyFix(_ review: FixReview) async {
        guard !isFixing else { return }
        isFixing = true
        errorMessage = nil
        let report = await NetworkOptimizer.run(
            action: review.action, target: review.targets, rounds: 6,
            host: review.host, apply: true,
            privilege: NetworkFixCLI.privilegeForCurrentUser(),
            desiredMTU: review.mtu)
        fixReport = report
        let applyFailed = report.notes.contains { $0.hasPrefix("apply failed") }
        if !report.plan.isNoop, report.applied || applyFailed {
            NetworkFixCLI.writeHistory(report, action: review.action)
        }
        isFixing = false
    }
}

// MARK: - Render fixture

extension NetworkView {
    /// Synthetic, deterministic report for `--probe-render network` and
    /// `--probe-window network`. No sockets and no user data.
    static func debugReport() -> NetworkProbeCLI.Report {
        func stats(_ median: Double, _ mad: Double, _ p95: Double) -> NetworkProbeCLI.StatsRow {
            NetworkProbeCLI.StatsRow(n: 5, median: median, mad: mad, p95: p95)
        }
        let targets = [
            NetworkProbeCLI.TargetRow(
                host: "speed.cloudflare.com", n: 5, failures: 0,
                dns: stats(3.4, 0.6, 4.8), tcp: stats(2.1, 0.4, 3.2),
                tls: stats(164.0, 22.0, 210.0), ttfb: stats(212.0, 28.0, 268.0),
                amplification: 78.1, proto: "h1.1"),
            NetworkProbeCLI.TargetRow(
                host: "www.apple.com", n: 5, failures: 0,
                dns: stats(4.2, 0.8, 6.1), tcp: stats(2.6, 0.5, 3.9),
                tls: stats(38.0, 5.0, 51.0), ttfb: stats(72.0, 9.0, 94.0),
                amplification: 14.6, proto: "h1.1"),
            NetworkProbeCLI.TargetRow(
                host: "www.baidu.com", n: 5, failures: 0,
                dns: stats(12.8, 1.9, 18.4), tcp: stats(31.0, 4.2, 42.0),
                tls: stats(48.0, 6.1, 63.0), ttfb: stats(96.0, 12.0, 121.0),
                amplification: 1.5, proto: "h1.1"),
        ]
        return NetworkProbeCLI.Report(
            environment: NetworkProbeCLI.Report.Environment(
                interface: "en0", interfaceKind: "wifi", expensive: false,
                constrained: false, ipv4: "192.168.1.24", gateway: "192.168.1.1",
                mtu: 1500, proxy: "PAC http://proxy.example.local/config.pac",
                startedAt: ISO8601DateFormatter().string(from: Date())),
            wifi: NetworkEngine.WiFiInfo(interface: "en0", ssid: "Studio-5G",
                                         rssi: -58, noise: -92, channel: 44,
                                         band5GHz: true, txRate: 780),
            targets: targets,
            control: NetworkProbeCLI.ControlRow(ip: "104.16.132.229",
                                                tcp: stats(1.9, 0.3, 2.7), synRetries: 0),
            coldDNS: stats(96.0, 14.0, 128.0),
            throughput: NetworkProbeCLI.Report.ThroughputResult(
                mbps: 184.2, bytes: 184_200_000, seconds: 8.0, streams: 4,
                endpoint: "https://speed.cloudflare.com/__down"),
            processes: [
                NetworkEngine.ProcFlow(name: "com.apple.WebKit.Networking", pid: 913,
                                       bytesIn: 8_400_000, bytesOut: 1_200_000),
                NetworkEngine.ProcFlow(name: "moppet", pid: 2204,
                                       bytesIn: 2_100_000, bytesOut: 480_000),
            ],
            appPath: [
                NetworkEngine.AppPathProbe(host: "speed.cloudflare.com", dnsMs: 88.0,
                                           tcpMs: 3.1, tlsMs: 172.0, ttfbMs: 2400.0,
                                           proxy: true, reused: false,
                                           protocolName: "http/1.1", seconds: 2.6),
            ],
            history: NetworkProbeCLI.HistoryRow(host: "speed.cloudflare.com", n: 18,
                                                ttfbP50: 195.0, ttfbP10: 150.0, ttfbP90: 280.0),
            findings: [
                "⚠ speed.cloudflare.com: TLS 164ms = 78× the TCP handshake (normal 1–4×) → handshake is being retried; not DNS, not bandwidth",
                "⚠ cold DNS 96ms — resolver is slow; a DNS change is worth measuring",
                "⚠ speed.cloudflare.com: app path TTFB 2400ms vs direct 212ms (proxy connection) — the system proxy/PAC is adding latency",
            ])
    }
}
