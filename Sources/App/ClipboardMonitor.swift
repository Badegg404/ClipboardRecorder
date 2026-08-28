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

    /// 单次轮询（测试可直接调用）
    func poll() {
        let cc = pasteboard.changeCount
        guard cc != lastChange else { return }
        lastChange = cc
        let snap = pasteboard.snapshot()
        guard !snap.isEmpty else { return }
        let front = workspace.frontmostApplication
        if let item = history.consider(snap, sourceApp: front?.localizedName, sourceBundle: front?.bundleIdentifier) {
            onChange(item)
            if item.kind == .image { onImageCaptured?(item) }
        }
    }
}
