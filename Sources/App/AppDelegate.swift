import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = Settings.shared
    private(set) var store: Store!
    private var history: HistoryManager!
    private var monitor: ClipboardMonitor!
    private var panel: PanelController!
    private var updater: Updater!
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    /// 全局热键注册是否成功（冲突/非法时失败，需提示用户）
    private(set) var hotkeyOK = true
    private var settingsWindow: NSWindow?
    private var statsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    private var dataDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipboardRecorder", isDirectory: true)
    }
    private var dbPath: String { dataDir.appendingPathComponent("clipboard.db").path }

    // MARK: - 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例保护：剪贴板库为 SQLite 单写者模型，双实例会导致写入冲突
        if ProcessInfo.processInfo.environment["CLIP_SKIP_SINGLE_INSTANCE"] != "1",
           let bid = Bundle.main.bundleIdentifier,
           let dupe = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
               .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            let alert = NSAlert()
            alert.messageText = "剪贴板记录器已在运行"
            alert.informativeText = "请切换到已运行的实例（菜单栏图标）。"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        do {
            store = try Store(path: dbPath)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开数据库"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        // 数据文件权限收紧（目录 0700 / 文件 600）
        secureDataDirectory(dataDir)
        // 清理改为时间/条数二选一：收敛历史版本可能并存的两个维度
        settings.normalizeCleanup()
        history = HistoryManager(store: store, settings: settings)
        setupStatusItem()
        panel = PanelController(store: store, settings: settings, history: history,
                                pasteboard: SystemPasteboard(),
                                onOpenSettings: { [weak self] in self?.showSettings() },
                                onOpenStats: { [weak self] in self?.showStats() })
        panel.statusButton = statusItem.button
        monitor = ClipboardMonitor(pasteboard: SystemPasteboard(), history: history) { [weak self] _ in
            self?.panel.reload()
        }
        monitor.start()
        installHotkey()
        rebuildMenu()   // 反映热键注册状态（失败时菜单显示 ⚠️）
        observeSettingsChanges()

        updater = Updater(settings: settings)
        if settings.autoCheckUpdates && ProcessInfo.processInfo.environment["CLIP_NO_AUTOUPDATE"] != "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.updater.check(force: false, completion: nil)
            }
        }
        // 图片自动 OCR：监听器捕获图片后异步提词
        if settings.autoOCR {
            monitor.onImageCaptured = { [weak self] item in
                guard let self = self, let data = item.imageData else { return }
                DispatchQueue.global(qos: .utility).async {
                    let text = OCR.recognizeText(in: data)
                    if let t = text, !t.isEmpty {
                        try? self.store.setOCR(id: item.id, text: t)
                        DispatchQueue.main.async { self.panel.reload() }
                    }
                }
            }
        }

        // 首次启动引导
        if !settings.hasLaunchedBefore {
            settings.hasLaunchedBefore = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.showWelcome()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = statusImage(paused: settings.paused)
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        buildMenu()
    }

    private func statusImage(paused: Bool) -> NSImage? {
        let img = NSImage(systemSymbolName: paused ? "pause.circle" : "doc.on.clipboard",
                          accessibilityDescription: "剪贴板记录器")
        img?.isTemplate = true
        return img
    }

    private func buildMenu() {
        statusMenu = NSMenu()
        statusMenu.delegate = self
        let hotkeyStr = hotkeyDisplayString(keyCode: settings.hotkeyKeyCode, flags: settings.hotkeyFlags)
        let hotkeyTitle = hotkeyOK
            ? "打开剪贴板历史（\(hotkeyStr)）"
            : "打开剪贴板历史（\(hotkeyStr)）⚠️ 注册失败，请到设置重新录制"
        statusMenu.addItem(withTitle: hotkeyTitle, action: #selector(openPanel), keyEquivalent: "")
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "新建文本项（⌘N）", action: #selector(newText), keyEquivalent: "")
        let pauseItem = statusMenu.addItem(withTitle: "暂停记录", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.state = settings.paused ? .on : .off
        statusMenu.addItem(.separator())
        let loginItem = statusMenu.addItem(withTitle: "登录时自动启动", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.state = LoginItem.isEnabled ? .on : .off
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "统计…", action: #selector(showStats), keyEquivalent: "")
        statusMenu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "")
        statusMenu.addItem(withTitle: "清空历史…", action: #selector(clearHistory), keyEquivalent: "")
        statusMenu.addItem(withTitle: "检查更新…", action: #selector(checkUpdates), keyEquivalent: "")
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "退出", action: #selector(quit), keyEquivalent: "q")
        for item in statusMenu.items { item.target = self }
    }

    @objc private func statusClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            statusItem.menu = statusMenu
            statusItem.button?.performClick(nil)
        } else {
            togglePanel()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    func updateStatusIcon() {
        statusItem.button?.image = statusImage(paused: settings.paused)
        if let idx = statusMenu.items.firstIndex(where: { $0.title == "暂停记录" }) {
            statusMenu.item(at: idx)?.state = settings.paused ? .on : .off
        }
    }

    @objc private func openPanel() { togglePanel() }
    @objc private func newText() { panel.newTextItem() }
    @objc private func togglePause() { settings.togglePause(); updateStatusIcon(); panel.reload() }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空全部历史？"
        alert.informativeText = "此操作不可撤销，收藏项也会被删除。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            panel.clearHistory()
        }
    }
    @objc private func toggleLoginItem() {
        if LoginItem.isEnabled { LoginItem.disable() } else { LoginItem.enable() }
        buildMenu()
    }
    @objc private func togglePanel() { panel.toggle() }
    @objc private func checkUpdates() { updater.check(force: true) { [weak self] msg in self?.showAlert(msg) } }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - 窗口

    @objc func showSettings() {
        if settingsWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                               styleMask: [.titled, .closable, .miniaturizable],
                               backing: .buffered, defer: false)
            win.title = "设置"
            win.isReleasedWhenClosed = false
            let content = SettingsView(settings: settings, store: store,
                                       currentVersion: updater.currentVersion,
                                       dataPath: dbPath,
                                       onCheckUpdates: { [weak self] in
                                           self?.updater.check(force: true) { [weak self] msg in self?.showAlert(msg) }
                                       },
                                       onClearHistory: { [weak self] in self?.panel.clearHistory() },
                                       onRequestAccessibility: { PasteHelper.requestAccessibility() },
                                       hotkeyOK: hotkeyOK)
            win.contentView = NSHostingView(rootView: content)
            settingsWindow = win
        }
        centerAndShow(settingsWindow!)
    }

    @objc func showWelcome() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 440),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "欢迎"
        win.isReleasedWhenClosed = false
        let content = WelcomeView(settings: settings) { [weak self] in
            guard let self = self else { return }
            win.close()
            // 欢迎后弹出面板让用户立刻体验
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.panel.show()
            }
        }
        win.contentView = NSHostingView(rootView: content)
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showStats() {
        if statsWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460),
                               styleMask: [.titled, .closable, .resizable],
                               backing: .buffered, defer: false)
            win.title = "统计"
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 360, height: 380)
            win.contentView = NSHostingView(rootView: StatisticsView(store: store))
            statsWindow = win
        }
        centerAndShow(statsWindow!)
    }

    private func centerAndShow(_ win: NSWindow) {
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showAlert(_ msg: String) {
        let a = NSAlert()
        a.messageText = msg
        a.runModal()
    }

    // MARK: - 热键与设置联动

    /// 注册全局热键；返回是否成功。失败（组合被占用等）时菜单/设置页会给出提示
    @discardableResult
    func installHotkey() -> Bool {
        Hotkey.uninstallAll()
        let ok = Hotkey.install(keyCode: UInt32(settings.hotkeyKeyCode),
                                flags: settings.hotkeyFlags, id: 1) { [weak self] in
            self?.togglePanel()
        }
        hotkeyOK = ok
        if !ok {
            panel.showToast("热键注册失败：与其他应用冲突，请到设置重新录制")
        }
        return ok
    }

    private func observeSettingsChanges() {
        settings.$retentionDays.dropFirst().sink { [weak self] (days: Int) in
            guard let self = self else { return }
            _ = try? self.store.purge(olderThanDays: days)
            self.panel.reload()
        }.store(in: &cancellables)

        settings.$retentionCount.dropFirst().sink { [weak self] (count: Int) in
            guard let self = self else { return }
            _ = try? self.store.trim(keepingLatest: count)
            self.panel.reload()
        }.store(in: &cancellables)

        settings.$hotkeyKeyCode.combineLatest(settings.$hotkeyFlags).sink { [weak self] (_: (UInt, UInt)) in
            self?.installHotkey()
            self?.rebuildMenu()
        }.store(in: &cancellables)

        settings.$paused.dropFirst().sink { [weak self] (_: Bool) in
            self?.updateStatusIcon()
        }.store(in: &cancellables)
    }

    private func rebuildMenu() {
        buildMenu()
        statusItem.menu = nil
    }
}
