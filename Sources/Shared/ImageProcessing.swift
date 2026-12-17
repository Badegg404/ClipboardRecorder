import AppKit
import Foundation

/// 图片处理工具：缩略图生成与大图压缩
enum ImageProcessing {
    /// 生成列表用缩略图（最长边不超过 maxPixel），JPEG 编码减小体积
    static func thumbnailData(from data: Data, maxPixel: CGFloat = 160) -> Data? {
        guard let rep = NSBitmapImageRep(data: data) else { return nil }
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        guard w > 0, h > 0 else { return nil }
        let scale = min(1, maxPixel / max(w, h))
        let tw = max(1, Int((w * scale).rounded())), th = max(1, Int((h * scale).rounded()))
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: tw, pixelsHigh: th,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSGraphicsContext.current?.imageInterpolation = .high
        if let image = NSImage(data: data) {
            image.draw(in: NSRect(x: 0, y: 0, width: tw, height: th),
                       from: .zero, operation: .copy, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }

    /// 超大图片（> 6MB 或边长 > 4096）自动压缩，避免历史库无限膨胀；小图保持原样无损
    static func optimizedImageData(_ data: Data) -> (data: Data, width: Int, height: Int) {
        guard let rep = NSBitmapImageRep(data: data) else { return (data, 0, 0) }
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let maxSide = max(w, h)
        let tooLarge = data.count > 6 * 1024 * 1024 || maxSide > 4096
        guard tooLarge, let image = NSImage(data: data) else { return (data, w, h) }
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
