import Foundation
import Accelerate
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension Engine {
    // MARK: 图片

    static func imagePixelSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    /// 单张位图写出。编辑器保留系统默认质量，页面和封面沿用各自的 JPEG 参数。
    static func writeBitmap(_ image: CGImage, to url: URL, jpegQuality: Double? = nil) throws {
        let type = FormatCatalog.imageIdentifier(url.pathExtension.lowercased()) ?? UTType.png.identifier
        let quality = type == UTType.jpeg.identifier ? jpegQuality : nil
        try writeFrames(to: url, type: type, count: 1) {
            CGImageDestinationAddImage($0, image, quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
        }
    }

    static func writeFrames(to url: URL, type: String, count: Int,
                            _ add: (CGImageDestination) throws -> Void) throws {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, count, nil) else {
            throw ConversionError.failed("不支持输出为 \(type)")
        }
        try add(output)
        try ConversionCancellation.current?.check()
        guard CGImageDestinationFinalize(output) else {
            throw ConversionError.failed("写出失败：\(url.lastPathComponent)")
        }
    }

    func convertImage(_ image: CGImageSource?, stripMetadata: Bool) throws {
        progress(0.05)

        guard let imageSource = image ?? CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            throw ConversionError.failed("无法读取图片：\(source.lastPathComponent)")
        }

        // 只生成一次缩略图。直接交给目标编码器，省去中间 PNG 的压缩和再次解码。
        let pixelOnly = ["avif", "jp2"].contains(ext)
        let thumb = Self.downscaled(imageSource, maxSide: options.maxSide)
            ?? ((pixelOnly || ext == "webp") ? Self.orientationBaked(imageSource) : nil)
        if ext == "webp" {
            try writeWebP(imageSource, thumbnail: thumb, flattened: stripMetadata)
        } else {
            try Self.writeImage(imageSource: imageSource, thumbnail: thumb, to: destination,
                                type: FormatCatalog.imageIdentifier(ext) ?? UTType.png.identifier,
                                quality: options.jpegQuality, flattened: stripMetadata, decodedPixels: pixelOnly)
        }
        progress(1)
    }

    private func writeWebP(_ image: CGImageSource, thumbnail: CGImage?, flattened: Bool) throws {
        guard let cwebp = Shell.which("cwebp") else {
            throw ConversionError.toolMissing("需要 cwebp 才能输出 WebP（brew install webp）")
        }
        let quality = String(Int(min(1, max(0, options.jpegQuality)) * 100))
        let args = ["-quiet", "-q", quality, "-mt", "-o", destination.path]
        // cwebp 默认不带元数据。只为无须调整的单帧 RGB 选择直通，失败仍走原 PNG 路径。
        if thumbnail == nil, !flattened, options.maxSide == nil, CGImageSourceGetCount(image) == 1,
           let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
           (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1, props[kCGImagePropertyDepth] as? Int == 8,
           props[kCGImagePropertyColorModel] as? String == "RGB", props[kCGImagePropertyHasAlpha] as? Bool != true {
            let type = CGImageSourceGetType(image)
            if type == UTType.png.identifier as CFString, try Shell.run(cwebp, args + [source.path]).status == 0 { return }
            if type == UTType.jpeg.identifier as CFString, let pixels = Self.webPPixels(image),
               try Shell.run(cwebp, args + ["--", "-"], stdin: pixels).status == 0 { return }
        }
        let temp = destination.deletingLastPathComponent().appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        try Self.writeImage(imageSource: image, thumbnail: thumbnail, to: temp, type: UTType.png.identifier,
                            quality: 1, flattened: flattened)
        progress(0.4)
        let result = try Shell.run(cwebp, args + [temp.path])
        guard result.status == 0 else {
            throw ConversionError.failed("WebP 编码失败：\(result.stderr.suffix(300))")
        }
    }

    /// 仍由 ImageIO 解码，跳过无损中间图的压缩、写盘和解码。PPM 行间没有填充。
    static func webPPixels(_ source: CGImageSource) -> Data? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0, image.width <= 12_000_000 / image.height,
              image.bitsPerComponent == 8, let space = image.colorSpace, space.name == CGColorSpace.sRGB,
              var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 24, colorSpace: space,
                                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)) else { return nil }
        let row = image.width * 3
        let header = "P6\n\(image.width) \(image.height)\n255\n".utf8
        var pixels = Data(count: header.count + row * image.height)
        pixels.replaceSubrange(0..<header.count, with: header)
        let status = pixels.withUnsafeMutableBytes { raw in
            var buffer = vImage_Buffer(data: raw.baseAddress?.advanced(by: header.count),
                                       height: vImagePixelCount(image.height), width: vImagePixelCount(image.width), rowBytes: row)
            return vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoAllocate))
        }
        return status == kvImageNoError ? pixels : nil
    }

    /// EXIF 方向不是 1 时，返回按原始分辨率转正的位图；无需处理时返回 nil。
    static func orientationBaked(_ source: CGImageSource) -> CGImage? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let orientation = props[kCGImagePropertyOrientation] as? UInt32, orientation != 1,
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return downscaled(source, maxSide: CGFloat(max(width, height)))
    }

    /// 浮窗、文件列表和对比共用同一种解码规则，各入口自行限制预览尺寸。
    static func preview(_ url: URL, maxSide: CGFloat) -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary), !Task.isCancelled else { return nil }
        let image = downscaled(source, maxSide: maxSide, cacheImmediately: true)
        return Task.isCancelled ? nil : image
    }

    /// 需要缩边时，直接返回已校正方向的像素
    static func downscaled(_ source: CGImageSource, maxSide: CGFloat?, cacheImmediately: Bool = false) -> CGImage? {
        guard let maxSide, maxSide > 0 else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
        ]
        if cacheImmediately { options[kCGImageSourceShouldCacheImmediately] = true }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func writeImage(imageSource: CGImageSource, thumbnail: CGImage?, to url: URL,
                                   type: String, quality: Double, flattened: Bool,
                                   decodedPixels: Bool = false) throws {
        try ConversionCancellation.current?.check()
        // ImageIO 直接转写 AVIF/JP2 可能丢失方向。优先取已转正或清过元数据的像素。
        let pixels = thumbnail ?? (flattened ? flattenedImage(imageSource) : nil)
            ?? (decodedPixels ? CGImageSourceCreateImageAtIndex(imageSource, 0, nil) : nil)
        let count = pixels != nil || type == UTType.pdf.identifier ? 1 : CGImageSourceGetCount(imageSource)
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        try writeFrames(to: url, type: type, count: count) { output in
            if let pixels {
                CGImageDestinationAddImage(output, pixels, options)
            } else {
                for i in 0..<count {
                    try ConversionCancellation.current?.check()
                    CGImageDestinationAddImageFromSource(output, imageSource, i, options)
                }
            }
        }
    }

    /// 重绘一遍像素，丢掉 EXIF/GPS 等元数据
    static func flattenedImage(_ source: CGImageSource) -> CGImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

        // 清元数据前先把 EXIF 方向/镜像烘焙进像素，否则竖图会被"抹平"成横图
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32) ?? 1

        var pixels = image
        if orientation != 1 {
            let oriented = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation))
            // 默认输出会把旋转后的高位深图片降到 8 位，也可能改掉广色域。
            let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            let format: CIFormat = image.bitsPerComponent > 8 ? .RGBA16 : .RGBA8
            guard let baked = CIContext(options: nil).createCGImage(oriented, from: oriented.extent,
                                                                     format: format, colorSpace: space) else {
                return nil
            }
            pixels = baked
        }

        let width = pixels.width, height = pixels.height
        // 沿用原图色彩空间重绘，否则 Display P3 等广色域照片会被压成设备 RGB、颜色变淡；
        // 灰度/CMYK 等不能直接做 RGBA 画布的空间，退回 sRGB 并由 CoreGraphics 做色彩匹配。
        let source = pixels.colorSpace
        let usable = source.flatMap { $0.model == .rgb ? $0 : nil }
        let fallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        // 源图超过 8 位（16-bit PNG/TIFF、浮点 HDR）时用 16 位画布，否则渐变会出现色带；
        // 浮点源也落到 16 位整数，能保留的精度比 8 位多得多，且各输出格式都可写。
        let depth = pixels.bitsPerComponent > 8 ? 16 : 8
        func makeContext(space: CGColorSpace, bits: Int) -> CGContext? {
            CGContext(data: nil, width: width, height: height,
                      bitsPerComponent: bits, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let context = makeContext(space: usable ?? fallback, bits: depth)
            ?? makeContext(space: fallback, bits: depth)
            ?? makeContext(space: fallback, bits: 8) else { return nil }
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

}
