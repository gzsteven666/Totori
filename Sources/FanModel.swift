import SwiftUI

// MARK: - 状态

@MainActor
final class FanModel: ObservableObject {
    static func shouldFinishBloom(current: Timer?, scheduled: Timer, progress: Double) -> Bool {
        current === scheduled && progress < 0.12
    }

    @Published private(set) var mode: FanMode = .convert
    @Published private(set) var items: [FanItem] = []
    @Published var highlighted: Int? = nil {
        didSet {
            drivePaw()
            // 换到另一片花瓣时给触控板一下轻触，手在拖拽时不看屏幕也知道已经选中。
            if highlighted != nil, highlighted != oldValue {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    // 龙猫小手：静止 → 探出 → 合拢 → 轻带
    enum PawPhase: Equatable { case idle, reach, grasp, pull }
    /// 位置和方向属于同一次取样。中心死区没有指针，也不选中花瓣。
    @Published private(set) var pointer: (point: CGPoint, angle: Double)?
    var pointerAngle: Double? { pointer?.angle }
    /// 被拖文件的图标（来自控制器）
    @Published var fileIcon: NSImage?
    @Published var fileLabel: String = ""
    @Published var pawPhase: PawPhase = .idle
    private var pawWork: [DispatchWorkItem] = []
    private var pawTarget: Int?

    @discardableResult
    func updatePointer(_ point: CGPoint) -> Int? {
        guard let angle = direction(at: point) else {
            if pointer != nil {
                pointer = nil
                drivePaw()
            }
            return nil
        }
        if pointer?.point != point {
            pointer = (point, angle)
            drivePaw()
        }
        return petalIndex(angle: angle)
    }

    /// 25ms 轮询不能重排同一目标的 60ms 合拢和 200ms 轻带。
    private func drivePaw() {
        let target = pointer == nil ? nil : highlighted
        let phase: PawPhase = pointer == nil ? .idle : .reach
        guard target != pawTarget || (target == nil && pawPhase != phase) else { return }
        pawWork.forEach { $0.cancel() }
        pawWork.removeAll()
        pawTarget = target
        pawPhase = phase
        guard let target else { return }
        for (delay, next) in [(0.06, PawPhase.grasp), (0.20, .pull)] {
            let work = DispatchWorkItem { [weak self] in
                guard self?.pawTarget == target else { return }
                self?.pawPhase = next
            }
            pawWork.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func resetPaw() {
        pointer = nil
        highlighted = nil
    }

    @Published var fileCount: Int = 0
    @Published private(set) var impactSources: [FileMetadataSnapshot] = []
    private var impactTask: Task<Void, Never>?

    func loadImpactSources(_ urls: [URL]) {
        clearImpactSources()
        impactTask = Task { [weak self] in
            let values = await ConversionImpact.read(urls)
            guard !Task.isCancelled, let self else { return }
            self.impactSources = values
            self.impactTask = nil
        }
    }

    func clearImpactSources() {
        impactTask?.cancel()
        impactTask = nil
        impactSources = []
    }

    func hint(for item: FanItem) -> String {
        if case .format(let format) = item {
            return ConversionImpact.text(format: format, sources: impactSources)
        }
        return item.hint
    }
    @Published var appeared = false
    /// 自检渲染用：固定冥滩手印的已逝时间（离屏渲染没有时间流逝）
    var debugPrintsElapsed: Double?
    /// 自检渲染用：固定冥滩选中花瓣涟漪/气泡的已逝时间
    var debugStirringTime: Double?
    /// 花瓣依次张开的进度（0→1），由定时器驱动，不依赖 SwiftUI 隐式动画
    @Published var bloom: Double = 1

    private static func petalSize(_ count: Int) -> CGSize {
        let width: CGFloat = count <= 8 ? 110 : (count <= 11 ? 100 : 88)
        return CGSize(width: width, height: max(52, width * 0.60))
    }

    var petalWidth: CGFloat { Self.petalSize(items.count).width }
    var petalHeight: CGFloat { Self.petalSize(items.count).height }

    var radius: CGFloat { FanModel.radiusFor(items: items.count) }

    /// 小轮盘把文件和提示上下排开。宽轮盘让文件沿内圈跟随，指针仍按原位置命中。
    var stacksPreview: Bool { radius < 268 }

    func previewPoint(at point: CGPoint) -> CGPoint {
        guard !items.isEmpty else { return point }
        let origin = center
        let x = point.x - origin.x, y = point.y - origin.y
        if stacksPreview {
            return CGPoint(x: origin.x + 22 * tanh(x / 90), y: origin.y - 44 + 13 * tanh(y / 90))
        }
        // 将文件卡片向外扩半个花瓣和 2pt 空隙。最远角仍在环内就不会挡住任何花瓣。
        let r = radius, length = max(1, hypot(x, y))
        let dx = abs(x) / length, dy = abs(y) / length
        let half = Self.hoverScale(forCount: items.count) / 2
        let w = petalWidth * half + 30, h = petalHeight * half + 30
        let cross = w * dy - h * dx
        let limit = sqrt(r * r - cross * cross) - w * dx - h * dy
        let distance = 166 + (limit - 166) * min(1, length / r)
        return CGPoint(x: origin.x + distance * x / length, y: origin.y + distance * y / length)
    }

    /// 说明使用两行副标题的占位，避开左右花瓣。实际文字保留自然换行。
    var captionFrame: CGRect {
        let c = center, stacked = stacksPreview
        let y = c.y + (stacked && pointer != nil ? 38 : 0)
        var width: CGFloat = 164
        if stacked {
            let scale = Self.hoverScale(forCount: items.count), r = radius
            for i in items.indices {
                let p = PetalGeometry.point(index: i, count: items.count, radius: r, center: c)
                if abs(p.y - y) < 33 + petalHeight * scale / 2 {
                    width = min(width, 2 * abs(p.x - c.x) - petalWidth * scale - 8)
                }
            }
        }
        return CGRect(x: c.x - width / 2, y: y - 33, width: width, height: 66)
    }

    /// 选中放大倍数。花瓣多时环本来就挤，放大幅度收小，避免整个环被撑大。
    static func hoverScale(forCount count: Int) -> CGFloat {
        if Palette.reduceMotion { return 1 }
        return count >= 12 ? 1.12 : 1.16
    }

    /// 未选中花瓣在有选中项时稍微退后，让被选中的那片自然“浮”出来。
    static let dimmedScale: CGFloat = 0.97

    /// 同一轮每帧要取多次半径。只缓存最近一组，花瓣数或系统减弱动态效果变化时重算。
    private static var lastRadius: (count: Int, scale: CGFloat, radius: CGFloat)?

    static func radiusFor(items count: Int) -> CGFloat {
        guard count > 1 else { return 140 }
        let scale = hoverScale(forCount: count)
        if let lastRadius, lastRadius.count == count, lastRadius.scale == scale { return lastRadius.radius }
        let size = petalSize(count)
        // 水平矩形，给其中一片选中放大留出间距。
        let radius = PetalGeometry.minimumRadius(count: count, width: size.width * (1 + scale) / 2,
                                                          height: size.height * (1 + scale) / 2)
        let result = ceil(max(140, radius))
        lastRadius = (count, scale, result)
        return result
    }

    var canvas: CGFloat { (radius + petalWidth * 0.74) * 2 }
    var center: CGPoint { CGPoint(x: canvas / 2, y: canvas / 2) }

    /// 只换内容；入场动画交给 Core Animation（与原版一致）
    func configure(mode: FanMode, items: [FanItem], fileCount: Int) {
        self.mode = mode
        self.items = items
        self.fileCount = fileCount
        appeared = true
        resetPaw()
    }

    private var bloomTimer: Timer?

    func dismiss() {
        resetPaw()
        clearImpactSources()
        bloomTimer?.invalidate()
        bloomTimer = nil
        appeared = false
    }

    /// 0 → 1 的时间轴，60Hz，约 0.45 秒；每片花瓣按 index 错开
    func runBloom() {
        bloomTimer?.invalidate()
        bloom = 0
        let started = Date()
        let duration = 0.45
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let elapsed = Date().timeIntervalSince(started)
                let progress = min(1, elapsed / duration)
                self.bloom = progress
                if progress >= 1 {
                    timer.invalidate()
                    self.bloomTimer = nil
                }
            }
        }
        // 兜底：若 150ms 内一帧都没走（定时器被系统节流），直接显示终态。
        // 只认本次的定时器：换键刷新会在 150ms 内重启时间轴，上一轮的兜底不能把新动画直接跳到终态。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak timer] in
            guard let self, let timer, Self.shouldFinishBloom(current: self.bloomTimer, scheduled: timer, progress: self.bloom) else { return }
            self.bloomTimer?.invalidate()
            self.bloomTimer = nil
            self.bloom = 1
            DiagLog.write("bloom 被节流，直接置终态")
        }
        RunLoop.main.add(timer, forMode: .common)
        bloomTimer = timer
    }

    /// 兼容旧调用
    func apply(mode: FanMode, items: [FanItem], fileCount: Int) {
        configure(mode: mode, items: items, fileCount: fileCount)
        runBloom()
    }

    func petalCenter(_ index: Int) -> CGPoint {
        PetalGeometry.point(index: index, count: items.count, radius: radius, center: center)
    }

    private func direction(at point: CGPoint) -> Double? {
        let origin = center
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        return hypot(dx, dy) < petalHeight * 0.75 ? nil : atan2(dy, dx)
    }

    func petalIndex(at point: CGPoint) -> Int? {
        direction(at: point).flatMap(petalIndex(angle:))
    }

    // 超出环也照样按方向选中。
    private func petalIndex(angle direction: Double) -> Int? {
        guard !items.isEmpty else { return nil }
        var angle = direction + Double.pi / 2
        if angle < 0 { angle += 2 * Double.pi }
        let step = 2 * Double.pi / Double(items.count)
        return Int((angle / step).rounded()) % items.count
    }

    func step(_ delta: Int) {
        guard !items.isEmpty else { return }
        let current = highlighted ?? -1
        var next = current + delta
        if next < 0 { next = items.count - 1 }
        if next >= items.count { next = 0 }
        highlighted = next
    }
}

