import AppKit
import CoreGraphics
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

/// 无边框面板子类：允许成为 key window。
/// NSPanel 在 .borderless 样式下 canBecomeKey 默认为 false，
/// 导致面板永远无法成为 key window——搜索框无法获得键盘焦点、键盘导航全部失效。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 系统最高窗口层级（仅次于光标层）：让剪贴簿面板覆盖所有应用窗口、悬浮窗与全屏窗口
private let topmostPanelLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))

/// 面板控制器
final class PanelController: NSObject, NSWindowDelegate {
    let store: Store
    let settings: Settings
    let history: HistoryManager
    let pasteboard: PasteboardProviding
    let model = PanelModel()
    let onOpenSettings: () -> Void
    let onOpenStats: () -> Void
    let onCheckUpdates: () -> Void

    private var panel: NSPanel!
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    /// 微信式全屏图片查看器
    private var previewWindow: KeyablePanel?
    private var previewModel: ImagePreviewModel?
    private var previewScrollMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var cmdDown = false
    private var axAsked = false
    /// 每次提示的唯一标识：同一文案连续弹出时，旧的延时清理不会误清掉新提示
    private var toastToken = UUID()
    /// 最近一次删除的条目（支持 ⌘Z 撤销删除）
    private var recentlyDeleted: [ClipboardItem] = []
    /// 面板解锁状态（开启「打开面板时验证身份」后每次打开需重新验证）
    private var unlocked = false
    private var authInProgress = false
    /// 面板即将显示前回调（AppDelegate 用它主动轮询剪贴板，保证刚复制的内容立刻可见）
    var onWillShow: (() -> Void)?
    /// 面板主动写入剪贴板后的回调（AppDelegate 用它同步监听基线，避免自我记录）
    var onProgrammaticWrite: (() -> Void)?
    /// 截图完成后的回调（参数为截图前的前台应用，用于把截图记到正确来源并立即轮询入库）
    var onScreenshotCompleted: ((NSRunningApplication?) -> Void)?
    /// 截图开始/结束回调（AppDelegate 用它暂停/恢复定时轮询，避免与截图入库竞态）
    var onScreenshotActivityChanged: ((Bool) -> Void)?
    /// 是否正在框选截图（防止重复触发）
    private var capturingScreen = false
    /// 数据是否有变化、需要下次显示/刷新时重新查询；面板隐藏期间只标脏不做 DB 查询
    private var needsReload = true
    weak var statusButton: NSStatusBarButton?

    init(store: Store, settings: Settings, history: HistoryManager,
         pasteboard: PasteboardProviding,
         onOpenSettings: @escaping () -> Void, onOpenStats: @escaping () -> Void,
         onCheckUpdates: @escaping () -> Void) {
        self.store = store
        self.settings = settings
        self.history = history
        self.pasteboard = pasteboard
        self.onOpenSettings = onOpenSettings
        self.onOpenStats = onOpenStats
        self.onCheckUpdates = onCheckUpdates
        super.init()
        buildPanel()
        setUpMonitors()
    }

    deinit {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = flagsMonitor { NSEvent.removeMonitor(m) }
        if let m = previewScrollMonitor { NSEvent.removeMonitor(m) }
        model.debounceTimer?.invalidate()
    }

    // MARK: - 窗口

