import SwiftUI

/// 连接相邻顶点的中点，以顶点为控制点平滑闭合，保留原轮廓的绕行方向。
private extension Path {
    init(smoothing points: [CGPoint]) {
        self.init()
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        guard let first = points.first, let last = points.last else { return }
        move(to: mid(last, first))
        for i in points.indices {
            addQuadCurve(to: mid(points[i], points[(i + 1) % points.count]), control: points[i])
        }
        closeSubpath()
    }
}

/// 原创的湿掌印。以 100 × 150 为局部坐标，镜像时同时反转重力，旋转后水珠仍朝下。
struct HandprintShape: Shape {
    var seed: UInt64 = 1
    var mirrored = false
    var gravity: Angle = .zero

    func path(in rect: CGRect) -> Path {
        var random = SplitMix64(seed: seed)
        func jitter(_ amount: CGFloat) -> CGFloat { (2 * random.unit() - 1) * amount }
        func stain(_ points: [(CGFloat, CGFloat)]) -> Path {
            Path(smoothing: points.map { CGPoint(x: $0.0 + jitter(0.82), y: $0.1 + jitter(0.82)) })
        }
        // 掌根、掌骨与拇指球的受力区连成偏心的洼地，拇指内侧留一道没压实的空隙。
        var hand = stain([(16, 71), (23, 66), (32, 65), (39, 61), (50, 62), (58, 63), (67, 65),
                          (70, 69), (67, 76), (55, 82), (51, 92), (56, 85), (65, 81), (72, 75),
                          (82, 72), (81, 82), (74, 95), (70, 107), (65, 114), (56, 116), (50, 114),
                          (42, 118), (33, 113), (27, 106), (25, 95), (18, 86), (17, 78)])
        // 由根到尖的接触带。指节轻、指腹重。食指与中指的弧度也不同。
        let digits: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (22, 73, 7, 33, 4.6), (34, 69, 25, 16, 5.5), (48, 67, 48, 6, 5.9),
            (61, 70, 73, 15, 5.7), (71, 89, 93, 55, 6.5)
        ]
        for (x, y, tx, ty, radius) in digits {
            let dx = tx - x + jitter(1.6), dy = ty - y + jitter(2.5)
            let length = hypot(dx, dy)
            let transform = CGAffineTransform(translationX: x, y: y).rotated(by: atan2(dx, -dy))
            let r = radius + jitter(0.5), bend = jitter(3.1)
            let gap = random.unit() > 0.2 ? 0.07 + jitter(0.07) : -0.05
            func pad(_ from: CGFloat, _ to: CGFloat, _ width: CGFloat) {
                let p: [(CGFloat, CGFloat)] = [(-0.55, 0), (-0.96, 0.16), (-0.62, 0.42), (-1, 0.72),
                    (-0.93, 0.9), (-0.5, 1), (0.4, 1), (0.9, 0.91), (1, 0.68), (0.67, 0.28), (0.76, 0.05), (0.3, -0.05)]
                let path = stain(p.map { u, v in
                    let t = from + (to - from) * v
                    return (u * width + bend * sin(t * .pi), -length * t)
                })
                hand.addPath(path, transform: transform)
            }
            pad(0, 0.53, r * 0.65)
            pad(0.50 + gap, 1, r)
        }
        // 掌根干痕反向绕行，从非零填充区域扣除。
        let dry = stain([(33, 109), (40, 104), (46, 92), (47, 94), (44, 103), (50, 102), (40, 106), (38, 110)])
        hand.addPath(dry.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 86, ty: 0)))
        let fall = CGFloat(mirrored ? gravity.radians : -gravity.radians)
        for i in 0..<36 {
            let a = random.unit() * 2 * .pi
            let x = 49 + cos(a) * (32 + random.unit() * 14), y = 76 + sin(a) * (45 + random.unit() * 16)
            let r = 0.32 + pow(random.unit(), 3) * 1.45
            hand.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            if i < 4 {
                let start = CGPoint(x: 47 + jitter(16), y: 100 + jitter(7))
                let d = min(16 + 21 * random.unit(), 144 - start.y, 95 - start.x, start.x - 5)
                let trail = stain([(-1.8, -4), (2.3, -4), (0.36, 9), (1.1, d), (0, d + 2), (-1.3, d), (-0.55, 8)])
                hand.addPath(trail, transform: CGAffineTransform(translationX: start.x, y: start.y).rotated(by: fall))
            }
        }
        return hand.applying(CGAffineTransform(translationX: mirrored ? rect.maxX : rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / (mirrored ? -100 : 100), y: rect.height / 150))
    }
}

