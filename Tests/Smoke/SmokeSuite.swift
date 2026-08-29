import AppKit
import Foundation

enum SmokeBox {
    static var captured: [ClipboardItem] = []
}

/// 程序化生成 8x8 红色 PNG
func makeTinyPNG() -> Data {
    let size = NSSize(width: 8, height: 8)
    let img = NSImage(size: size)
    img.lockFocus()
    NSColor.red.setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    return rep.representation(using: .png, properties: [:])!
}

/// 冒烟：AppKit 可加载 + 真实 NSPasteboard 监听端到端可用
func suiteClipboardListenerSmoke() throws {
    _ = NSApplication.shared // AppKit 框架加载
    SmokeBox.captured.removeAll()

    let pb = NSPasteboard(name: NSPasteboard.Name("clipboard.recorder.smoke.\(UUID().uuidString)"))
    let provider = SystemPasteboard(pasteboard: pb)
    let settings = Settings(defaults: freshDefaults())
    let (store, path) = try makeStore()
    defer { cleanupTemp(path) }
    let history = HistoryManager(store: store, settings: settings)
    let monitor = ClipboardMonitor(pasteboard: provider, history: history) { item in
        SmokeBox.captured.append(item)
    }

    // 写入文本 → changeCount 变化 → poll 捕获
    let before = provider.changeCount
    pb.clearContents()
    pb.setString("冒烟测试文本", forType: .string)
    try assertTrue(provider.changeCount != before, "写入后 changeCount 应变化")
    monitor.poll()
    try assertEqual(SmokeBox.captured.count, 1, "捕获回调触发")
    let captured = try store.recent(limit: 10)
    try assertEqual(captured.count, 1)
    try assertEqual(captured[0].text, "冒烟测试文本")
    try assertEqual(captured[0].kind, .text)

    // 去重：同内容再写 → 存储仍一条（置顶会再次触发刷新回调，属预期）
    pb.clearContents()
    pb.setString("冒烟测试文本", forType: .string)
    monitor.poll()
    try assertEqual(try store.count(), 1, "相同内容去重")
    try assertEqual(SmokeBox.captured.count, 2, "去重置顶触发刷新回调")

    // 图片：写 PNG → 捕获为图片条目
    let png = makeTinyPNG()
    pb.clearContents()
    pb.setData(png, forType: .png)
    monitor.poll()
    try assertEqual(SmokeBox.captured.count, 3, "图片也触发回调")
    let images = try store.search(query: "", filter: .image, limit: 10)
    try assertEqual(images.count, 1, "图片入库")
    try assertTrue(images[0].imageWidth > 0 && images[0].imageHeight > 0, "图片尺寸已解析")
    try assertNotNil(images[0].imageData, "图片数据完整")
}

/// 冒烟：OCR 中文识别准确性（生成含中文文字的图片 → 识别 → 断言关键词命中）
/// 回归保护：识别语言未随系统设置（中文）时此用例会失败
func suiteOCRChineseSmoke() throws {
    let size = NSSize(width: 360, height: 140)
    let img = NSImage(size: size)
    img.lockFocus()
    NSColor.white.setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 30, weight: .bold),
        .foregroundColor: NSColor.black,
    ]
    NSString(string: "激光雷达价格表").draw(at: NSPoint(x: 28, y: 52), withAttributes: attrs)
    img.unlockFocus()
    guard let rep = NSBitmapImageRep(data: img.tiffRepresentation!) else {
        throw TestError(message: "生成测试图片失败")
    }
    let png = rep.representation(using: .png, properties: [:])!
    guard let text = OCR.recognizeText(in: png) else {
        throw TestError(message: "OCR 未识别出任何文字")
    }
    let hit = text.contains("激光") || text.contains("雷达") || text.contains("价格")
    try assertTrue(hit, "OCR 结果应包含中文关键词，实际：\(text)")
}

/// 冒烟：为空剪贴板不产生记录（无噪音）
func suiteEmptyPasteboardSmoke() throws {
    let pb = NSPasteboard(name: NSPasteboard.Name("clipboard.recorder.empty.\(UUID().uuidString)"))
    let provider = SystemPasteboard(pasteboard: pb)
    let settings = Settings(defaults: freshDefaults())
    let (store, path) = try makeStore()
    defer { cleanupTemp(path) }
    let history = HistoryManager(store: store, settings: settings)
    let monitor = ClipboardMonitor(pasteboard: provider, history: history) { _ in }
    pb.clearContents() // 空剪贴板
    monitor.poll()
    try assertEqual(try store.count(), 0, "空剪贴板不记录")
}

/// 冒烟：暂停时监听不记录
func suitePausedSmoke() throws {
    let pb = NSPasteboard(name: NSPasteboard.Name("clipboard.recorder.pause.\(UUID().uuidString)"))
    let provider = SystemPasteboard(pasteboard: pb)
    let settings = Settings(defaults: freshDefaults())
    settings.paused = true
    let (store, path) = try makeStore()
    defer { cleanupTemp(path) }
    let history = HistoryManager(store: store, settings: settings)
    let monitor = ClipboardMonitor(pasteboard: provider, history: history) { _ in }
    pb.clearContents()
    pb.setString("暂停期间", forType: .string)
    monitor.poll()
    try assertEqual(try store.count(), 0, "暂停时不记录")
}