    private func buildPanel() {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 880, height: 580),
                            styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = topmostPanelLevel
        panel.isOpaque = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1)
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.minSize = NSSize(width: 760, height: 480)
        panel.maxSize = NSSize(width: 1100, height: 800)
        panel.delegate = self
        let hosting = NSHostingView(rootView: PanelView(controller: self, model: model))
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 20
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        panel.setContentSize(NSSize(width: 880, height: 580))
        applyAppearance()
    }

    /// 设置页切换外观时立即同步到已创建的面板
    func refreshAppearance() { applyAppearance() }

    /// 应用面板外观：深色固定或跟随系统，背景色与 SwiftUI 主题色保持一致
    private func applyAppearance() {
        let dark = settings.panelAppearance == 0
        panel.appearance = dark ? NSAppearance(named: .darkAqua) : nil
        panel.backgroundColor = dark
            ? NSColor(calibratedRed: 0.085, green: 0.09, blue: 0.115, alpha: 1)
            : NSColor.windowBackgroundColor
    }

    private func setUpMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, self.panel.isKeyWindow, self.panel.isVisible else { return e }
            return self.handleKey(e)
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.cmdDown = e.modifierFlags.contains(.command)
            return e
        }
    }

    // MARK: - 显示

    func toggle() { panel.isVisible ? hide() : show() }
    func hide() {
        panel.orderOut(nil)
        unlocked = false
    }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        // 隐私锁：开启后每次打开面板需通过 Touch ID / 登录密码验证
        if settings.lockOnOpen && !unlocked {
            authenticateThenShow()
            return
        }
        presentPanel()
    }

    /// 系统身份验证（Touch ID / 登录密码）
    private func authenticateThenShow() {
        guard !authInProgress else { return }
        authInProgress = true
        let context = LAContext()
        var error: NSError?
        let reason = "验证身份后查看剪贴板历史"
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authInProgress = false
            showToast("当前设备不支持身份验证")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.authInProgress = false
                if ok {
                    self.unlocked = true
                    self.presentPanel()
                }
            }
        }
    }

    private func presentPanel() {
        applyAppearance()   // 每次打开面板同步外观设置
        // 每次打开都回到干净状态：清空上次搜索词与多选，避免看到「残留过滤结果」或误触多选
        let queryReset = !model.query.isEmpty
        if queryReset { model.query = "" }
        model.multiMode = false
        model.multiSelected.removeAll()
        onWillShow?()
        // 数据没变化且没有清除搜索条件时直接复用上次列表，避免每次点菜单栏都同步查库/解密
        if needsReload || queryReset {
            reload()
        } else {
            model.paused = settings.paused
        }
        positionPanel()
        // 每次从菜单栏打开时强制置顶，避免被其他置顶工具改写了层级
        panel.level = topmostPanelLevel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        focusSearch()
    }

    /// 聚焦搜索框（⌘F 快捷键）
    func focusSearch() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let contentView = self.panel.contentView else { return }
            let tf = self.findTextField(in: contentView)
            self.panel.makeFirstResponder(tf)
        }
    }

    /// 递归查找视图树中的 NSTextField
    private func findTextField(in view: NSView) -> NSView? {
        if view is NSTextField { return view }
        for sub in view.subviews {
            if let found = findTextField(in: sub) { return found }
        }
        return nil
    }

    private func positionPanel() {
        let size = panel.frame.size
        let screen = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
        var x: CGFloat
        var y: CGFloat
        if let btn = statusButton, let win = btn.window {
            let btnFrame = btn.convert(btn.bounds, to: nil)
            let btnScreenRect = win.convertToScreen(btnFrame)
            x = btnScreenRect.midX - size.width / 2
            y = btnScreenRect.minY - size.height - 8
        } else if let s = screen {
            x = s.midX - size.width / 2
            y = s.maxY - size.height - 36
        } else {
            return
        }
        // 夹在屏幕可见范围内，避免菜单栏图标靠边时面板被裁出屏幕
        if let s = screen {
            x = min(max(x, s.minX + 8), max(s.minX + 8, s.maxX - size.width - 8))
            y = min(max(y, s.minY + 8), max(s.minY + 8, s.maxY - size.height - 8))
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - 数据加载

    /// 列表刷新：使用轻量查询（不加载大图），同步更新分组列表
    func reload() {
        model.items = (try? store.list(query: model.query, filter: model.kindFilter,
                                       limit: 300, board: model.boardFilter)) ?? []
        model.boards = (try? store.boards()) ?? []
        model.paused = settings.paused
        needsReload = false
        // 选中项失效（或首次打开为空）时默认选中第一条，保证回车即可粘贴
        if model.selectedID == nil || !model.items.contains(where: { $0.id == model.selectedID }) {
            model.selectedID = model.items.first?.id
        }
    }

    /// 外部数据变化（新复制、OCR、导入、补全、清理设置）通知：面板隐藏时只标脏，显示中才防抖刷新
    func dataDidChange() {
        needsReload = true
        guard panel.isVisible else { return }
        scheduleReload()
    }

    /// 同步暂停状态（菜单栏切换暂停时无需重查数据库）
    func syncPaused() {
        model.paused = settings.paused
    }

    /// 读取完整条目（含图片/富文本数据）；列表条目为了性能不含大字段
    func fullItem(for item: ClipboardItem) -> ClipboardItem {
        if let full = try? store.fetch(id: item.id) { return full }
        return item
    }

    /// 防抖刷新：搜索/过滤切换时调用，80ms 内合并多次
    func scheduleReload() {
        model.debounceTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.reload()
        }
        model.debounceTimer = timer
    }

    /// 切换过滤（直接刷新，不防抖）
    func setFilter(_ f: FilterKind) {
        model.kindFilter = f
        withAnimation(.easeOut(duration: 0.15)) {
            reload()
        }
    }

    /// 清空搜索词并刷新（Esc / 空状态按钮）
    func clearSearch() {
        model.query = ""
        withAnimation(.easeOut(duration: 0.15)) {
            reload()
        }
    }

    func showToast(_ msg: String) {
        let token = UUID()
        toastToken = token
        model.toast = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.toastToken == token else { return }
            self.model.toast = nil
        }
    }

    // MARK: - 微信式全屏图片查看器

    var isPreviewVisible: Bool {
        previewWindow?.isVisible ?? false
    }

    /// 检查屏幕录制权限；未授权或授权后尚未重启时给出明确引导，避免反复弹系统提示
    private func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        // 首次调用会把应用登记到系统授权列表并弹出系统授权提示
        _ = CGRequestScreenCaptureAccess()
        if CGPreflightScreenCaptureAccess() { return true }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "需要先开启录屏权限"
        alert.informativeText = "请点击「打开系统设置」，在「隐私与安全性 → 录屏与系统录音」中把「剪贴簿」开关打开（若开关原本已打开仍无效，请先关闭再打开，或选中后点减号移除再回到应用点截图重新授权）。\n开启后回到这里点击「我已授权，重启应用」，权限才会生效。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "我已授权，重启应用")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            relaunchForPermission()
        default:
            break
        }
        return false
    }

    /// 重启自身，使已授予的屏幕录制权限生效；重启不触发“退出时清空历史”
    private func relaunchForPermission() {
        if let appDelegate = NSApp.delegate as? AppDelegate {
            appDelegate.suppressClearOnQuit = true
        }
        hide()
        let path = Bundle.main.bundlePath
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", "sleep 0.8; /usr/bin/open \(quoted)"]
        try? proc.run()
        NSApp.terminate(nil)
    }

    /// 区域截图：隐藏面板 → 调起系统交互式框选 → 结果写入系统剪贴板并进入历史
    func startScreenshot() {
        guard !capturingScreen else { return }
        guard ensureScreenCapturePermission() else { return }
        if isPreviewVisible { closeImagePreview() }
        capturingScreen = true
        let wasVisible = panel.isVisible
        // 面板内点击截图用展示前记录的应用；全局快捷键触发时面板未打开，取当前前台应用
        let targetApp = wasVisible ? previousApp : NSWorkspace.shared.frontmostApplication
        let changeBeforeCapture = pasteboard.changeCount
        onScreenshotActivityChanged?(true)   // 暂停定时轮询，避免截图写入剪贴板时被提前消费
        hide()
        // 留一点时间让面板完全消失，避免被截进画面
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self = self else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            // -i 交互式框选 / -c 复制到剪贴板 / -x 静音 / -t png 输出 PNG
            proc.arguments = ["-i", "-c", "-x", "-t", "png"]
            proc.terminationHandler = { [weak self] p in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.capturingScreen = false
                    self.onScreenshotActivityChanged?(false)
                    // 同时校验退出码与剪贴板确实发生变化，兼容 screencapture 取消时退出码可能为 0 的情况
                    let captured = p.terminationStatus == 0 && self.pasteboard.changeCount != changeBeforeCapture
                    if captured {
                        // 截图已在系统剪贴板中：先带原应用来源立即入库，再切回原应用方便直接 ⌘V
                        self.onScreenshotCompleted?(targetApp)
                        if let app = targetApp, app.bundleIdentifier != Bundle.main.bundleIdentifier {
                            app.activate(options: [.activateAllWindows])
                        }
                    } else if wasVisible {
                        // 用户 Esc 取消或截图失败：恢复原面板并提示权限排查
                        self.show()
                        self.showToast("未获取到截图（已取消，或需在系统设置 → 隐私与安全性 → 屏幕录制中授权「剪贴簿」）")
                    }
                }
            }
            do {
                try proc.run()
            } catch {
                self.capturingScreen = false
                self.onScreenshotActivityChanged?(false)
                if wasVisible {
                    self.show()
                    self.showToast("截图启动失败")
                }
            }
        }
    }

    /// 双击缩略图 → 全屏查看（独立窗口盖满当前屏幕，点击/Esc/手势关闭）
    /// 传入来源条目以提供 OCR 提词上下文（查看器内可直接识别/复制文字）
    func showImagePreview(_ item: ClipboardItem) {
        let full = fullItem(for: item)
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first,
              let data = full.imageData,
              let image = NSImage(data: data) else { return }
        let model = ImagePreviewModel(image: image, onClose: { [weak self] in self?.closeImagePreview() })
        model.item = full
        model.onOCRRequest = { [weak self] it, force, completion in
            guard let self = self else { return }
            self.ocrImage(it, force: force, toastResult: false) { text in
                DispatchQueue.main.async { completion(text) }
            }
        }
        model.onCopyOCR = { [weak self] text in self?.copyOCRText(text) }
        // 已有 OCR 缓存时直接进入已识别状态，查看器立即可复制/重新识别
        let cachedOCR = full.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cachedOCR.isEmpty { model.ocrState = .done(cachedOCR) }
        previewModel = model

        if previewWindow == nil {
            let win = KeyablePanel(contentRect: screen.visibleFrame,
                                   styleMask: [.borderless, .fullSizeContentView],
                                   backing: .buffered, defer: false)
            win.level = topmostPanelLevel
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.isReleasedWhenClosed = false
            win.hidesOnDeactivate = false
            let hosting = NSHostingView(rootView: ImagePreviewView(model: model))
            hosting.frame = win.contentView?.bounds ?? .zero
            hosting.autoresizingMask = [.width, .height]
            win.contentView = hosting
            previewWindow = win
        } else if let hosting = previewWindow?.contentView as? NSHostingView<ImagePreviewView> {
            hosting.rootView = ImagePreviewView(model: model)
        }
        previewWindow?.setFrame(screen.visibleFrame, display: true)
        installPreviewScrollMonitor()
        previewWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 关闭查看器（先做退场动画再收起，微信式过渡）
    func closeImagePreview() {
        guard let w = previewWindow, w.isVisible, let model = previewModel else { return }
        model.dismissing = true
        removePreviewScrollMonitor()
        // 退场动画与 SwiftUI 动画时长一致（0.18s），动画完成后收起窗口
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self = self else { return }
            w.orderOut(nil)
            model.dismissing = false
            if self.panel.isVisible { self.panel.makeKeyAndOrderFront(nil) }
        }
    }

    /// 滚轮缩放（以指针为锚，微信同款手感）；仅查看器为 key window 时生效
    private func installPreviewScrollMonitor() {
        removePreviewScrollMonitor()
        previewScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self = self, let w = self.previewWindow, w.isKeyWindow, w.isVisible,
                  let cv = w.contentView, let model = self.previewModel else { return e }
            let p = cv.convert(e.locationInWindow, from: nil)
            // NSView 左下原点 → SwiftUI 左上原点
            let bounds = cv.bounds
            let swiftPoint = NSPoint(x: p.x, y: bounds.height - p.y)
            model.zoomBy(deltaY: e.scrollingDeltaY,
                         anchorInSwiftUI: CGPoint(x: swiftPoint.x, y: swiftPoint.y),
                         bounds: CGSize(width: bounds.width, height: bounds.height))
            return nil
        }
    }

    private func removePreviewScrollMonitor() {
        if let m = previewScrollMonitor { NSEvent.removeMonitor(m) }
        previewScrollMonitor = nil
    }

    // MARK: - 键盘

    /// 面板失焦（点击其他应用）时立即重新上锁，避免开启隐私锁后再次打开跳过验证
    func windowDidResignKey(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === panel else { return }
        unlocked = false
    }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        let cmd = e.modifierFlags.contains(.command)
        switch e.keyCode {
        case 125: if !cmd { moveSelection(1) }; return nil            // ↓
        case 126: if !cmd { moveSelection(-1) }; return nil           // ↑
        case 36, 76:                                                  // 回车
            if cmd { pasteMultiSelected() } else { pastePrimary() }
            return nil
        case 53:                                                      // Esc：查看器 → 清搜索 → 退出多选 → 关面板
            if isPreviewVisible { closeImagePreview() }
            else if !model.query.isEmpty { clearSearch() }
            else if model.multiMode { model.multiMode = false; model.multiSelected.removeAll() }
            else { hide() }
            return nil
        case 3:  if cmd { focusSearch(); return nil }                              // ⌘F
        case 18, 19, 20, 21, 22, 23, 25, 26, 28, 29:                              // ⌘1-9（物理键码映射）
            if cmd, let digit = digitForKeyCode(UInt(e.keyCode)), digit >= 1 {
                quickPaste(digit - 1)
                return nil
            }
        case 45: if cmd { newTextItem(); return nil }                            // ⌘N
        case 14: if cmd { editSelected(); return nil }                           // ⌘E
        case 15: if cmd { renameSelected(); return nil }                         // ⌘R
        case 35: if cmd { pinSelected(); return nil }                            // ⌘P
        case 31: if cmd { ocrSelected(); return nil }                            // ⌘O
        case 17: if cmd { togglePause(); return nil }                            // ⌘T
        case 0:  if cmd { selectAll(); return nil }                              // ⌘A
        case 51: if cmd { deleteSelected(); return nil }                         // ⌘⌫
        case 6:  // ⌘Z：搜索框为空时撤销删除；搜索框有内容时交给文本框自身撤销输入
            if cmd && model.query.isEmpty { undoDelete(); return nil }
        case 12: if cmd { quitApp(); return nil }                                // ⌘Q
        default: break
        }
        return e
    }

    private func moveSelection(_ offset: Int) {
        guard !model.items.isEmpty else { return }
        if let sel = model.selectedID, let cur = model.items.firstIndex(where: { $0.id == sel }) {
            model.selectedID = model.items[min(max(cur + offset, 0), model.items.count - 1)].id
        } else {
            model.selectedID = model.items[offset > 0 ? 0 : model.items.count - 1].id
        }
    }

    // MARK: - 行交互

    func rowTapped(item: ClipboardItem) {
        if model.multiMode || cmdDown {
            if model.multiSelected.contains(item.id) { model.multiSelected.remove(item.id) }
            else { model.multiSelected.insert(item.id) }
        } else {
            model.selectedID = item.id
            model.multiSelected.removeAll()
            model.multiMode = false
        }
    }

    func toggleMulti() {
        withAnimation(.easeOut(duration: 0.15)) {
            model.multiMode.toggle()
            if !model.multiMode { model.multiSelected.removeAll() }
        }
    }

    private func selectAll() {
        model.multiMode = true
        model.multiSelected = Set(model.items.map { $0.id })
    }

    // MARK: - 粘贴

    func pasteItem(_ item: ClipboardItem) {
        let full = fullItem(for: item)
        guard settings.pasteSimulate && PasteHelper.accessibilityGranted else {
            pasteboard.write(full)
            noteProgrammaticWrite()
            if settings.pasteSimulate {
                maybeRequestAccessibility()
                showToast("已复制 — 未授权辅助功能，请手动 ⌘V")
            } else {
                showToast("已复制")
            }
            return
        }
        // 粘贴前备份用户当前剪贴板，模拟 ⌘V 完成后按需还原
        let backup = settings.restoreClipboard ? pasteboard.backup() : nil
        PasteHelper.paste(full, pasteboard: pasteboard,
                          hide: { [weak self] in self?.hide() },
                          thenActivate: previousApp)
        noteProgrammaticWrite()
        if let backup = backup {
            scheduleClipboardRestore(backup, expectedChangeCount: pasteboard.changeCount, delay: 0.75)
        }
    }

    /// 通知监听器忽略面板自身写入引起的 changeCount 变化
    private func noteProgrammaticWrite() {
        onProgrammaticWrite?()
    }

    /// 延迟恢复粘贴前的剪贴板；仅当期间剪贴板未被其他操作改动时才恢复
    private func scheduleClipboardRestore(_ backup: PasteboardBackup, expectedChangeCount: Int, delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.settings.restoreClipboard else { return }
            if self.pasteboard.changeCount == expectedChangeCount {
                self.pasteboard.restore(backup)
                self.noteProgrammaticWrite()
            }
        }
    }

    func copyItem(_ item: ClipboardItem) {
        pasteboard.write(fullItem(for: item))
        noteProgrammaticWrite()
        showToast("已复制")
    }

    private func pastePrimary() {
        if model.multiMode && !model.multiSelected.isEmpty {
            pasteMultiple(model.items.filter { model.multiSelected.contains($0.id) })
        } else if let id = model.selectedID, let item = model.items.first(where: { $0.id == id }) {
            pasteItem(item)
        }
    }

    func pasteMultiSelected() {
        let selected = model.items.filter { model.multiSelected.contains($0.id) }
        guard !selected.isEmpty else { pastePrimary(); return }
        pasteMultiple(selected)
    }

    private func pasteMultiple(_ items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        let fullItems = items.map { fullItem(for: $0) }
        // 未授权辅助功能时保持面板可见并只复制第一项，确保提示能被用户看到
        guard settings.pasteSimulate && PasteHelper.accessibilityGranted else {
            pasteboard.write(fullItems[0])
            noteProgrammaticWrite()
            maybeRequestAccessibility()
            showToast("已复制第一项 — 授权后可连续粘贴")
            return
        }
        let backup = settings.restoreClipboard ? pasteboard.backup() : nil
        hide()
        if let app = previousApp { app.activate(options: [.activateAllWindows]) }
        // 等待原应用激活完成后再开始连续粘贴，避免第一项粘贴到错误的窗口
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self = self else { return }
            for (i, item) in fullItems.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.24) { [weak self] in
                    guard let self = self else { return }
                    self.pasteboard.write(item)
                    self.noteProgrammaticWrite()
                    PasteHelper.postCmdV()
                    // 最后一项粘贴完成后恢复原剪贴板
                    if let backup = backup, i == fullItems.count - 1 {
                        self.scheduleClipboardRestore(backup, expectedChangeCount: self.pasteboard.changeCount, delay: 0.75)
                    }
                }
            }
        }
    }

    private func quickPaste(_ index: Int) {
        guard index < model.items.count else { return }
        pasteItem(model.items[index])
    }

    private func maybeRequestAccessibility() {
        guard !axAsked else { return }
        axAsked = true
        PasteHelper.requestAccessibility()
    }

    // MARK: - 编辑

    func newTextItem() {
        guard let s = textDialog(title: "新建文本项", message: "输入内容", initial: "", multiline: true) else { return }
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("内容不能为空")
            return
        }
        // 当前若在某个分组下，新建条目自动归入该分组
        if history.addManualText(s, board: model.boardFilter ?? "") != nil { reload(); showToast("已新建") }
    }

    func editItem(_ item: ClipboardItem) {
        if item.kind == .image { renameItem(item); return }
        guard let newText = textDialog(title: "编辑文本", message: "修改内容", initial: item.text, multiline: true) else { return }
        guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("内容不能为空")
            return
        }
        do {
            try store.updateText(id: item.id, newText: newText)
            reload()
            showToast("已更新")
        } catch let error as StoreError {
            showToast("更新失败：\(error.errorDescription ?? "未知错误")")
        } catch {
            showToast("更新失败")
        }
    }

    func renameItem(_ item: ClipboardItem) {
        guard let name = textDialog(title: "重命名", message: "自定义名称", initial: item.name, multiline: false) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.updateName(id: item.id, name: trimmed)
            reload()
            showToast(trimmed.isEmpty ? "已恢复默认名称" : "已重命名")
        } catch {
            showToast("重命名失败")
        }
    }

    private func editSelected() {
        guard let item = selectedItem() else { return }
        editItem(item)
    }
    private func renameSelected() {
        guard let item = selectedItem() else { return }
        renameItem(item)
    }
    private func selectedItem() -> ClipboardItem? {
        guard let id = model.selectedID else { return nil }
        return model.items.first { $0.id == id }
    }

    // MARK: - 收藏 / OCR / 忽略 / 删除

    func pinItem(_ item: ClipboardItem) {
        try? store.setPinned(id: item.id, pinned: !item.pinned)
        reload()
    }
    private func pinSelected() {
        guard let item = selectedItem() else { return }
        pinItem(item)
    }

    // MARK: - 分组 / 预览 / 保存 / 拖拽

    func setBoardFilter(_ board: String?) {
        withAnimation(.easeOut(duration: 0.15)) {
            model.boardFilter = board
            reload()
        }
    }

    /// 移动到自定义分组（输入空串表示移出分组）
    func moveItemToBoard(_ item: ClipboardItem) {
        guard let value = textDialog(title: "移动到分组", message: "输入分组名称（留空移出分组）", initial: item.board, multiline: false) else { return }
        let board = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.setBoard(id: item.id, board: board)
            reload()
            showToast(board.isEmpty ? "已移出分组" : "已移动到「\(board)」")
        } catch {
            showToast("移动失败")
        }
    }

    /// 打开完整内容弹窗（长文本 / OCR 文本）
    func showFullText(_ item: ClipboardItem) {
        let full = fullItem(for: item)
        let alert = NSAlert()
        alert.messageText = item.displayName.isEmpty ? "完整内容" : item.displayName
        alert.informativeText = "\(item.kind.label) · \(item.sourceApp.isEmpty ? "未知来源" : item.sourceApp)"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 280))
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 280))
        tv.string = full.detailText
        tv.isEditable = false
        tv.isRichText = false
        tv.font = NSFont.systemFont(ofSize: 13)
        tv.isVerticallyResizable = true
        tv.textContainerInset = NSSize(width: 6, height: 6)
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "关闭")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 保存图片条目到本地文件
    func saveImage(_ item: ClipboardItem) {
        guard item.kind == .image, let data = fullItem(for: item).imageData else {
            showToast("暂无图片数据")
            return
        }
        let isJPEG = data.count > 2 && data[0] == 0xFF && data[1] == 0xD8
        let panel = NSSavePanel()
        panel.title = "保存图片"
        panel.nameFieldStringValue = isJPEG ? "剪贴板图片.jpg" : "剪贴板图片.png"
        panel.allowedContentTypes = isJPEG ? [UTType.jpeg] : [UTType.png]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            showToast("图片已保存")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    /// 拖拽条目到其他应用（文本 / 图片 / 文件）
    func dragProvider(for item: ClipboardItem) -> NSItemProvider {
        switch item.kind {
        case .file:
            if let first = item.filePaths.first, let provider = NSItemProvider(contentsOf: URL(fileURLWithPath: first)) {
                return provider
            }
            return NSItemProvider()
        case .image:
            let data = fullItem(for: item).imageData ?? Data()
            let isJPEG = data.count > 2 && data[0] == 0xFF && data[1] == 0xD8
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: isJPEG ? "public.jpeg" : "public.png", visibility: .all) { completion in
                completion(data.isEmpty ? nil : data, nil)
                return nil
            }
            return provider
        case .text, .link:
            let text = item.text
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { completion in
                completion(text.data(using: .utf8), nil)
                return nil
            }
            return provider
        }
    }

    /// 取条目完整图片数据：列表条目通常已带 imageData，缺失时回查数据库兜底
    private func imageData(for item: ClipboardItem) -> Data? {
        if let data = item.imageData { return data }
        guard let fetched = try? store.fetch(id: item.id) else { return nil }
        return fetched.imageData
    }

    /// 后台 OCR 并写回数据库（唯一识别入口，统一供 ⌘O / 右键 / 查看器 / 重新识别复用）
    private func performOCR(id: String, data: Data, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let raw = OCR.recognizeText(in: data)
            let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self = self else { completion(nil); return }
                guard let t = text, !t.isEmpty else { completion(nil); return }
                try? self.store.setOCR(id: id, text: t)
                self.reload()
                completion(t)
            }
        }
    }

    /// 图片 OCR：后台提词 → 入库 → 刷新。completion 在主线程回传提取文本（nil = 无文字/失败）。
    /// force=true 时忽略已缓存文字强制重新识别（查看器「重新识别」）
    /// toastResult=true 用于右键/⌘O（弹 toast 反馈）；全屏查看器传 false，由查看器 UI 自行反馈
    func ocrImage(_ item: ClipboardItem, force: Bool = false, toastResult: Bool = true,
                  completion: ((String?) -> Void)? = nil) {
        guard item.kind == .image else { completion?(nil); return }
        let cached = item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !force && !cached.isEmpty {
            if toastResult {
                showToast(cached.replacingOccurrences(of: "\n", with: " ").prefix(60) + "…（已提取，⌘O 重新识别）")
            }
            completion?(cached)
            return
        }
        guard let data = imageData(for: item) else {
            if toastResult { showToast("暂无图片数据，无法识别") }
            completion?(nil)
            return
        }
        if toastResult { showToast("OCR 提取中…") }
        performOCR(id: item.id, data: data) { [weak self] text in
            guard let self = self else { completion?(nil); return }
            if let t = text {
                if toastResult { self.showToast("已提取 \(t.components(separatedBy: .newlines).count) 行") }
                completion?(t)
            } else {
                if toastResult { self.showToast("未识别到文字") }
                completion?(nil)
            }
        }
    }

    /// 手动 OCR：单选一张，或多选模式下对选中图片批量提词
    private func ocrSelected() {
        let images: [ClipboardItem]
        if model.multiMode && !model.multiSelected.isEmpty {
            images = model.items.filter { model.multiSelected.contains($0.id) && $0.kind == .image }
        } else if let item = selectedItem() {
            images = item.kind == .image ? [item] : []
        } else { return }
        guard !images.isEmpty else {
            showToast("请先选中图片条目")
            return
        }
        if images.count > 1 { showToast("正在批量识别 \(images.count) 张图片…") }
        var done = 0
        var recognized = 0
        for item in images {
            ocrImage(item, toastResult: images.count == 1) { t in
                done += 1
                if t != nil { recognized += 1 }
                if done == images.count && images.count > 1 {
                    self.showToast("批量识别完成：\(recognized)/\(images.count) 张提取到文字")
                }
            }
        }
    }

    /// 把文字写入剪贴板并提示（统一走注入的 pasteboard，避免绕过抽象直接访问系统剪贴板）
    private func copyTextToPasteboard(_ text: String, prefix: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        pasteboard.writeText(clean)
        noteProgrammaticWrite()
        let lines = clean.components(separatedBy: .newlines).count
        showToast("\(prefix)（\(lines) 行）")
    }

    /// 复制 OCR 提取的文字（全屏查看器按当前识别结果直接传入文本）
    func copyOCRText(_ text: String) {
        copyTextToPasteboard(text, prefix: "已复制提取文字")
    }

    /// 提取文字到剪贴板：已有文字直接复制，否则先识别再复制（右键菜单统一入口）
    func extractTextToClipboard(_ item: ClipboardItem) {
        guard item.kind == .image else { return }
        let cached = item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cached.isEmpty {
            copyTextToPasteboard(cached, prefix: "已复制识别文字")
            return
        }
        guard imageData(for: item) != nil else {
            showToast("暂无图片数据，无法识别")
            return
        }
        showToast("OCR 提取中…")
        ocrImage(item, force: true, toastResult: false) { [weak self] text in
            guard let self = self else { return }
            guard let t = text else {
                self.showToast("未识别到文字")
                return
            }
            self.copyTextToPasteboard(t, prefix: "已复制识别文字")
        }
    }

    func ignoreSource(_ item: ClipboardItem) {
        let bundle = item.sourceBundle
        guard !bundle.isEmpty, bundle != "manual" else {
            showToast("该条目没有来源标识"); return
        }
        if settings.isIgnored(bundle: bundle) { showToast("已在忽略列表"); return }
        settings.ignoreApps.append(bundle)
        showToast("已忽略「\(item.sourceApp)」的记录")
    }

    /// 删除条目：记录最近一次删除，支持 ⌘Z 撤销
    private func delete(_ items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            try? store.delete(id: item.id)
            model.multiSelected.remove(item.id)
        }
        recentlyDeleted = items
        reload()
        showToast(items.count > 1 ? "已删除 \(items.count) 项（⌘Z 撤销）" : "已删除（⌘Z 撤销）")
    }

    func deleteItem(_ item: ClipboardItem) {
        delete([item])
    }

    private func deleteSelected() {
        if model.multiMode && !model.multiSelected.isEmpty {
            delete(model.items.filter { model.multiSelected.contains($0.id) })
        } else if let item = selectedItem() {
            delete([item])
        }
    }

    /// 撤销最近一次删除（恢复原内容、收藏状态与时间戳）
    private func undoDelete() {
        guard !recentlyDeleted.isEmpty else { return }
        let items = recentlyDeleted
        recentlyDeleted = []
        var restored = 0
        for item in items {
            // 按原样恢复（保留 id/时间戳/收藏/分组/缩略图）；若期间已复制同内容则不覆盖、不重排
            if (try? store.insertIfAbsent(item)) == true { restored += 1 }
        }
        reload()
        showToast(restored > 0 ? "已恢复 \(restored) 项" : "没有可撤销的删除")
    }

    func openLink(_ item: ClipboardItem) {
        guard item.kind == .link,
              let url = URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        NSWorkspace.shared.open(url)
    }

    func clearHistory() {
        try? store.clearAll()
        recentlyDeleted = []
        model.multiMode = false
        model.multiSelected.removeAll()
        model.selectedID = nil
        reload()
        showToast("历史已清空")
    }

    func togglePause() {
        settings.togglePause()
        model.paused = settings.paused
        // 同步更新菜单栏图标（确保 Combine sink 即使未触发也立即同步）
        (NSApplication.shared.delegate as? AppDelegate)?.updateStatusIcon()
    }

    func openSettings() { onOpenSettings() }
    func openStats() { onOpenStats() }
    func checkUpdates() { onCheckUpdates() }
    func quitApp() { NSApp.terminate(nil) }

    // MARK: - 对话框

    /// 文本输入对话框：单行（重命名）用 NSTextField，多行（编辑/新建）用 NSTextView；
    /// 统一设置初始焦点并读取结果，避免两个分支各自维护
    private func textDialog(title: String, message: String, initial: String, multiline: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let width: CGFloat = 380
        let field: NSView
        let focusView: NSView
        let readText: () -> String
        if multiline {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 160))
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 160))
            tv.string = initial
            tv.isEditable = true
            tv.isRichText = false
            tv.font = NSFont.systemFont(ofSize: 13)
            tv.isVerticallyResizable = true
            tv.textContainerInset = NSSize(width: 4, height: 4)
            scroll.documentView = tv
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            field = scroll
            focusView = tv
            readText = { tv.string }
        } else {
            let tf = NSTextField(frame: NSRect(x: 0, y: 2, width: width, height: 24))
            tf.stringValue = initial
            field = tf
            focusView = tf
            readText = { tf.stringValue }
        }
        alert.accessoryView = field
        // 附件视图挂载后设置初始焦点：弹窗一出现即可直接输入
        alert.window.initialFirstResponder = focusView
        alert.window.makeFirstResponder(focusView)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return readText()
    }
}