/// 图标、拖放区和轮盘共用湿掌印。缓存以成本和数量为限，长时间转码时旧图可淘汰。
struct BTHandprint: View {
    var seed: UInt64 = 1
    var mirrored = false
    var gravity: Angle = .zero

    var body: some View {
        GeometryReader { geometry in
            if let image = HandprintCache.image(seed: seed, mirrored: mirrored, gravity: gravity, size: geometry.size) {
                Image(decorative: image, scale: 2).resizable().interpolation(.high)
                    .shadow(color: .white.opacity(0.45), radius: 0.65, y: 0.65)
            }
        }
    }
}

@MainActor
enum HandprintCache {
    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 144
        return cache
    }()

    static func image(seed: UInt64, mirrored: Bool, gravity: Angle, size: CGSize) -> CGImage? {
        guard size.width > 1, size.height > 1, gravity.degrees.isFinite else { return nil }
        let w = Int(min(640, max(80, (size.width * 2).rounded())))
        let h = Int(min(1024, max(120, (size.height * 2).rounded())))
        let turn = gravity.degrees.truncatingRemainder(dividingBy: 360)
        let angle = (Int((turn / 10).rounded()) + 36) % 36 * 10
        let key = "\(seed)|\(mirrored)|\(angle)|\(w)x\(h)" as NSString
        if let image = images.object(forKey: key) { return image }
        let shape = HandprintShape(seed: seed, mirrored: mirrored, gravity: .degrees(Double(angle)))
        guard let image = render(shape, w, h) else { return nil }
        images.setObject(image, forKey: key, cost: image.bytesPerRow * h)
        return image
    }

    /// 由接触面的高度差确定反射方向，让薄边、指腹和深色积液各有不同的亮度。
    private static func render(_ shape: HandprintShape, _ w: Int, _ h: Int) -> CGImage? {
        guard let mask = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let ink = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(mask) {} }
        mask.clear(CGRect(x: 0, y: 0, width: w, height: h))
        mask.setFillColor(gray: 1, alpha: 1)
        mask.translateBy(x: 0, y: CGFloat(h))
        mask.scaleBy(x: 1, y: -1)
        let area = CGRect(x: 1, y: 1, width: w - 2, height: h - 2)
        mask.clip(to: area)
        mask.addPath(shape.path(in: area).cgPath)
        mask.fillPath()
        // 双向距离变换。仅采样带一圈留白的图形，水平、竖直和对角邻居始终在图内。
        let interior = (w + 1)..<(w * h - w - 1)
        var height = [Float](repeating: 0, count: w * h)
        for i in interior where ink[i] > 0 {
            height[i] = min(height[i - 1], height[i - w], min(height[i - w - 1], height[i - w + 1]) + 0.414) + Float(ink[i]) / 255
        }
        for i in interior.reversed() where ink[i] > 0 {
            height[i] = min(height[i], min(height[i + 1], height[i + w]) + 1, min(height[i + w + 1], height[i + w - 1]) + 1.414)
        }
        // 将像素距离换回局部坐标，避免小图的油膜边缘变成整圈白线。
        let unit = Float(w) / 100
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var random = SplitMix64(seed: shape.seed)
        for i in interior where ink[i] > 0 {
            let x = Float(i % w) / unit, y = Float(i / w) / unit
            let d = height[i] / unit
            let jitter = Float(random.unit()) - 0.5
            let a = (height[i + 1] - height[i - 1]) * 0.48, b = (height[i + w] - height[i - w]) * 0.48
            let ripple = sin(0.15 * x + 0.10 * y) + 0.55 * sin(0.32 * y - 0.18 * x) + 0.2 * sin(0.77 * x + 0.41 * y)
            let rim = max(0, 1 - d / 3.1)
            let light = (b * 0.8 - a * 0.65) * rim
            let horizon = 0.33 * sin((x - 0.6 * y) * 0.165) + 0.22 * ripple + 0.014 * jitter + light
            let sky = min(1, max(0, 0.5 + 7 * (horizon - 0.24)))
            let flare = max(0, 1 - abs(horizon - 0.35) * 17) * (0.33 + 0.67 * rim)
            let air = max(0, 1 - abs(d - 1.4) * 1.2) * (0.57 + 0.38 * ripple)
            let shine = 3 + sky * (49 + 12 * ripple) + 190 * flare + 85 * air + 27 * rim + 4 * jitter
            let tint: Float = light > 0.19 ? -0.18 : 0.13
            let alpha = Float(ink[i]) / 255
            pixels[4 * i] = UInt8(clamping: Int(min(255, shine * (1 - tint)) * alpha))
            pixels[4 * i + 1] = UInt8(clamping: Int(min(255, shine) * alpha))
            pixels[4 * i + 2] = UInt8(clamping: Int(min(255, shine * (1 + tint)) * alpha))
            pixels[4 * i + 3] = ink[i]
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * w,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// 颗粒噪点纹理：一张随机灰度的小图平铺使用，固定种子生成，只生成一次。
enum Grain {
    static let image: CGImage? = {
        let size = 160
        var random = SplitMix64(seed: 0x6A1A)
        var pixels = [UInt8](repeating: 0, count: size * size)
        for i in pixels.indices {
            // 两次取平均让分布更集中在中灰，颗粒不那么刺眼
            pixels[i] = UInt8((random.unit() + random.unit()) / 2 * 255)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}

/// 在一块区域里陆续浮现、停留再消散的手印。纯粹由时间推算，不保存状态：
/// 第 k 个手印在 k × `interval` 秒出现，位置和朝向由种子决定，`life` 秒后淡出。
/// `active` 为 false 时暂停并隐藏；系统开“减少动态效果”时只显示几只静止的手印。
struct HandprintField: View {
    var active: Bool
    var interval: Double = 0.55
    var life: Double = 3.2
    var size: CGFloat = 34
    var maxOpacity: Double = 0.55
    @State private var start = Date()

    var body: some View {
        GeometryReader { geometry in
            if active {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: Palette.reduceMotion)) { context in
                    let elapsed = Palette.reduceMotion ? life * 0.5 : context.date.timeIntervalSince(start)
                    let newest = Int(elapsed / interval)
                    let oldest = max(0, newest - Int(life / interval))
                    ZStack {
                        ForEach(oldest...max(oldest, newest), id: \.self) { index in
                            let age = elapsed - Double(index) * interval
                            handprint(index: index, age: age, in: geometry.size)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: active) { isActive in if isActive { start = Date() } }
        .onAppear { start = Date() }
    }

    @ViewBuilder
    private func handprint(index: Int, age: Double, in area: CGSize) -> some View {
        var random = SplitMix64(seed: UInt64(index) &* 2654435761 &+ 17)
        let x = size / 2 + random.unit() * max(1, area.width - size)
        let y = size / 2 + random.unit() * max(1, area.height - size)
        let rotation = (random.unit() - 0.5) * 70
        let scale = 0.85 + random.unit() * 0.3
        // 0.25 秒浮现，最后 0.8 秒消散
        let fadeIn = min(1, max(0, age / 0.25))
        let fadeOut = min(1, max(0, (life - age) / 0.8))
        BTHandprint(seed: UInt64(index) &+ 101, mirrored: index % 2 == 1, gravity: .degrees(rotation))
            .frame(width: size * scale * 0.62, height: size * scale)
            .rotationEffect(.degrees(rotation))
            .scaleEffect(0.9 + 0.1 * fadeIn)
            .opacity(maxOpacity * fadeIn * fadeOut)
            .position(x: x, y: y)
    }
}

/// 冥滩主题的花瓣：一坨不规则的焦油，底部有几处正往下拉丝、滴落。
///
/// 轮廓用低频起伏（大致形状）叠高频抖动（毛糙边缘），每片花瓣都不一样（按种子固定）；
/// 滴痕根部宽、很快收成细丝，末端挂一颗拉长的水滴，有的水滴已经和丝断开、正在下落。
/// `body` 是主体在整个矩形里所占的高度比例，剩下的空间留给滴痕。
struct TarBlobShape: Shape {
    var seed: UInt64 = 1
    var body: CGFloat = 0.62
    /// 只要主体轮廓（描边用）：滴痕不描边
    var outlineOnly = false

    func path(in rect: CGRect) -> Path {
        var random = SplitMix64(seed: seed &+ 0x5EED)
        func jitter(_ amount: CGFloat) -> CGFloat { (random.unit() - 0.5) * 2 * amount }
        let bodyHeight = rect.height * body
        let center = CGPoint(x: rect.midX, y: rect.minY + bodyHeight / 2)
        let rx = rect.width / 2 * 0.95, ry = bodyHeight / 2 * 0.92
        let phase = Double(random.unit()) * 6

        let corners = 56
        var outline: [CGPoint] = []
        for i in 0..<corners {
            let t = Double(i) / Double(corners) * 2 * .pi
            let wobble = CGFloat(sin(t * 3 + phase)) * 0.07 + CGFloat(sin(t * 5 + phase * 2)) * 0.04
            let k = 1 + wobble + jitter(0.025)
            outline.append(CGPoint(x: center.x + CGFloat(cos(t)) * rx * (1 + (k - 1) * 0.5),
                                   y: center.y + CGFloat(sin(t)) * ry * k))
        }
        var path = Path(smoothing: outline)
        if outlineOnly { return path }

        let drips = 2 + Int(random.unit() * 3)
        for index in 0..<drips {
            let slot = (CGFloat(index) + 0.5) / CGFloat(drips)
            let x = rect.minX + rect.width * (0.2 + slot * 0.6 + jitter(0.06))
            let dx = (x - center.x) / rx
            let edgeY = center.y + ry * CGFloat(sqrt(max(0, 1 - Double(dx * dx)))) * 0.9
            let thick = rect.width * (0.03 + random.unit() * 0.03)
            let reach = (rect.maxY - edgeY) * (0.3 + random.unit() * 0.62)
            guard reach > thick * 2 else { continue }
            // 根部宽、迅速收细成丝；整条略微往一侧偏，不是笔直的柱子
            let rootHalf = thick * (1.0 + random.unit() * 0.5), stringHalf = max(0.6, thick * 0.24)
            let top = edgeY - thick * 1.5
            let sway = jitter(thick * 0.6)
            let bottom = edgeY + reach
            // 走向和主体轮廓一致（右侧向下、底边向左、左侧向上），按非零规则和主体合成一体
            path.move(to: CGPoint(x: x + rootHalf, y: top))
            path.addQuadCurve(to: CGPoint(x: x + sway + stringHalf, y: edgeY + reach * 0.45),
                              control: CGPoint(x: x + stringHalf * 2, y: edgeY + thick * 0.4))
            path.addLine(to: CGPoint(x: x + sway + stringHalf, y: bottom))
            path.addLine(to: CGPoint(x: x + sway - stringHalf, y: bottom))
            path.addLine(to: CGPoint(x: x + sway - stringHalf, y: edgeY + reach * 0.45))
            path.addQuadCurve(to: CGPoint(x: x - rootHalf, y: top),
                              control: CGPoint(x: x - stringHalf * 2, y: edgeY + thick * 0.4))
            path.closeSubpath()
            // 末端一颗拉长的水滴；约三成已经断开、在丝下方一点正往下掉
            let bead = thick * (0.6 + random.unit() * 0.3)
            let falling = random.unit() < 0.3
            let beadTop = falling ? min(rect.maxY - bead * 3, bottom + thick * 1.2) : bottom - bead * 0.8
            path.addEllipse(in: CGRect(x: x + sway - bead, y: beadTop, width: bead * 2, height: bead * 2.8))
        }
        return path
    }
}

/// 焦油花瓣的外观：哑光近黑，表面只有一层很淡的油膜（偏紫、偏青、偏金的细微色移），
/// 加颗粒噪点；没有卡通式的白色高光点。选中时只亮起一圈细细的暖白描边，不发光。
struct TarPetal: View {
    var seed: UInt64
    var hot: Bool
    var bodyRatio: CGFloat = 0.62

    var body: some View {
        let shape = TarBlobShape(seed: seed, body: bodyRatio)
        let outline = TarBlobShape(seed: seed, body: bodyRatio, outlineOnly: true)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(red: 0.085, green: 0.085, blue: 0.09),
                                               Color(red: 0.025, green: 0.025, blue: 0.028)],
                                      startPoint: .top, endPoint: .bottom))
            // 油膜：贴着上缘一道很淡的彩色反光，像焦油表面的油光
            outline
                .stroke(LinearGradient(colors: [Color(red: 0.55, green: 0.45, blue: 0.75).opacity(0.55),
                                                Color(red: 0.35, green: 0.65, blue: 0.70).opacity(0.45),
                                                Color(red: 0.80, green: 0.66, blue: 0.40).opacity(0.45)],
                                       startPoint: .leading, endPoint: .trailing),
                        lineWidth: 5)
                .blur(radius: 3)
                .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                .mask(shape)
            // 极淡的斑驳，只打破纯黑的平面感，不能多，否则焦油会变成灰色的毡子
            if let grain = Grain.image {
                Image(decorative: grain, scale: 0.25).resizable(resizingMode: .tile)
                    .interpolation(.high).opacity(0.07).blendMode(.screen).mask(shape)
            }
            outline.stroke(hot ? Color(red: 0.93, green: 0.88, blue: 0.76) : Color.white.opacity(0.07),
                           lineWidth: hot ? 1 : 0.5)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.55), radius: 3, y: 2)
    }
}

