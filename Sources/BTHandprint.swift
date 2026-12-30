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

/// 主窗口、图标和轮盘共用白色掌印。指节、掌心裂隙和拇指断点都直接留空。
struct BTHandprint: View {
    var seed = HandprintCache.referenceSeed
    var mirrored = false
    var gravity: Angle = .zero

    var body: some View {
        GeometryReader { geometry in
            if let image = HandprintCache.image(seed: seed, mirrored: mirrored, gravity: gravity, size: geometry.size) {
                Image(decorative: image, scale: 2).resizable().interpolation(.high)
                    .shadow(color: .black.opacity(0.52), radius: 0.7, y: 0.5)
            }
        }
    }
}

@MainActor
enum HandprintCache {
    static let referenceSeed: UInt64 = 23

    // 竖直印痕的局部画布为 (220,600) 至 (700,1576)。按奇偶规则填充，长滴痕另随重力绘制。
    private static let contact = Path("""
        228 1024 m 229 999 230 991 243 994 c 264 993 277 1005 279 1013 c
        277 1052 277 1066 263 1079 c 261 1086 265 1090 263 1097 c 259 1122 263 1159 q
        263 1172 251 1172 252 1160 c 253 1153 248 1150 252 1145 c 247 1135 257 1129 249 1122 c
        253 1112 245 1114 250 1107 c 248 1093 241 1092 248 1088 c 249 1073 228 1059 234 1046 c
        231 1041 l 234 1037 l 227 1036 l 232 1030 l h

        384 696 m 393 689 l 405 652 430 691 412 738 c 410 744 423 755 422 777 c
        419 799 414 826 409 819 c 399 808 393 827 391 811 c 390 794 l 385 789 l
        393 783 386 780 393 775 c 393 764 405 743 392 741 c 376 747 363 715 393 718 c
        388 710 l 393 711 l h

        399 946 m 406 947 l 407 902 396 906 398 894 c 402 879 388 887 394 871 c
        387 860 400 858 394 844 c 391 835 404 841 405 836 c 414 807 425 835 432 853 c
        442 858 434 884 439 905 c 437 922 450 934 439 934 c 439 956 437 964 450 956 c
        466 953 469 945 468 931 c 468 876 461 804 464 766 c 466 735 455 726 465 716 c
        458 697 486 713 480 683 c 474 687 l 468 677 l 480 667 468 655 473 644 c
        480 591 503 612 495 624 c 507 629 504 666 498 687 c 505 701 505 728 504 746 c
        494 774 501 791 508 820 c 507 841 503 865 493 863 c 486 859 491 890 488 905 c
        488 914 497 926 503 925 c 496 912 l 492 882 499 881 508 893 c
        538 896 517 930 531 928 c 537 930 528 903 533 890 c 526 886 533 884 531 879 c
        535 861 539 862 539 889 c 539 830 539 785 534 764 c 553 759 532 749 547 725 c
        524 704 523 636 545 645 c 568 628 585 651 573 725 c 581 750 573 776 573 791 c
        574 858 577 931 q 595 927 593 957 609 951 c 616 949 603 925 617 929 c
        645 933 630 920 638 900 c 647 885 659 862 665 859 c 665 849 645 841 653 834 c
        671 807 675 840 683 789 c 687 770 676 785 657 782 c 642 782 648 754 657 747 c
        672 738 699 752 692 776 c 684 801 688 795 682 821 c 693 829 677 873 676 901 c
        671 937 671 869 665 890 c 656 927 669 940 643 959 c 656 970 660 991 650 1011 c
        646 1017 658 1020 650 1029 c 664 1073 642 1080 648 1105 c 645 1117 646 1144 639 1151 c
        638 1172 635 1193 630 1207 c 633 1223 l 627 1227 l 635 1247 605 1240 614 1254 c
        620 1273 595 1254 600 1268 c 599 1316 l 585 1317 l 583 1313 l 584 1358 573 1346 573 1329 c
        574 1294 561 1325 565 1349 c 562 1350 562 1363 561 1366 c 549 1366 l 535 1343 535 1324 535 1298 c
        532 1288 522 1285 516 1261 c 513 1252 517 1270 507 1273 c 505 1234 510 1201 505 1167 c
        503 1127 505 1040 493 1038 c 471 1028 478 1031 479 1062 c 479 1104 480 1134 480 1174 c
        480 1194 483 1191 494 1197 c 510 1229 484 1232 483 1238 c 480 1255 489 1253 483 1272 c
        476 1276 477 1261 475 1253 c 461 1271 456 1278 467 1338 c 467 1358 444 1365 444 1342 c
        445 1283 422 1276 421 1305 c 421 1330 419 1387 414 1375 c 413 1342 424 1284 407 1298 c
        401 1297 405 1273 401 1271 c 402 1293 l 394 1292 l 386 1273 386 1250 q
        367 1237 350 1211 350 1187 c 346 1198 346 1213 345 1233 c 334 1232 l
        330 1220 322 1216 322 1164 c 304 1153 305 1134 294 1114 c 297 1086 303 1089 333 1098 c
        352 1086 344 1115 353 1110 c 363 1103 374 1123 377 1108 c 377 1073 391 1111 407 1128 c
        412 1135 418 1117 424 1116 c 412 1112 414 1103 398 1102 c 391 1093 376 1082 379 1075 c
        389 1071 385 1057 404 1048 c 412 1047 407 1028 408 1002 c 398 987 397 970 399 946 c h

        446 922 m 439 907 463 895 457 919 c 461 953 448 931 446 922 c h
        412 925 m 418 918 419 927 419 948 c 410 947 412 936 412 925 c h
        473 864 m 471 852 483 857 482 870 c 477 887 481 915 474 909 c 471 896 477 884 473 864 c h
        475 915 m 489 932 l 480 931 l 489 948 l 482 947 l h
        562 874 m 566 856 568 900 570 925 c 565 928 559 892 562 874 c h
        414 1004 m 416 995 425 1002 422 1010 c 422 1047 425 1053 415 1041 c h
        430 1005 m 438 994 451 1011 467 1016 c 474 1019 471 1057 473 1091 c 452 1062 433 1050 428 1045 c h
        507 1009 m 507 1004 517 1003 517 1007 c 523 1030 530 1044 528 1069 c
        531 1124 533 1179 527 1196 c 522 1203 526 1224 513 1229 c 514 1162 511 1111 508 1073 c
        506 1064 519 1067 511 1040 c h
        525 1010 m 526 1002 531 1011 537 1006 c 540 1035 536 1050 538 1091 c 549 1103 541 1048 543 1042 c
        542 1071 564 1083 554 1114 c 548 1129 541 1122 542 1148 c 542 1159 537 1175 536 1171 c 533 1097 538 1053 525 1010 c h
        586 1008 m 591 1017 604 1009 604 1044 c 598 1033 580 1028 586 1008 c h
        609 1005 m 618 998 614 1040 614 1045 c 608 1052 607 1011 609 1005 c h
        332 1167 m 338 1160 337 1200 336 1210 c 331 1199 329 1181 332 1167 c h
        366 1171 m 369 1159 385 1144 376 1137 c 387 1143 386 1126 393 1133 c 404 1138 411 1135 429 1114 c
        421 1124 429 1142 415 1133 c 404 1150 396 1140 385 1152 c 374 1171 367 1173 366 1171 c h
        548 1296 m 555 1310 550 1347 q 545 1328 l h
        """)?.cgPath

    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 144
        return cache
    }()

    static func image(seed: UInt64, mirrored: Bool, gravity: Angle, size: CGSize) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1, gravity.degrees.isFinite else { return nil }
        let w = Int(min(640, max(80, (size.width * 2).rounded())))
        let h = Int(min(1024, max(120, (size.height * 2).rounded())))
        let turn = gravity.degrees.truncatingRemainder(dividingBy: 360)
        let angle = (Int((turn / 10).rounded()) + 36) % 36 * 10
        let key = "\(seed)|\(mirrored)|\(angle)|\(w)x\(h)" as NSString
        if let image = images.object(forKey: key) { return image }
        guard let contact, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let width = CGFloat(w), height = CGFloat(h)
        let sx = (width - 2) / 480 * (mirrored ? -1 : 1), sy = (height - 2) / 976
        let stamp = CGAffineTransform(translationX: width / 2, y: height / 2)
            .scaledBy(x: sx, y: sy).translatedBy(x: -460, y: -1088)
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(red: 0.94, green: 0.95, blue: 0.95, alpha: 1)
        context.saveGState()
        context.concatenate(stamp)
        context.addPath(contact)
        context.fillPath(using: .evenOdd)
        context.restoreGState()

        // 在屏幕坐标系抵消外层旋转，避免镜像和宽高比改变滴落方向。
        let fall = CGFloat(angle) * .pi / 180
        var random = SplitMix64(seed: seed)
        // 每条滴痕按根部位置、长度、粗细和自然偏移区分。
        let drops: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (339, 1211, 190, 11, 5), (397, 1278, 108, 7, 3), (481, 1248, 134, 5, 1),
            (510, 1243, 115, 6, 1), (554, 1340, 227, 13, 11), (591, 1290, 229, 12, 6)
        ]
        for (x, y, length, thickness, drift) in drops {
            let root = CGPoint(x: x, y: y).applying(stamp)
            let radius = max(0.63, abs(sx) * thickness / 2)
            let drop = length * sy * (seed == referenceSeed ? 1 : 0.63 + random.unit() * 0.37)
            let direction = fall + atan2(drift * sx, length * sy)
            let dx = sin(direction), dy = cos(direction)
            let xRoom = dx < 0 ? root.x : width - root.x
            let yRoom = dy < 0 ? root.y : height - root.y
            let end = min(drop, dx == 0 ? drop : (xRoom - radius - 1) / abs(dx),
                          dy == 0 ? drop : (yRoom - radius - 1) / abs(dy))
            context.saveGState()
            context.translateBy(x: root.x, y: root.y)
            context.rotate(by: -direction)
            context.move(to: .init(x: -radius, y: 0))
            context.addQuadCurve(to: .init(x: -radius, y: end - radius), control: .init(x: -radius * 0.6, y: end / 2))
            context.addArc(center: .init(x: 0, y: end - radius), radius: radius, startAngle: .pi, endAngle: 0, clockwise: true)
            context.addLine(to: .init(x: radius, y: 0))
            context.fillPath()
            context.restoreGState()
        }
        guard let image = context.makeImage() else { return nil }
        images.setObject(image, forKey: key, cost: image.bytesPerRow * h)
        return image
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
