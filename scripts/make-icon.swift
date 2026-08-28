import AppKit
import Foundation

// 生成 AppIcon.iconset：白底黑兔 + 右下角胡萝卜
// 用法：swiftc make-icon.swift -o make-icon && ./make-icon <iconset目录>

let args = CommandLine.arguments
guard args.count > 1 else { fputs("usage: make-icon <iconset-dir>\n", stderr); exit(1) }
let outDir = args[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// 加载参考图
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

    // 圆角裁剪
    let bgPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s),
                        cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)
    cg.addPath(bgPath)
    cg.closePath()
    cg.clip()

    // 渐变背景（深灰→浅灰→深灰，参考图风格），全不透明
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [CGColor(red: 0.15, green: 0.15, blue: 0.15, alpha: 1) as CFTypeRef,
                                        CGColor(red: 0.70, green: 0.70, blue: 0.70, alpha: 1) as CFTypeRef,
                                        CGColor(red: 0.23, green: 0.23, blue: 0.23, alpha: 1) as CFTypeRef] as CFArray,
                               locations: [0, 0.5, 1])!
    cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])

    // 画参考图（黑兔白底），居中 80%
    let imgW = CGFloat(refCG.width), imgH = CGFloat(refCG.height)
    let targetSize = s * 0.80
    let sc = targetSize / max(imgW, imgH)
    let drawRect = CGRect(x: (s - imgW * sc) / 2, y: (s - imgH * sc) / 2,
                          width: imgW * sc, height: imgH * sc)
    cg.draw(refCG, in: drawRect)

    // 画胡萝卜（Core Graphics 绘制，右下角）
    let cr = s / 512.0  // 缩放因子
    cg.saveGState()
    cg.translateBy(x: s * 0.82, y: s * 0.08)

    // 胡萝卜主体（橙色圆角三角形）
    let body = CGMutablePath()
    body.move(to: CGPoint(x: 0, y: 0))
    body.addLine(to: CGPoint(x: -20 * cr, y: 50 * cr))
    body.addCurve(to: CGPoint(x: 20 * cr, y: 50 * cr),
                  control1: CGPoint(x: -15 * cr, y: 55 * cr),
                  control2: CGPoint(x: 15 * cr, y: 55 * cr))
    body.closeSubpath()
    cg.addPath(body)
    cg.setFillColor(CGColor(red: 0.95, green: 0.50, blue: 0.08, alpha: 1))
    cg.fillPath()

    // 胡萝卜横纹
    cg.setStrokeColor(CGColor(red: 0.80, green: 0.40, blue: 0.05, alpha: 1))
    cg.setLineWidth(2 * cr)
    cg.setLineCap(.round)
    for i in 0..<3 {
        let y = 12 * cr + CGFloat(i) * 12 * cr
        let w = 16 * cr - CGFloat(i) * 4 * cr
        cg.move(to: CGPoint(x: -w, y: y))
        cg.addLine(to: CGPoint(x: w, y: y))
        cg.strokePath()
    }

    // 胡萝卜叶子（三片绿色椭圆）
    cg.setFillColor(CGColor(red: 0.15, green: 0.68, blue: 0.22, alpha: 1))
    for (lx, ly, rot) in [(-10 * cr, -2 * cr, -0.4), (0, -5 * cr, 0), (10 * cr, -2 * cr, 0.4)] {
        cg.saveGState()
        cg.translateBy(x: lx, y: ly)
        cg.rotate(by: CGFloat(rot))
        let leaf = CGPath(ellipseIn: CGRect(x: -4 * cr, y: -16 * cr, width: 8 * cr, height: 18 * cr), transform: nil)
        cg.addPath(leaf)
        cg.fillPath()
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