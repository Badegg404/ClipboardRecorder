import AppKit
import Foundation

/// 剪贴板监听：changeCount 轮询 + 快照 → HistoryManager 决策
final class ClipboardMonitor {
    private let pasteboard: PasteboardProviding
    private let history: HistoryManager
    private let onChange: (ClipboardItem) -> Void
    private var lastChange: Int
    private var timer: Timer?
    private let workspace = NSWorkspace.shared

    /// 图片自动 OCR 钩子（AppDelegate 按设置挂接）
    var onImageCaptured: ((ClipboardItem) -> Void)?

    init(pasteboard: PasteboardProviding, history: HistoryManager, onChange: @escaping (ClipboardItem) -> Void) {
        self.pasteboard = pasteboard
        self.history = history
        self.onChange = onChange
        lastChange = pasteboard.changeCount
    }

    func start() {
        stop()
        let t = Timer(timeInterval: 0.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() { poll() }

    /// 自身写入剪贴板（粘贴/复制/恢复剪贴板）后调用：把当前 changeCount 记为已处理，避免把自身写入再记录一遍
    func acknowledgeCurrentChange() {
        lastChange = pasteboard.changeCount
    }

    /// 单次轮询（测试可直接调用）
    /// sourceApp/sourceBundle 可显式指定来源（截图完成时原应用尚未激活，避免记成剪贴簿自身）
    /// bypassPause=true 用于用户主动触发的截图，暂停记录时也明确入库
    func poll(sourceApp: String? = nil, sourceBundle: String? = nil, bypassPause: Bool = false) {
        let cc = pasteboard.changeCount
        guard cc != lastChange else { return }
        lastChange = cc
        // 暂停期间不解析/压缩剪贴板内容，恢复后也不会补录暂停期间的内容
        if history.isPaused && !bypassPause { return }
        let snap = pasteboard.snapshot()
        guard !snap.isEmpty else { return }
        let front = workspace.frontmostApplication
        let appName = sourceApp ?? front?.localizedName
        let appBundle = sourceBundle ?? front?.bundleIdentifier
        if let item = history.consider(snap, sourceApp: appName, sourceBundle: appBundle, bypassPause: bypassPause) {
            onChange(item)
            if item.kind == .image { onImageCaptured?(item) }
        }
    }
}
