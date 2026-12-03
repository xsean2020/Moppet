import Foundation

/// Turns a completed probe into a small, evidence-backed fix list.
///
/// The rules deliberately re-derive their signals from the raw numbers
/// instead of parsing the CLI's English finding strings: the strings are a
/// presentation layer, and an "optimise" button must not depend on prose.
/// Only actions whose target can be measured and rolled back are proposed;
/// a weak Wi-Fi link or a bandwidth hog has no safe software fix here and
/// is returned as a note, never as a config change.
enum NetworkOneClick {

    struct Step: Sendable, Equatable {
        var action: NetworkOptimizer.Action
        var reason: String
        var targets: [String] = []
        var mtu: Int = 1400
    }

    /// Suggested actions ordered from least to most persistent. The order is
    /// also the apply order; rollback runs in reverse.
    static func steps(from report: NetworkProbeCLI.Report) -> [Step] {
        var found: [Step] = []

        if let dns = report.coldDNS?.median, dns > 100 {
            found.append(Step(action: .dnsFlush,
                              reason: String(format: L("cold DNS %@ is slow"), format(dns))))
            // A transient flush cannot fix a persistently slow resolver: a
            // switch to a public anycast resolver is a separate, measured,
            // rollback-capable change.
            if dns > 150 {
                found.append(Step(action: .dnsSwitch,
                                  reason: L("resolver stays slow after a cold lookup"),
                                  targets: ["1.1.1.1", "8.8.8.8"]))
            }
        }

        let proxyGap = hasProxyGap(report)
        let stalled = hasHandshakeStall(report)
        let synRetries = (report.control?.synRetries ?? 0) > 0

        if proxyGap {
            found.append(Step(action: .proxyOff,
                              reason: L("app path is much slower than the direct path")))
        }
        // A stalled TLS handshake or SYN retransmission is a path problem;
        // lowering MTU prevents fragmentation. If a proxy already explains
        // the gap, do not also change MTU — two edits would make the verdict
        // unattributable.
        if (stalled || synRetries) && !proxyGap {
            found.append(Step(action: .mtuFix,
                              reason: synRetries
                                ? L("TCP connects show SYN retransmissions")
                                : L("TLS handshake is amplifying far beyond TCP"),
                              mtu: 1400))
        }

        if found.isEmpty, report.targets.contains(where: { ($0.ttfb?.median ?? 0) > 800 }) {
            found.append(Step(action: .dnsFlush,
                              reason: L("first byte is slow without a specific cause")))
        }

        let priority: [NetworkOptimizer.Action: Int] = [
            .dnsFlush: 0, .dnsSwitch: 1, .mtuFix: 2, .proxyOff: 3, .noop: 4]
        var seen = Set<NetworkOptimizer.Action>()
        return found
            .sorted { priority[$0.action, default: 9] < priority[$1.action, default: 9] }
            .filter { seen.insert($0.action).inserted }
    }

    /// Findings that cannot be turned into a safe config change. Shown as
    /// "why one-click did not touch the machine" rather than silently skipped.
    static func unactionableNotes(from report: NetworkProbeCLI.Report) -> [String] {
        var notes: [String] = []
        if let wifi = report.wifi {
            if let rssi = wifi.rssi, rssi < -70 {
                notes.append(String(format: L("Wi-Fi signal %lld dBm — move closer to the access point"), rssi))
            }
            if let noise = wifi.noise, noise > -85 {
                notes.append(String(format: L("Wi-Fi noise %lld dBm — interference needs a channel or placement change"), noise))
            }
        }
        if let processes = report.processes, let top = processes.first,
           processes.reduce(Int64(0), { $0 + $1.bytesOut }) > 1_000_000,
           Double(top.bytesOut) / Double(processes.reduce(Int64(0), { $0 + $1.bytesOut })) > 0.6 {
            notes.append(String(format: L("%@ is using most of the uplink — stop it before changing settings"), top.name))
        }
        return notes
    }

    // MARK: - Evidence (same thresholds as NetworkProbeCLI.findings)

    /// Proxy cost is only visible in the app path (URLSession honours PAC);
    /// the direct probe deliberately does not. The gap is the evidence.
    static func hasProxyGap(_ report: NetworkProbeCLI.Report) -> Bool {
        guard let appPath = report.appPath else { return false }
        return appPath.contains { probe in
            guard let direct = report.targets.first(where: { $0.host == probe.host })?.ttfb?.median,
                  let app = probe.ttfbMs, direct > 0,
                  app > direct * 3, app - direct > 100 else { return false }
            return true
        }
    }

    static func hasHandshakeStall(_ report: NetworkProbeCLI.Report) -> Bool {
        report.targets.contains { row in
            guard let tls = row.tls?.median, let tcp = row.tcp?.median,
                  tcp > 0, row.n >= 5 else { return false }
            return tls > 400 && tls / tcp > 10
        }
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.0f ms", value)
    }
}

// MARK: - Batch execution

