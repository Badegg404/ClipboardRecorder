import AppKit
import SwiftUI

/// 无边框面板子类：允许成为 key window。
/// NSPanel 在 .borderless 样式下 canBecomeKey 默认为 false，
/// 导致面板永远无法成为 key window——搜索框无法获得键盘焦点、键盘导航全部失效。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 面板控制器
final class PanelController: NSObject, NSWindowDelegate {
    let store: Store
    let settings: Settings
    let history: HistoryManager
    let pasteboard: PasteboardProviding
    let model = PanelModel()
    let onOpenSettings: () -> Void
    let onOpenStats: () -> Void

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
    weak var statusButton: NSStatusBarButton?

    init(store: Store, settings: Settings, history: HistoryManager,
         pasteboard: PasteboardProviding,
         onOpenSettings: @escaping () -> Void, onOpenStats: @escaping () -> Void) {
        self.store = store
        self.settings = settings
        self.history = history
        self.pasteboard = pasteboard
        self.onOpenSettings = onOpenSettings
        self.onOpenStats = onOpenStats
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
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                            styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1)
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.minSize = NSSize(width: 340, height: 200)
        panel.maxSize = NSSize(width: 900, height: 1400)
        panel.delegate = self
        let hosting = NSHostingView(rootView: PanelView(controller: self, model: model))
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 16
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        panel.setContentSize(NSSize(width: 380, height: 560))
        applyAppearance()
    }

    /// 应用面板外观：深色固定（darkAqua + 深灰底）或跟随系统（nil + 系统底色）；
    /// 内容颜色由 SwiftUI 语义色（Color.primary 等）随外观自动切换
    private func applyAppearance() {
        let dark = settings.panelAppearance == 0
        panel.appearance = dark ? NSAppearance(named: .darkAqua) : nil
        panel.backgroundColor = dark
            ? NSColor(calibratedWhite: 0.12, alpha: 1)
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
    func hide() { panel.orderOut(nil) }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        applyAppearance()   // 每次打开面板同步外观设置
        reload()
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
        if let btn = statusButton, let win = btn.window {
            let btnFrame = btn.convert(btn.bounds, to: nil)
            let btnScreenRect = win.convertToScreen(btnFrame)
            let x = btnScreenRect.midX - size.width / 2
            let y = btnScreenRect.minY - size.height - 4
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            guard let screen = NSScreen.main?.visibleFrame else { return }
            let x = max(screen.minX + 8, screen.midX - size.width / 2)
            let y = max(screen.minY + 8, screen.maxY - size.height - 36)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }

    // MARK: - 数据加载

    /// 直接查询刷新（同步执行，快）
    func reload() {
        model.items = (try? store.search(query: model.query, filter: model.kindFilter, limit: 300)) ?? []
        model.paused = settings.paused
        if let sel = model.selectedID, !model.items.contains(where: { $0.id == sel }) {
            model.selectedID = model.items.first?.id
        }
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
        model.toast = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            if self?.model.toast == msg { self?.model.toast = nil }
        }
    }

    // MARK: - 微信式全屏图片查看器

    var isPreviewVisible: Bool {
        previewWindow?.isVisible ?? false
    }

    /// 双击缩略图 → 全屏查看（独立窗口盖满当前屏幕，点击/Esc/手势关闭）
    /// 传入来源条目以提供 OCR 提词上下文（查看器内可直接识别/复制文字）
    func showImagePreview(_ item: ClipboardItem) {
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first,
              let data = item.imageData,
              let image = NSImage(data: data) else { return }
        let model = ImagePreviewModel(image: image, onClose: { [weak self] in self?.closeImagePreview() })
        model.item = item
        model.onOCRRequest = { [weak self] it, completion in
            guard let self = self else { return }
            self.ocrImage(it, toastResult: false) { text in
                DispatchQueue.main.async { completion(text) }
            }
        }
        model.onCopyOCR = { [weak self] it in self?.copyOCRText(it) }
        previewModel = model

        if previewWindow == nil {
            let win = KeyablePanel(contentRect: screen.visibleFrame,
                                   styleMask: [.borderless, .fullSizeContentView],
                                   backing: .buffered, defer: false)
            win.level = .floating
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
        case 18...26: if cmd { quickPaste(Int(e.keyCode) - 18); return nil }     // ⌘1-9
        case 45: if cmd { newTextItem(); return nil }                            // ⌘N
        case 14: if cmd { editSelected(); return nil }                           // ⌘E
        case 15: if cmd { renameSelected(); return nil }                         // ⌘R
        case 35: if cmd { pinSelected(); return nil }                            // ⌘P
        case 31: if cmd { ocrSelected(); return nil }                            // ⌘O
        case 17: if cmd { togglePause(); return nil }                            // ⌘T
        case 0:  if cmd { selectAll(); return nil }                              // ⌘A
        case 51: if cmd { deleteSelected(); return nil }                         // ⌘⌫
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
        guard settings.pasteSimulate && PasteHelper.accessibilityGranted else {
            pasteboard.write(item)
            if settings.pasteSimulate {
                maybeRequestAccessibility()
                showToast("已复制 — 未授权辅助功能，请手动 ⌘V")
            } else {
                showToast("已复制")
            }
            return
        }
        PasteHelper.paste(item, pasteboard: pasteboard,
                          hide: { [weak self] in self?.hide() },
                          thenActivate: previousApp)
    }

    func copyItem(_ item: ClipboardItem) {
        pasteboard.write(item)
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
        hide()
        if let app = previousApp { app.activate(options: [.activateAllWindows]) }
        guard settings.pasteSimulate && PasteHelper.accessibilityGranted else {
            pasteboard.write(items[0])
            maybeRequestAccessibility()
            showToast("已复制第一项 — 授权后可连续粘贴")
            return
        }
        for (i, item) in items.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.24) { [weak self] in
                self?.pasteboard.write(item)
                PasteHelper.postCmdV()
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
        if history.addManualText(s) != nil { reload(); showToast("已新建") }
    }

    func editItem(_ item: ClipboardItem) {
        if item.kind == .image { renameItem(item); return }
        guard let newText = textDialog(title: "编辑文本", message: "修改内容", initial: item.text, multiline: true) else { return }
        do {
            try store.updateText(id: item.id, newText: newText)
            reload()
            showToast("已更新")
        } catch {
            showToast("更新失败：\(error)")
        }
    }

    func renameItem(_ item: ClipboardItem) {
        guard let name = textDialog(title: "重命名", message: "自定义名称", initial: item.name, multiline: false) else { return }
        try? store.updateName(id: item.id, name: name.trimmingCharacters(in: .whitespaces))
        reload()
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

    /// 图片 OCR：后台提词 → 入库 → 刷新。completion 在主线程回传提取文本（nil = 无文字/失败）。
    /// toastResult=true 用于右键/⌘O（弹 toast 反馈）；全屏查看器传 false，由查看器 UI 自行反馈
    func ocrImage(_ item: ClipboardItem, toastResult: Bool = true,
                  completion: ((String?) -> Void)? = nil) {
        guard item.kind == .image else { completion?(nil); return }
        guard let data = item.imageData else {
            if toastResult { showToast("暂无图片数据，无法识别") }
            completion?(nil)
            return
        }
        if !item.ocrText.isEmpty {
            if toastResult {
                showToast(item.ocrText.replacingOccurrences(of: "\n", with: " ").prefix(60) + "…（已提取，⌘O 重新识别）")
            }
            completion?(item.ocrText)
            return
        }
        if toastResult { showToast("OCR 提取中…") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = OCR.recognizeText(in: data)
            DispatchQueue.main.async {
                guard let self = self else { completion?(nil); return }
                if let t = text, !t.isEmpty {
                    try? self.store.setOCR(id: item.id, text: t)
                    self.reload()
                    if toastResult { self.showToast("已提取 \(t.components(separatedBy: .newlines).count) 行") }
                    completion?(t)
                } else {
                    if toastResult { self.showToast("未识别到文字") }
                    completion?(nil)
                }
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

    /// 复制 OCR 提取的文字（右键菜单 / 全屏查看器）
    func copyOCRText(_ item: ClipboardItem) {
        let text = item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            showToast("该图片尚未提取文字")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast("已复制提取文字（\(text.components(separatedBy: .newlines).count) 行）")
    }

    /// 提取文字到剪贴板：已有文字直接复制，否则先识别再复制（右键菜单统一入口）
    func extractTextToClipboard(_ item: ClipboardItem) {
        guard item.kind == .image else { return }
        if !item.ocrText.isEmpty {
            let text = item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            showToast("已复制识别文字（\(text.components(separatedBy: .newlines).count) 行）")
            return
        }
        guard let data = item.imageData else { showToast("暂无图片数据，无法识别"); return }
        showToast("OCR 提取中…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let text = OCR.recognizeText(in: data)
            DispatchQueue.main.async {
                if let t = text, !t.isEmpty {
                    try? self.store.setOCR(id: item.id, text: t)
                    self.reload()
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(t, forType: .string)
                    self.showToast("已复制识别文字（\(t.components(separatedBy: .newlines).count) 行）")
                } else {
                    self.showToast("未识别到文字")
                }
            }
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

    func deleteItem(_ item: ClipboardItem) {
        try? store.delete(id: item.id)
        reload()
    }
    private func deleteSelected() {
        if model.multiMode && !model.multiSelected.isEmpty {
            for id in model.multiSelected { try? store.delete(id: id) }
            model.multiSelected.removeAll()
        } else if let item = selectedItem() {
            try? store.delete(id: item.id)
        }
        reload()
    }

    func clearHistory() {
        try? store.clearAll()
        reload()
        showToast("历史已清空")
    }

    func togglePause() {
        settings.togglePause()
        model.paused = settings.paused
        // 同步更新菜单栏图标（确保 Combine sink 即使未触发也立即同步）
        (NSApplication.shared.delegate as? AppDelegate)?.updateStatusIcon()
        withAnimation(.easeOut(duration: 0.2)) {
            reload()
        }
    }

    func openSettings() { onOpenSettings() }
    func openStats() { onOpenStats() }
    func quitApp() { NSApp.terminate(nil) }

    // MARK: - 对话框

    private func textDialog(title: String, message: String, initial: String, multiline: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: multiline ? 160 : 26))
        if multiline {
            let scroll = NSScrollView(frame: container.bounds)
            let tv = NSTextView(frame: container.bounds)
            tv.string = initial
            tv.isEditable = true
            tv.isRichText = false
            tv.font = NSFont.systemFont(ofSize: 13)
            scroll.documentView = tv
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            container.addSubview(scroll)
        } else {
            let tf = NSTextField(frame: NSRect(x: 0, y: 2, width: 380, height: 24))
            tf.stringValue = initial
            container.addSubview(tf)
            alert.accessoryView = container
            alert.window.makeFirstResponder(tf)
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            return tf.stringValue
        }
        alert.accessoryView = container
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        if let scroll = container.subviews.first as? NSScrollView, let tv = scroll.documentView as? NSTextView {
            return tv.string
        }
        return nil
    }
}