import AppKit
import Foundation

// 生成 AppIcon.iconset：暖橙渐变背景（胡萝卜主题）+ 保留线条兔主体 + 右下角胡萝卜
// 用法：swiftc make-icon.swift -o make-icon && ./make-icon <iconset目录>

let args = CommandLine.arguments
guard args.count > 1 else { fputs("usage: make-icon <iconset-dir>\n", stderr); exit(1) }
let outDir = args[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// 加载参考图（线条兔主体，透明背景，需保留）
let refURL = URL(fileURLWithPath: "/tmp/rabbit_ref.png")
guard let srcImg = CGImageSourceCreateWithURL(refURL as CFURL, nil),
      let refCG = CGImageSourceCreateImageAtIndex(srcImg, 0, nil) else {
    fputs("ERROR: 无法加载 /tmp/rabbit_ref.png\n", stderr); exit(1)
}

func drawIcon(px: Int) -> NSBitmapImageRep {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    // 圆角裁剪（Big Sur+ squircle 观感）
    let bgPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s),
                        cornerWidth: s * 0.225, cornerHeight: s * 0.225, transform: nil)
    cg.addPath(bgPath)
    cg.closePath()
    cg.clip()

    // 背景：柔和杏金渐变（顶部浅杏 → 底部暖橙，低饱和更耐看）
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [CGColor(red: 1.00, green: 0.88, blue: 0.70, alpha: 1) as CFTypeRef,
                                        CGColor(red: 0.99, green: 0.74, blue: 0.48, alpha: 1) as CFTypeRef,
                                        CGColor(red: 0.93, green: 0.56, blue: 0.33, alpha: 1) as CFTypeRef] as CFArray,
                               locations: [0, 0.55, 1])!
    cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])

    // 顶部柔光（半透明白）
    if let light = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.42) as CFTypeRef,
                                       CGColor(red: 1, green: 1, blue: 1, alpha: 0) as CFTypeRef] as CFArray,
                              locations: [0, 1])! as Optional<CGGradient> {
        cg.drawLinearGradient(light, start: CGPoint(x: 0, y: s * 1.05), end: CGPoint(x: 0, y: s * 0.62), options: [])
    }
    // 底部暗角（半透明黑，增加层次；alpha 减淡避免过重）
    if let dark = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [CGColor(red: 0, green: 0, blue: 0, alpha: 0) as CFTypeRef,
                                      CGColor(red: 0.30, green: 0.10, blue: 0.04, alpha: 0.15) as CFTypeRef] as CFArray,
                             locations: [0, 1])! as Optional<CGGradient> {
        cg.drawLinearGradient(dark, start: CGPoint(x: 0, y: s * 0.72), end: CGPoint(x: 0, y: s * 0.03), options: [])
    }

    // 兔子主体：保留线条，放大居中，带柔和暖影
    let imgW = CGFloat(refCG.width), imgH = CGFloat(refCG.height)
    let targetSize = s * 0.86
    let sc = targetSize / max(imgW, imgH)
    // 垂直略上移，给右下角胡萝卜留空间
    let drawRect = CGRect(x: (s - imgW * sc) / 2, y: (s - imgH * sc) * 0.56,
                          width: imgW * sc, height: imgH * sc)
    cg.saveGState()
    // 暖影（略深略柔，增强立体层次）
    cg.setShadow(offset: CGSize(width: 0, height: -s * 0.016), blur: s * 0.075,
                 color: CGColor(red: 0.35, green: 0.13, blue: 0.05, alpha: 0.42))
    cg.draw(refCG, in: drawRect)
    cg.restoreGState()

    // 胡萝卜（右下角）：白色圆角底衬 + 深红橙主体 + 白描边，暖底上轮廓清晰
    let cr = s / 512.0
    let carrotCenter = CGPoint(x: s * 0.845, y: s * 0.095)

    // 白色底衬（放大，小尺寸下更可辨；带极淡投影使其嵌入背景）
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -2.5 * cr), blur: 5 * cr,
                 color: CGColor(red: 0.35, green: 0.13, blue: 0.05, alpha: 0.22))
    cg.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
    let liner = CGPath(roundedRect: CGRect(x: carrotCenter.x - 38 * cr, y: carrotCenter.y - 38 * cr,
                                           width: 76 * cr, height: 76 * cr),
                       cornerWidth: 24 * cr, cornerHeight: 24 * cr, transform: nil)
    cg.addPath(liner)
    cg.fillPath()
    cg.restoreGState()

    // 胡萝卜主体（圆角三角形，深红橙；整体旋转 18° 增加动感）
    cg.saveGState()
    cg.translateBy(x: carrotCenter.x, y: carrotCenter.y)
    cg.rotate(by: 0.32)
    let body = CGMutablePath()
    body.move(to: CGPoint(x: 0, y: 0))
    body.addLine(to: CGPoint(x: -22 * cr, y: 50 * cr))
    body.addCurve(to: CGPoint(x: 22 * cr, y: 50 * cr),
                  control1: CGPoint(x: -16 * cr, y: 56 * cr),
                  control2: CGPoint(x: 16 * cr, y: 56 * cr))
    body.closeSubpath()
    cg.addPath(body)
    cg.setFillColor(CGColor(red: 0.94, green: 0.33, blue: 0.13, alpha: 1))
    cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    cg.setLineWidth(2.6 * cr)
    cg.setLineJoin(.round)
    cg.drawPath(using: .fillStroke)

    // 胡萝卜横纹（深橙）
    cg.setStrokeColor(CGColor(red: 0.78, green: 0.22, blue: 0.08, alpha: 1))
    cg.setLineWidth(2.4 * cr)
    cg.setLineCap(.round)
    for i in 0..<3 {
        let y = 14 * cr + CGFloat(i) * 12 * cr
        let w = 17 * cr - CGFloat(i) * 4 * cr
        cg.move(to: CGPoint(x: -w, y: y))
        cg.addLine(to: CGPoint(x: w, y: y))
        cg.strokePath()
    }

    // 胡萝卜叶子（三片，鲜绿，带白描边）
    cg.setFillColor(CGColor(red: 0.20, green: 0.70, blue: 0.26, alpha: 1))
    cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
    cg.setLineWidth(1.6 * cr)
    for (lx, ly, rot) in [(-11 * cr, -3 * cr, -0.4), (0, -6 * cr, 0), (11 * cr, -3 * cr, 0.4)] {
        cg.saveGState()
        cg.translateBy(x: lx, y: ly)
        cg.rotate(by: CGFloat(rot))
        let leaf = CGPath(ellipseIn: CGRect(x: -4 * cr, y: -17 * cr, width: 8 * cr, height: 19 * cr), transform: nil)
        cg.addPath(leaf)
        cg.drawPath(using: .fillStroke)
        cg.restoreGState()
    }
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let sizes: [(dim: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2),
                                       (256, 1), (256, 2), (512, 1), (512, 2)]
for s in sizes {
    let px = s.dim * s.scale
    let rep = drawIcon(px: px)
    let name = "icon_\(s.dim)x\(s.dim)" + (s.scale == 2 ? "@2x" : "") + ".png"
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: outDir + "/" + name))
}
print("图标已生成：\(outDir)")