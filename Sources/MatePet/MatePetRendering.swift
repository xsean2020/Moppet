import Foundation

/// The small surface the host uses to drive a desktop pet. There are two
/// implementations:
///
/// - `MatePetEngine` — WKWebView + three.js/three-vrm (macOS 14 compatible)
/// - `MatePetNativeEngine` — RealityKit + VRMRealityKit (macOS 15+)
///
/// Keeping this protocol separate from either renderer is what lets the panel,
/// interaction layer and Brain integration stay identical while the rendering
/// backend is chosen at runtime.
@MainActor
public protocol MatePetRendering: AnyObject {
    var onEvent: ((MatePetEvent) -> Void)? { get set }
    var isPageReady: Bool { get }

    func startIfNeeded()
    func setState(_ state: MatePetState)
    func setTalking(_ talking: Bool)
    func say(_ text: String, seconds: Double?)
    func look(atNormalizedX x: Double, y: Double)

    func dragBegan()
    func dragMoved(dx: Double, dy: Double)
    func dragEnded(vx: Double, vy: Double)

    func poke(region: MatePetHitRegion, count: Int)
    func play(_ action: MatePetAction)

    /// 真实命中检测：把面板内点击点（NDC 坐标）投到渲染器上，报告是否
    /// 命中模型本体与命中区域。交互层据此门控 poke/pet——面板透明边角
    /// 的点击不触发任何宠物行为。
    /// - Parameters:
    ///   - ndcX: -1（左）… +1（右）
    ///   - ndcY: -1（下）… +1（上）
    ///   - aspect: 视图宽高比（native 相机构造射线用；web 忽略）
    ///   - completion: 主线程回调；`region == nil` 表示未命中
    func hitTest(ndcX: Double, ndcY: Double, aspect: Double,
                 completion: @escaping (_ hit: Bool, _ region: MatePetHitRegion?) -> Void)

    /// 模型轮廓命中网格是否已就绪（页面回传的低采样 alpha 网格）。
    /// web 渲染器提供；native 渲染器暂无网格。
    var hasPixelHitMask: Bool { get }

    /// 归一化坐标（x: 0=左…1=右，y: 0=顶…1=底）是否落在模型不透明像素上。
    /// 交互层 hitTest 据此把头像矩形里的透明像素放行给下层 App。
    func isModelPixel(x: Double, yFromTop: Double) -> Bool

    func setChibi(_ on: Bool)
    /// -1 = left, 0 = stop, +1 = right. The host moves the actual NSPanel.
    func setWalking(_ direction: Int)
    func setMuted(_ muted: Bool)
    func setPaused(_ paused: Bool)
    func audioUnlock()
    func syncPreferences()
}

public extension MatePetRendering {
    func say(_ text: String) { say(text, seconds: nil) }

    /// 无网格（native 渲染器 / 页面预热期）：保持旧的「头像矩形整体可点」行为。
    var hasPixelHitMask: Bool { false }
    func isModelPixel(x: Double, yFromTop: Double) -> Bool { true }
}

/// 低分辨率模型轮廓网格（页面 800ms 回传一份）。查询带一格 padding：
/// 抓取边缘更容错，也容忍刷新间隔内的姿态漂移（摆动 ≤1 格）。
public struct MatePetHitMask {
    let cols: Int
    let rows: Int
    let bits: [Bool]

    public init?(cols: Int, rows: Int, bits: [Bool]) {
        guard cols > 0, rows > 0, bits.count == cols * rows else { return nil }
        self.cols = cols
        self.rows = rows
        self.bits = bits
    }

    /// x: 0=左…1=右；yFromTop: 0=顶…1=底（与 canvas 行序一致）。
    public func hit(x: Double, yFromTop: Double, padding: Int = 1) -> Bool {
        let col = min(cols - 1, max(0, Int(x * Double(cols))))
        let row = min(rows - 1, max(0, Int(yFromTop * Double(rows))))
        for r in max(0, row - padding)...min(rows - 1, row + padding) {
            for c in max(0, col - padding)...min(cols - 1, col + padding) {
                if bits[r * cols + c] { return true }
            }
        }
        return false
    }
}