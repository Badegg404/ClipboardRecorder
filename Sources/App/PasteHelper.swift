import AppKit
import ApplicationServices

/// 粘贴助手：写回剪贴板 + 模拟 Cmd+V（需辅助功能权限；无权限降级为仅复制）
enum PasteHelper {
    /// 是否已获得辅助功能权限
    static var accessibilityGranted: Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: false] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// 弹系统授权提示（跳转系统设置）
    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// 执行粘贴：写剪贴板 → 隐藏面板 → 激活原 app → 模拟 ⌘V
    static func paste(_ item: ClipboardItem, pasteboard: PasteboardProviding,
                      hide: () -> Void, thenActivate app: NSRunningApplication?) {
        pasteboard.write(item)
        guard accessibilityGranted else { return } // 调用方提示降级
        hide()
        if let app = app { app.activate(options: [.activateAllWindows]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { postCmdV() }
    }

    /// 仅写回剪贴板（无权限时的降级路径）
    static func copyOnly(_ item: ClipboardItem, pasteboard: PasteboardProviding) {
        pasteboard.write(item)
    }

    /// 模拟 ⌘V（用于多选连续粘贴）
    static func postCmdV() {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
