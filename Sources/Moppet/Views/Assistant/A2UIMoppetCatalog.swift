import SwiftUI
import A2UICore
import A2UISwiftUI
import BasicCatalog
import BasicCatalogSwiftUI
import JSONSchema

// MARK: - Moppet 自定义 A2UI catalog（P3）
//
// `metrics` / `tasks` 两个 DSL 宏在客户端渲染成 Moppet 原生数据卡：模型只写
// 一个词，数据全部来自本地（系统采样 / 任务调度器），不占模型输出 token。
//
// 为什么必须和 Basic 组件同处一本 catalog：v0.9.1 下组件只在 surface 的
// **默认** catalog 里解析（NodeResolver: `comp.catalogID ?? defaultCatalogID`，
// 逐组件 `catalogId` 路由是 v1.0 才有的）。未知类型会变成 `unknownType`
// 惰性节点——不解析属性、不渲染。所以 createSurface 指向的 catalog
// （`A2UIDSL.catalogURI`）必须同时包含 18 个基础组件与这两个自定义组件。
@MainActor
enum A2UIMoppetCatalog {

    /// 自定义组件没有模型侧属性（DSL 里 `metrics`/`tasks` 是零参数宏），
    /// 空对象 schema 接受任意属性集合——真正的数据由 builder 从本地状态读取。
    private static let customSchema = try! Schema(
        rawSchema: .object([:]),
        context: Context(dialect: .draft2020_12))

    static let metrics = ComponentImplementation(
        name: "Metrics",
        schema: customSchema,
        builder: { _ in MoppetMetricsCard() })

    static let tasks = ComponentImplementation(
        name: "Tasks",
        schema: customSchema,
        builder: { _ in MoppetTasksCard() })

    /// v0.9.1 基础组件 + Moppet 组件，共用一本 catalog（id = createSurface 的
    /// catalogId）。functions/themeSchema 沿用官方 v0.9.1 配置，Text h1–h5、
    /// 主题校验等行为与 Basic Catalog 完全一致。
    static let catalog = Catalog(
        id: A2UIDSL.catalogURI,
        protocolVersion: .v091,
        components: BasicCatalogImplementation.allComponents + [metrics, tasks],
        functions: V09BasicFunctions.makeFunctions(),
        themeSchema: V09BasicCatalog.themeSchema)

    /// processor 与 Surface 共用（顺序只有回退意义；默认 catalog 由 surface 指定）。
    static let all: [Catalog<ComponentImplementation>] = [catalog]
}

// MARK: - Metrics（系统指标卡）

/// `metrics` 宏：CPU / 内存 / 电量。CPU 是两次采样间的增量，先取一次建立
/// 基线再读，否则首帧恒为 0%。采样只做一次（聊天卡片是时点快照，不是仪表盘）。
private struct MoppetMetricsCard: View {
    @State private var snapshot: Snapshot?

    private struct Snapshot {
        let cpuUsage: Double
        let cores: Int
        let memoryUsed: Int64
        let memoryTotal: Int64
        let batteryPercentage: Double
        let batteryPresent: Bool
        let batteryPlugged: Bool
        let batteryCharging: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            if let snapshot {
                metricRow(
                    icon: "cpu",
                    title: PrototypeShell.text("CPU", "CPU"),
                    value: String(format: "%.0f%%", snapshot.cpuUsage * 100),
                    detail: String(format: PrototypeShell.text("%d cores", "%d 核"), snapshot.cores))
                metricRow(
                    icon: "memorychip",
                    title: PrototypeShell.text("Memory", "内存"),
                    value: Self.bytes(snapshot.memoryUsed),
                    detail: "/ " + Self.bytes(snapshot.memoryTotal))
                if snapshot.batteryPresent {
                    metricRow(
                        icon: snapshot.batteryCharging
                            ? "battery.100.bolt" : "battery.75",
                        title: PrototypeShell.text("Battery", "电量"),
                        value: String(format: "%.0f%%", snapshot.batteryPercentage),
                        detail: snapshot.batteryPlugged
                            ? (snapshot.batteryCharging
                                ? PrototypeShell.text("charging", "充电中")
                                : PrototypeShell.text("plugged in", "已接电源"))
                            : PrototypeShell.text("on battery", "电池供电"))
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(PrototypeShell.text("Sampling…", "正在采样…"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PrototypeShell.canvas.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
        .task { await sample() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
            Text(PrototypeShell.text("System", "系统状态"))
                .font(Airi.captionFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.muted)
            Spacer(minLength: 0)
        }
    }

    private func metricRow(icon: String, title: String, value: String, detail: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
                .frame(width: 14, alignment: .center)
            Text(title)
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.ink)
            Spacer(minLength: 0)
            Text(value)
                .font(Airi.monoCaption2Font.weight(.medium))
                .foregroundStyle(PrototypeShell.ink)
            Text(detail)
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
        }
    }

    private func sample() async {
        // CPU 是 delta：第一次调用只建立基线，等一个短窗口再取真实读数。
        _ = SystemStatus.cpu
        try? await Task.sleep(nanoseconds: 400_000_000)
        let cpu = SystemStatus.cpu
        let memory = SystemStatus.memory
        let battery = SystemStatus.battery
        snapshot = Snapshot(
            cpuUsage: min(1, max(0, cpu.usage)),
            cores: cpu.cores,
            memoryUsed: memory.usedBytes,
            memoryTotal: memory.totalBytes,
            batteryPercentage: min(100, max(0, battery.percentage)),
            batteryPresent: battery.present,
            batteryPlugged: battery.plugged,
            batteryCharging: battery.charging)
    }

    private static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
    }
}

// MARK: - Tasks（并行任务卡）

/// `tasks` 宏：任务车道的实时状态（§5.10）。任务列表本身是 @Observable，
/// body 读取即随调度器状态联动，不需要事件通道。
private struct MoppetTasksCard: View {
    var body: some View {
        let scheduler = ChatSessionStore.shared.scheduler
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up")
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Text(PrototypeShell.text("Parallel tasks", "并行任务"))
                    .font(Airi.captionFont.weight(.semibold))
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 0)
                Text("\(scheduler.tasks.count)")
                    .font(Airi.monoCaption2Font)
                    .foregroundStyle(PrototypeShell.muted)
            }
            if scheduler.tasks.isEmpty {
                Text(PrototypeShell.text("No tasks running", "当前没有运行中的任务"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.vertical, 2)
            } else {
                ForEach(scheduler.tasks) { task in
                    let stage = scheduler.stage(of: task)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Self.color(for: stage))
                            .frame(width: 5, height: 5)
                        Text(task.title)
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        Text(Self.label(for: stage))
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PrototypeShell.canvas.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
    }

    private static func label(for stage: BrainTask.Stage) -> String {
        switch stage {
        case .analyzing: return PrototypeShell.text("analyzing", "分析中")
        case .queued: return PrototypeShell.text("queued", "排队中")
        case .running: return PrototypeShell.text("running", "运行中")
        case .awaitingUser: return PrototypeShell.text("needs you", "等你确认")
        case .completed: return PrototypeShell.text("done", "已完成")
        case .failed: return PrototypeShell.text("failed", "失败")
        case .cancelled: return PrototypeShell.text("cancelled", "已取消")
        }
    }

    private static func color(for stage: BrainTask.Stage) -> Color {
        switch stage {
        case .running: return Airi.success
        case .awaitingUser: return PrototypeShell.warning
        case .failed: return PrototypeShell.danger
        case .analyzing, .queued, .completed, .cancelled: return PrototypeShell.muted
        }
    }
}