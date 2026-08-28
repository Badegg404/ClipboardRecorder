import AppKit

/// 剪贴板抽象：测试可注入命名 pasteboard 或内存假实现
protocol PasteboardProviding {
    var changeCount: Int { get }
    func snapshot() -> PasteboardSnapshot
    func write(_ item: ClipboardItem)
}

/// 系统剪贴板（默认 NSPasteboard.general，可注入命名实例用于测试）
struct SystemPasteboard: PasteboardProviding {
    private let pb: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        pb = pasteboard
    }

    var changeCount: Int { pb.changeCount }

    func snapshot() -> PasteboardSnapshot {
        var text: String?
        var png: Data?
        if let item = pb.pasteboardItems?.first {
            png = item.data(forType: .png)
            if png == nil, let tiff = item.data(forType: .tiff) { png = Self.tiffToPNG(tiff) }
            if let s = item.string(forType: .string) { text = s }
            else if let s = item.string(forType: .URL) { text = s }
        } else {
            png = pb.data(forType: .png)
            if png == nil, let tiff = pb.data(forType: .tiff) { png = Self.tiffToPNG(tiff) }
            text = pb.string(forType: .string) ?? pb.string(forType: .URL)
        }
        var w = 0, h = 0
        if let png = png {
            let (ww, hh) = Self.pngSize(png)
            w = ww; h = hh
        }
        return PasteboardSnapshot(text: (text?.isEmpty ?? true) ? nil : text,
                                  imageData: png, imageWidth: w, imageHeight: h)
    }

    func write(_ item: ClipboardItem) {
        pb.clearContents()
        if let d = item.imageData {
            pb.setData(d, forType: .png)
            if !item.text.isEmpty { pb.setString(item.text, forType: .string) }
        } else {
            pb.setString(item.text, forType: .string)
        }
    }

    private static func tiffToPNG(_ tiff: Data) -> Data? {
        NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    private static func pngSize(_ d: Data) -> (Int, Int) {
        guard let rep = NSBitmapImageRep(data: d) else { return (0, 0) }
        return (rep.pixelsWide, rep.pixelsHigh)
    }
}