extension NetworkOptimizer {

    /// One plan per proposed action, all built from a single pre-flight read
    /// so every rollback command describes the state before ANY edit.
    struct BatchStep: Sendable {
        var action: Action
        var reason: String
        var targets: [String]
        var mtu: Int
        var plan: Plan
        var applied = false
        var verificationProblem: String?
        var kept = false
        var rolledBack = false
    }

    struct BatchReport: Sendable {
        var steps: [BatchStep]
        var changes: [NetworkReference.MetricChange]
        var notes: [String]
        var appliedCount: Int { steps.filter(\.applied).count }
        var keptCount: Int { steps.filter(\.kept).count }
        var rolledBackCount: Int { steps.filter(\.rolledBack).count }
    }

    /// Emitted at every slow boundary of the write path. A network admin
    /// prompt can sit for a minute; without these updates "applying" looks
    /// exactly like a hang.
    struct BatchProgress: Sendable {
        enum Phase: String, Sendable {
            case preparing, baseline, applying, verifying, measuring, deciding, done
        }
        var phase: Phase
        var completed: Int = 0
        var total: Int = 0
        var actionTitle: String?
        var detail: String = ""

        /// Monotonic across the whole sequence — the bar never jumps back.
        var fraction: Double {
            switch phase {
            case .preparing: return 0.02
            case .baseline: return 0.05 + 0.15 * share
            case .applying: return 0.20 + 0.40 * share
            case .verifying: return 0.60 + 0.10 * share
            case .measuring: return 0.70 + 0.20 * share
            case .deciding: return 0.91
            case .done: return 1
            }
        }

        private var share: Double {
            guard total > 0 else { return 0 }
            return min(1, max(0, Double(completed) / Double(total)))
        }
    }

    private struct BatchContext {
        var services: [Service] = []
        var device: String = ""
        var gateway: String?
        var dns: [String] = []
        var pac: (url: String, enabled: Bool) = ("", false)
        var mtu: Int?
        var mtuIsManual: Bool?
        var service: Service? {
            services.first { $0.device == device && !$0.disabled && isSafeServiceName($0.name) }
        }
    }

    private static func readBatchContext(needsMTUMode: Bool) async -> BatchContext {
        let services = await readServices()
        let route = await NetworkRouterInfo.current()
        let device = route.device ?? ""
        var context = BatchContext(services: services, device: device, gateway: route.gateway)
        if let service = context.service {
            context.dns = await readDNS(service: service.name)
            context.pac = await readPAC(service: service.name)
        }
        if !device.isEmpty {
            context.mtu = await readMTU(device: device)
            if needsMTUMode { context.mtuIsManual = mtuIsManuallyConfigured(device: device) }
        }
        return context
    }

    /// Read-only preview for the confirmation sheet.
    static func planBatch(_ steps: [NetworkOneClick.Step]) async -> [BatchStep] {
        let context = await readBatchContext(needsMTUMode: steps.contains { $0.action == .mtuFix })
        return steps.compactMap { step in
            let plan = Self.plan(
                action: step.action, service: context.service, device: context.device,
                target: step.targets, currentDNS: context.dns, currentPAC: context.pac,
                currentMTU: context.mtu, currentMTUIsManual: context.mtuIsManual,
                desiredMTU: step.mtu)
            return BatchStep(action: step.action, reason: step.reason,
                             targets: step.targets, mtu: step.mtu, plan: plan)
        }
    }

