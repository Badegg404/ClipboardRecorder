import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = Settings.shared
    private(set) var store: Store!
    private var history: HistoryManager!
    private var monitor: ClipboardMonitor!
    private var panel: PanelController!
    private var updater: Updater!
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var settingsWindow: NSWindow?
    private var statsWindow: NSWindow?
    private var autoUpdateTimer: Timer?
    /// 重启应用（授权生效/更新安装）时跳过退出清空历史
    var suppressClearOnQuit = false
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
           NSRunningApplication.runningApplications(withBundleIdentifier: bid)
               .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            let alert = NSAlert()
            alert.messageText = "剪贴簿已在运行"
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
        // 登录自启以磁盘 LaunchAgent 为准同步到设置；已开启时重写 plist，修正应用被移动后的可执行路径
        let launchEnabled = LoginItem.isEnabled
        if settings.launchAtLogin != launchEnabled {
            settings.launchAtLogin = launchEnabled
        } else if launchEnabled {
            LoginItem.enable()
        }
        history = HistoryManager(store: store, settings: settings)
        setupStatusItem()
        panel = PanelController(store: store, settings: settings, history: history,
                                pasteboard: SystemPasteboard(),
                                onOpenSettings: { [weak self] in self?.showSettings() },
                                onOpenStats: { [weak self] in self?.showStats() },
                                onCheckUpdates: { [weak self] in self?.checkUpdates() })
        panel.statusButton = statusItem.button
        monitor = ClipboardMonitor(pasteboard: SystemPasteboard(), history: history) { [weak self] _ in
            self?.panel.dataDidChange()
        }
        // 打开面板前先主动轮询一次，避免「刚复制就按快捷键」时最新内容尚未入库（轮询间隔 0.5s）
        panel.onWillShow = { [weak self] in self?.monitor.poll() }
        // 面板自身写入剪贴板（粘贴/复制/恢复原剪贴板）后同步 changeCount，避免自我记录造成历史重复置顶
        panel.onProgrammaticWrite = { [weak self] in self?.monitor.acknowledgeCurrentChange() }
        // 截图期间暂停定时轮询，避免截图刚写入剪贴板时被定时器抢先消费掉来源信息
        panel.onScreenshotActivityChanged = { [weak self] active in
            if active { self?.monitor.stop() } else { self?.monitor.start() }
        }
        // 框选截图完成后立即轮询剪贴板：带原应用来源、绕过暂停记录状态，把截图作为最新内容写入历史
        panel.onScreenshotCompleted = { [weak self] app in
            self?.monitor.poll(sourceApp: app?.localizedName ?? "截图",
                                sourceBundle: app?.bundleIdentifier ?? "",
                                bypassPause: true)
        }
        monitor.start()
        installHotkey()
        rebuildMenu()   // 反映热键注册状态（失败时菜单显示 ⚠️）
        observeSettingsChanges()
        backfillThumbnails()
        backfillOCR()

        updater = Updater(settings: settings)
        if settings.autoCheckUpdates && ProcessInfo.processInfo.environment["CLIP_NO_AUTOUPDATE"] != "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.updater.check(force: false, completion: nil)
            }
            // 菜单栏常驻不重启也要能收到新版本：每 3 小时自动检查一次
            let timer = Timer(timeInterval: 3 * 3600, repeats: true) { [weak self] _ in
                guard let self = self, self.settings.autoCheckUpdates else { return }
                self.updater.check(force: false, completion: nil)
            }
            RunLoop.main.add(timer, forMode: .common)
            autoUpdateTimer = timer
        }
        // 图片自动 OCR：始终挂接钩子，捕获时再判断开关（设置中切换自动 OCR 可即时生效，无需重启）
        monitor.onImageCaptured = { [weak self] item in
            guard let self = self, self.settings.autoOCR, let data = item.imageData else { return }
            guard item.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            DispatchQueue.global(qos: .utility).async {
                let text = OCR.recognizeText(in: data)?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let t = text, !t.isEmpty else { return }
                try? self.store.setOCR(id: item.id, text: t)
                DispatchQueue.main.async { self.panel.dataDidChange() }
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

    /// 退出时按设置清空全部历史
    func applicationWillTerminate(_ notification: Notification) {
        autoUpdateTimer?.invalidate()
        autoUpdateTimer = nil
        if settings.clearOnQuit && !suppressClearOnQuit, let store = store {
            try? store.clearAll()
        }
    }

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
                          accessibilityDescription: "剪贴簿")
        img?.isTemplate = true
        return img
    }

    private func buildMenu() {
        statusMenu = NSMenu()
        statusMenu.delegate = self
        let hotkeyStr = hotkeyDisplayString(keyCode: settings.hotkeyKeyCode, flags: settings.hotkeyFlags)
        let hotkeyTitle = settings.hotkeyAvailable
            ? "打开剪贴板历史（\(hotkeyStr)）"
            : "打开剪贴板历史（\(hotkeyStr)）⚠️ 注册失败，请到设置重新录制"
        statusMenu.addItem(withTitle: hotkeyTitle, action: #selector(openPanel), keyEquivalent: "")
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "新建文本项（⌘N）", action: #selector(newText), keyEquivalent: "")
        let pauseItem = statusMenu.addItem(withTitle: "暂停记录", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.state = settings.paused ? .on : .off
        statusMenu.addItem(.separator())
        let loginItem = statusMenu.addItem(withTitle: "登录时自动启动", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.state = settings.launchAtLogin ? .on : .off
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "统计…", action: #selector(showStats), keyEquivalent: "")
        statusMenu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: "")
        statusMenu.addItem(withTitle: "导出历史…", action: #selector(exportHistory), keyEquivalent: "")
        statusMenu.addItem(withTitle: "导入历史…", action: #selector(importHistory), keyEquivalent: "")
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
    @objc private func togglePause() { settings.togglePause(); updateStatusIcon(); panel.syncPaused() }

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
        // 统一由 settings.launchAtLogin 驱动 LoginItem 与菜单状态，避免菜单/设置两处状态不同步
        settings.launchAtLogin.toggle()
    }
    @objc private func togglePanel() { panel.toggle() }
    @objc private func checkUpdates() { updater.check(force: true) { [weak self] msg in self?.showAlert(msg) } }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - 导出 / 导入

    @objc private func exportHistory() {
        guard let store = store else { return }
        let save = NSSavePanel()
        save.title = "导出剪贴板历史"
        save.nameFieldStringValue = "剪贴簿-历史备份.json"
        save.allowedContentTypes = [UTType.json]
        NSApp.activate(ignoringOtherApps: true)
        guard save.runModal() == .OK, let url = save.url else { return }
        // 大历史库的读取与 JSON 编码放到后台，避免冻结界面
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let items = try store.allItems()
                let data = try HistoryArchiveCodec.encode(items)
                try data.write(to: url, options: .atomic)
                let count = items.count
                DispatchQueue.main.async {
                    self?.showAlert("导出成功", "已导出 \(count) 条历史记录（明文 JSON，请妥善保管）。")
                }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async { self?.showAlert("导出失败", msg) }
            }
        }
    }

    @objc private func importHistory() {
        guard let store = store else { return }
        let open = NSOpenPanel()
        open.title = "导入剪贴板历史"
        open.allowedContentTypes = [UTType.json]
        open.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard open.runModal() == .OK, let url = open.url else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let data = try Data(contentsOf: url)
                let items = try HistoryArchiveCodec.decode(data)
                var imported = 0
                var skipped = 0
                for var item in items {
                    // 旧备份缺缩略图时补生成
                    if item.kind == .image, item.thumbnailData == nil, let img = item.imageData {
                        item.thumbnailData = ImageProcessing.thumbnailData(from: img)
                    }
                    // 保留备份中的原时间戳/收藏/分组；已存在内容跳过，不覆盖现有条目排序
                    if try store.insertIfAbsent(item) { imported += 1 } else { skipped += 1 }
                }
                DispatchQueue.main.async {
                    self?.panel.dataDidChange()
                    if self?.settings.autoOCR == true { self?.backfillOCR() }
                    self?.showAlert("导入完成", "新增 \(imported) 条，跳过重复 \(skipped) 条。")
                }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async { self?.showAlert("导入失败", msg) }
            }
        }
    }

    // MARK: - 旧数据补全（缩略图 / OCR）

    /// 为旧版本没有缩略图的图片异步逐张补全缩略图（流式处理，避免内存峰值）
    private func backfillThumbnails() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self, let store = self.store else { return }
            let ids = (try? store.imageIDsMissingThumbnail()) ?? []
            guard !ids.isEmpty else { return }
            var changed = false
            for id in ids {
                guard let item = try? store.fetch(id: id), let data = item.imageData,
                      let thumb = ImageProcessing.thumbnailData(from: data) else { continue }
                try? store.setThumbnail(id: id, data: thumb)
                changed = true
            }
            if changed { DispatchQueue.main.async { self.panel.dataDidChange() } }
        }
    }

    /// 已开启图片自动 OCR 时，对历史中尚未识别的图片逐张补跑识别
    private func backfillOCR() {
        guard settings.autoOCR else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self, let store = self.store else { return }
            let ids = (try? store.imageIDsMissingOCR()) ?? []
            guard !ids.isEmpty else { return }
            var changed = false
            for id in ids {
                guard let item = try? store.fetch(id: id), let data = item.imageData,
                      let raw = OCR.recognizeText(in: data) else { continue }
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                try? store.setOCR(id: id, text: text)
                changed = true
            }
            if changed { DispatchQueue.main.async { self.panel.dataDidChange() } }
        }
    }

    // MARK: - 窗口

    @objc func showSettings() {
        if settingsWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 720),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
            win.title = "设置"
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 540, height: 480)
            let content = SettingsView(settings: settings, store: store,
                                       currentVersion: updater.currentVersion,
                                       dataPath: dbPath,
                                       onCheckUpdates: { [weak self] in
                                           self?.updater.check(force: true) { [weak self] msg in self?.showAlert(msg) }
                                       },
                                       onClearHistory: { [weak self] in self?.panel.clearHistory() },
                                       onRequestAccessibility: { PasteHelper.requestAccessibility() },
                                       onExportHistory: { [weak self] in self?.exportHistory() },
                                       onImportHistory: { [weak self] in self?.importHistory() })
            win.contentView = NSHostingView(rootView: content)
            settingsWindow = win
        }
        centerAndShow(settingsWindow!)
    }

    @objc func showWelcome() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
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
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 510),
                               styleMask: [.titled, .closable, .resizable],
                               backing: .buffered, defer: false)
            win.title = "统计"
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 400, height: 420)
            statsWindow = win
        }
        // 每次打开重建视图，触发 onAppear 重新统计（窗口复用时可拿到最新数据）
        statsWindow?.contentView = NSHostingView(rootView: StatisticsView(store: store))
        centerAndShow(statsWindow!)
    }

    private func centerAndShow(_ win: NSWindow) {
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showAlert(_ msg: String) {
        showAlert("提示", msg)
    }

    private func showAlert(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.runModal()
    }

    // MARK: - 热键与设置联动

    /// 注册全局热键（面板 + 截图）；返回面板热键是否成功。失败（组合被占用等）时菜单/设置页会给出提示
    @discardableResult
    func installHotkey() -> Bool {
        Hotkey.uninstallAll()
        let panelOK = Hotkey.install(keyCode: UInt32(settings.hotkeyKeyCode),
                                     flags: settings.hotkeyFlags, id: 1) { [weak self] in
            self?.togglePanel()
        }
        let shotOK = Hotkey.install(keyCode: UInt32(settings.screenshotHotkeyKeyCode),
                                    flags: settings.screenshotHotkeyFlags, id: 2) { [weak self] in
            self?.panel.startScreenshot()
        }
        settings.hotkeyAvailable = panelOK
        settings.screenshotHotkeyAvailable = shotOK
        if !panelOK {
            panel.showToast("打开面板热键注册失败：与其他应用冲突，请到设置重新录制")
        } else if !shotOK {
            panel.showToast("截图热键注册失败：与其他应用冲突，请到设置重新录制")
        }
        return panelOK
    }

    private func observeSettingsChanges() {
        // 清理设置只保存，不立即删除历史：避免切换清理方式（默认 30 天/50 条）或调整自定义值时误删数据；
        // 真正的清理在下次复制入库（HistoryManager.applyRetention）或手动新建时执行
        settings.$retentionDays.dropFirst().sink { [weak self] (_: Int) in
            self?.panel.dataDidChange()
        }.store(in: &cancellables)

        settings.$retentionCount.dropFirst().sink { [weak self] (_: Int) in
            self?.panel.dataDidChange()
        }.store(in: &cancellables)

        settings.$panelAppearance.dropFirst().sink { [weak self] (_: Int) in
            self?.panel.refreshAppearance()
        }.store(in: &cancellables)

        // 录制快捷键时 keyCode 与 flags 会先后赋值，防抖合并为一次注册（面板热键与截图热键任一变化都重新注册）；
        // dropFirst 跳过初始值（启动时已显式注册一次，避免重复卸载/注册）
        settings.$hotkeyKeyCode.combineLatest(settings.$hotkeyFlags,
                                               settings.$screenshotHotkeyKeyCode,
                                               settings.$screenshotHotkeyFlags)
            .dropFirst()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.installHotkey()
                self?.rebuildMenu()
            }.store(in: &cancellables)

        settings.$paused.dropFirst().sink { [weak self] (_: Bool) in
            self?.updateStatusIcon()
        }.store(in: &cancellables)

        // 设置页与菜单栏共用 launchAtLogin，状态变化时统一落盘并刷新菜单勾选
        settings.$launchAtLogin.dropFirst().sink { [weak self] (enabled: Bool) in
            if enabled { LoginItem.enable() } else { LoginItem.disable() }
            self?.rebuildMenu()
        }.store(in: &cancellables)

        // 运行中开启图片自动 OCR 时，立即对历史中未识别的图片补跑
        settings.$autoOCR.dropFirst().sink { [weak self] (enabled: Bool) in
            if enabled { self?.backfillOCR() }
        }.store(in: &cancellables)
    }

    private func rebuildMenu() {
        buildMenu()
        statusItem.menu = nil
    }
}
