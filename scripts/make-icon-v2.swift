import AppKit
import Foundation

// 生成 AppIcon.iconset：用真实兔兔 PNG 作为图标（版本2：全身兔兔）
// 用法：swiftc make-icon.swift -o make-icon && ./make-icon <iconset目录>

let args = CommandLine.arguments
guard args.count > 1 else { fputs("usage: make-icon <iconset-dir>\n", stderr); exit(1) }
let outDir = args[1]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func drawIcon(px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    let s = CGFloat(px)

    // 圆角裁剪
    let bgPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s),
                        cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil)
    cg.addPath(bgPath)
    cg.closePath()
    cg.clip()

    // 背景渐变
    let bgColors = [CGColor(red: 0.10, green: 0.28, blue: 0.82, alpha: 1),
                    CGColor(red: 0.15, green: 0.38, blue: 0.95, alpha: 1)]
    let bgGrad = CGGradient(colorsSpace: nil, colors: bgColors as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: s, y: s), options: [])

    // 加载兔兔 PNG（版本2）
    let rabbitPath = "/tmp/rabbit2.png"
    if let rabbitImg = NSImage(contentsOfFile: rabbitPath) {
        let imgSize = rabbitImg.size
        let targetSize = s * 0.65
        let scale = targetSize / max(imgSize.width, imgSize.height)
        let drawW = imgSize.width * scale
        let drawH = imgSize.height * scale
        let drawRect = CGRect(x: (s - drawW) / 2, y: (s - drawH) / 2,
                              width: drawW, height: drawH)
        rabbitImg.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
    }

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