    /// pre-flight → one baseline → apply every plan → one verify pass → one
    /// after measurement → keep each action only if its own verdict metric
    /// improved. Sharing the baseline/after windows keeps one-click fast;
    /// the honest limitation is that simultaneous edits cannot be perfectly
    /// attributed to one action, so the UI says so before asking.
    static func runBatch(_ steps: [NetworkOneClick.Step], rounds: Int, host: String,
                         privilege: Privilege, apply: Bool = true,
                         progress: @escaping @Sendable (BatchProgress) -> Void = { _ in })
        async -> BatchReport {
        func emit(_ phase: BatchProgress.Phase, completed: Int = 0, total: Int = 0,
                  action: String? = nil, detail: String = "") {
            progress(BatchProgress(phase: phase, completed: completed, total: total,
                                   actionTitle: action, detail: detail))
        }
        emit(.preparing, total: steps.count)
        var report = BatchReport(steps: await planBatch(steps), changes: [], notes: [])
        guard apply else {
            report.notes.append(L("plan only — nothing changed"))
            emit(.done, detail: report.notes.last ?? "")
            return report
        }
        let context = await readBatchContext(needsMTUMode: steps.contains { $0.action == .mtuFix })
        var applicable: [Int] = []
        for index in report.steps.indices {
            let plan = report.steps[index].plan
            if plan.warnings.contains(where: { $0.hasPrefix("already") }) {
                report.notes.append("\(plan.action.title): \(plan.warnings.first ?? "already in target state")")
                continue
            }
            if plan.warnings.contains(where: { $0.hasPrefix("no usable") })
                || plan.warnings.contains(where: { $0.hasPrefix("no active") }) {
                report.notes.append("\(plan.action.title): plan incomplete, skipped")
                continue
            }
            if plan.isNoop || plan.applyCommands.isEmpty {
                report.notes.append("\(plan.action.title): nothing to do")
                continue
            }
            applicable.append(index)
        }
        guard !applicable.isEmpty else {
            report.notes.append(L("no safe action to apply"))
            emit(.done, detail: report.notes.last ?? "")
            return report
        }

        let ip = await NetworkEngine.resolveIPv4Async(host)
        let controlIP = context.gateway == ip ? nil : context.gateway
        var before: [NetworkEngine.RoundSample] = []
        for round in 1...rounds {
            emit(.baseline, completed: round, total: rounds,
                 detail: "\(round)/\(rounds)")
            if let sample = await NetworkEngine.sampleRound(host: host, ip: ip,
                                                            controlIP: controlIP) {
                before.append(sample)
            }
        }
        guard before.count >= 2 else {
            report.notes.append(L("baseline measurement failed — nothing was changed"))
            emit(.done, detail: report.notes.last ?? "")
            return report
        }

        // Apply and verify. A failed verification is rolled back immediately
        // and the action drops out of the verdict pass.
        var applied: [Int] = []
        for (position, index) in applicable.enumerated() {
            let step = report.steps[index]
            // Emitted before the potentially-blocking admin prompt: this is
            // the state the user needs to see while the system dialog is up.
            emit(.applying, completed: position + 1, total: applicable.count,
                 action: step.plan.action.title)
            do {
                _ = try await execute(step.plan.applyCommands, as: privilege)
            } catch {
                report.notes.append("\(step.plan.action.title): apply failed — "
                                    + error.localizedDescription)
                continue
            }
            report.steps[index].applied = true
            applied.append(index)
            emit(.verifying, completed: position + 1, total: applicable.count,
                 action: step.plan.action.title)
            if let problem = await verify(action: step.action, service: context.service,
                                          device: context.device, target: step.targets,
                                          desiredMTU: step.mtu) {
                _ = try? await execute(step.plan.rollbackCommands, as: privilege)
                report.steps[index].verificationProblem = problem
                report.steps[index].applied = false
                report.steps[index].rolledBack = true
                applied.removeAll { $0 == index }
                report.notes.append("\(step.plan.action.title): verification failed (\(problem)) — rolled back")
            }
        }
        guard !applied.isEmpty else {
            report.notes.append(L("no change survived verification"))
            emit(.done, detail: report.notes.last ?? "")
            return report
        }

        var after: [NetworkEngine.RoundSample] = []
        for round in 1...rounds {
            emit(.measuring, completed: round, total: rounds,
                 detail: "\(round)/\(rounds)")
            if let sample = await NetworkEngine.sampleRound(host: host, ip: ip,
                                                            controlIP: controlIP) {
                after.append(sample)
            }
        }
        guard after.count >= 2 else {
            // No evidence: restore everything rather than leaving edits behind.
            for index in applied.reversed() {
                _ = try? await execute(report.steps[index].plan.rollbackCommands, as: privilege)
                report.steps[index].rolledBack = true
            }
            report.notes.append(L("after measurement failed — all changes restored"))
            emit(.done, detail: report.notes.last ?? "")
            return report
        }

        let metrics: [(String, (NetworkEngine.RoundSample) -> Double)] = [
            ("dns", { $0.dns }), ("ttfb", { $0.ttfb }),
            ("tls", { $0.tls }), ("tcp", { $0.tcp }),
        ]
        for (name, key) in metrics {
            if let change = NetworkReference.unpaired(before: before.map(key),
                                                      after: after.map(key), metric: name) {
                report.changes.append(change)
            }
        }

        emit(.deciding, completed: applied.count, total: applied.count)
        // Decisions run in reverse apply order so a rollback cannot undo a
        // state a still-kept action depends on.
        for index in applied.reversed() {
            let step = report.steps[index]
            // proxy-off's verdict metric is measured without the system
            // proxy, so the verified PAC state decides (same exception as
            // NetworkOptimizer.run's single-action path).
            let improved = step.action == .proxyOff
                || report.changes.first(where: { $0.metric == step.action.primaryMetric })?
                    .verdict == .improved
            if improved {
                report.steps[index].kept = true
            } else if step.plan.rollbackCommands.isEmpty {
                // dns-flush has no inverse by design — say so instead of
                // claiming a restore that never happened.
                report.notes.append("\(step.plan.action.title): "
                                    + L("no improvement; this action has no inverse"))
            } else {
                _ = try? await execute(step.plan.rollbackCommands, as: privilege)
                report.steps[index].rolledBack = true
            }
        }
        report.notes.append(L("kept only actions whose verdict metric improved; reversible actions were restored"))
        emit(.done, detail: report.notes.last ?? "")
        return report
    }
}
