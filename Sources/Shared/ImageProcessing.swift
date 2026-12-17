import AppKit
import Foundation
import ImageIO

/// 图片处理工具：缩略图生成与大图压缩
enum ImageProcessing {
    /// 只读图片元数据获取宽高，不触发整张图片解码
    static func imageDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// 生成列表用缩略图（最长边不超过 maxPixel），JPEG 编码减小体积。
    /// 使用 ImageIO 直接按目标尺寸解码，避免先把 4K 大图完整解码再缩放。
    static func thumbnailData(from data: Data, maxPixel: CGFloat = 160) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: thumb)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }

    /// 超大图片（> 6MB 或边长 > 4096）自动压缩，避免历史库无限膨胀；小图保持原样无损
    static func optimizedImageData(_ data: Data) -> (data: Data, width: Int, height: Int) {
        // 先只读元数据判断大小：普通截图/图片无需解码直接返回原数据
        let meta = imageDimensions(data)
        let w = meta?.width ?? 0
        let h = meta?.height ?? 0
        let maxSide = max(w, h)
        let tooLarge = data.count > 6 * 1024 * 1024 || maxSide > 4096
        guard tooLarge else { return (data, w, h) }
        guard let image = NSImage(data: data) else { return (data, w, h) }
        let scale = min(1, 4096 / CGFloat(maxSide))
        let tw = max(1, Int((CGFloat(w) * scale).rounded())), th = max(1, Int((CGFloat(h) * scale).rounded()))
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: tw, pixelsHigh: th,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return (data, w, h) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: tw, height: th).fill()
        image.draw(in: NSRect(x: 0, y: 0, width: tw, height: th), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        if let compressed = out.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            return (compressed, tw, th)
        }
        return (data, w, h)
    }
}