/// 冥滩：被选中的焦油花瓣表面的动静。
///
/// - 涟漪：选中那一刻从焦油中心荡开一圈，之后每 2.4 秒再轻轻荡一圈；画成扁椭圆，像从斜上方看液面；
/// - 冒泡：每隔一会儿有一个小气泡从焦油底部浮上来，到表面后破开成一圈小环再消失，像底下有东西在动。
/// 全部裁在焦油主体轮廓里，不碰滴痕。按时间推算，不保存状态；系统开“减少动态效果”时只留一圈静止的淡涟漪。
struct TarStirring: View {
    var seed: UInt64
    var bodyRatio: CGFloat
    var since: Date
    /// 自检渲染用：固定已逝时间（离屏渲染没有时间流逝）
    var fixedTime: Double? = nil

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let bodyHeight = size.height * bodyRatio
            let center = CGPoint(x: size.width / 2, y: bodyHeight * 0.55)
            Group {
                if Palette.reduceMotion {
                    ripple(progress: 0.5, strength: 0.5, center: center, size: size, bodyHeight: bodyHeight)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let t = fixedTime ?? max(0, context.date.timeIntervalSince(since))
                        ZStack {
                            // 第一圈最明显，之后的较淡
                            let period = 2.4
                            let cycle = Int(t / period)
                            let local = t - Double(cycle) * period
                            ripple(progress: local / 1.6, strength: cycle == 0 ? 1 : 0.55,
                                   center: center, size: size, bodyHeight: bodyHeight)
                            ripple(progress: (local - 0.28) / 1.6, strength: cycle == 0 ? 0.6 : 0.3,
                                   center: center, size: size, bodyHeight: bodyHeight)
                            bubbles(time: t, size: size, bodyHeight: bodyHeight)
                        }
                    }
                }
            }
            // clipShape 比 mask 便宜（不需要额外的离屏图层）；轮廓缓存起来，不每帧重算
            .clipShape(TarOutlineCache.outline(seed: seed, body: bodyRatio, size: size))
        }
        .allowsHitTesting(false)
    }

    /// 一圈涟漪：progress 从 0 到 1 由中心扩到边缘并淡出
    @ViewBuilder
    private func ripple(progress: Double, strength: Double, center: CGPoint, size: CGSize, bodyHeight: CGFloat) -> some View {
        if progress > 0, progress < 1 {
            let eased = 1 - pow(1 - progress, 2.2)
            let width = size.width * 0.95 * CGFloat(eased)
            Ellipse()
                // 不加模糊（每帧模糊开销大），靠线宽变细和透明度衰减表现扩散变淡
                .stroke(Color.white.opacity(0.26 * strength * (1 - progress)), lineWidth: 1.2 - CGFloat(progress) * 0.6)
                .frame(width: width, height: width * bodyHeight / size.width * 0.75)
                .position(center)
        }
    }

    /// 气泡：每 0.9 秒一个，各自用 0.9 秒浮到表面，再用 0.3 秒破开
    private func bubbles(time: Double, size: CGSize, bodyHeight: CGFloat) -> some View {
        let interval = 0.9, rise = 0.9, pop = 0.3
        let newest = Int(time / interval)
        return ZStack {
            ForEach(max(0, newest - 2)...newest, id: \.self) { index in
                let age = time - Double(index) * interval
                // 刚选中的前 0.4 秒不冒泡，让第一圈涟漪先出现
                if index > 0 || time > 0.4 {
                    bubble(index: index, age: age, rise: rise, pop: pop, size: size, bodyHeight: bodyHeight)
                }
            }
        }
    }

    @ViewBuilder
    private func bubble(index: Int, age: Double, rise: Double, pop: Double, size: CGSize, bodyHeight: CGFloat) -> some View {
        var random = SplitMix64(seed: seed &+ UInt64(index) &* 0x2545F491)
        // 约一半的时段不冒泡，显得是“偶尔”
        let shows = random.unit() < 0.55
        let x = size.width * (0.22 + random.unit() * 0.56)
        let radius = 1.6 + random.unit() * 1.6
        let startY = bodyHeight * 0.86, surfaceY = bodyHeight * (0.3 + random.unit() * 0.15)
        if shows && age >= 0 && age < rise + pop {
            if age < rise {
                let p = CGFloat(age / rise)
                let y = startY + (surfaceY - startY) * (1 - pow(1 - p, 2))
                Circle()
                    .fill(Color.black.opacity(0.6))
                    .overlay(Circle().stroke(Color.white.opacity(0.38), lineWidth: 0.6))
                    .overlay(Circle().fill(Color.white.opacity(0.5)).frame(width: radius * 0.6, height: radius * 0.6)
                        .offset(x: -radius * 0.3, y: -radius * 0.3))
                    .frame(width: radius * 2 * (0.7 + 0.3 * p), height: radius * 2 * (0.7 + 0.3 * p))
                    .position(x: x + CGFloat(sin(age * 9 + Double(index))) * 0.8, y: y)
                    .opacity(Double(min(1, p * 4)))
            } else {
                // 破开：一圈小环扩开后消失
                let p = (age - rise) / pop
                Ellipse()
                    .stroke(Color.white.opacity(0.4 * (1 - p)), lineWidth: 0.7)
                    .frame(width: radius * 2 * (1 + 2.2 * CGFloat(p)), height: radius * (1 + 2.2 * CGFloat(p)))
                    .position(x: x, y: surfaceY)
            }
        }
    }
}

/// 焦油花瓣主体轮廓的缓存：选中花瓣每帧都要用它裁切涟漪和气泡，轮廓本身不会变
@MainActor
enum TarOutlineCache {
    private static var paths: [String: Path] = [:]

    static func outline(seed: UInt64, body: CGFloat, size: CGSize) -> Path {
        let key = "\(seed)|\(Int(body * 1000))|\(Int(size.width))x\(Int(size.height))"
        if let cached = paths[key] { return cached }
        let path = TarBlobShape(seed: seed, body: body, outlineOnly: true).path(in: CGRect(origin: .zero, size: size))
        paths[key] = path
        return path
    }
}
