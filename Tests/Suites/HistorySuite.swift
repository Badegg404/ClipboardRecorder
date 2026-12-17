import Foundation

func suiteHistoryCapture() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)

    // 文本 → 入库，text 类型
    let item = history.consider(PasteboardSnapshot(text: "hello", imageData: nil),
                                sourceApp: "Editor", sourceBundle: "com.editor")
    try assertNotNil(item, "文本入库")
    try assertEqual(item?.kind, .text)
    try assertEqual(item?.sourceApp, "Editor")

    // URL → link 类型
    let link = history.consider(PasteboardSnapshot(text: "https://x.com", imageData: nil),
                                sourceApp: "Safari", sourceBundle: "com.apple.Safari")
    try assertEqual(link?.kind, .link)

    // 图片快照 → image 类型 + 尺寸
    let img = history.consider(PasteboardSnapshot(text: nil, imageData: Data([2, 2]), imageWidth: 10, imageHeight: 20),
                               sourceApp: "Photo", sourceBundle: "com.photo")
    try assertEqual(img?.kind, .image)
    try assertEqual(img?.imageWidth, 10)

    // 空快照 → 不入库
    try assertNil(history.consider(PasteboardSnapshot(text: nil, imageData: nil), sourceApp: nil, sourceBundle: nil))

    // 去重：连续复制相同内容 → 仍一条
    let snap = PasteboardSnapshot(text: "dup-me", imageData: nil)
    _ = history.consider(snap, sourceApp: "A", sourceBundle: "a")
    _ = history.consider(snap, sourceApp: "A", sourceBundle: "a")
    try assertEqual(try store.count(), 4, "1文本+1链接+1图片+1手动重复=4")
}

func suiteIgnore() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)
    let snap = PasteboardSnapshot(text: "敏感内容", imageData: nil)

    try assertNotNil(history.consider(snap, sourceApp: "App", sourceBundle: "com.foo.bar"), "未忽略应入库")

    settings.ignoreApps = ["com.foo.bar"]
    try assertNil(history.consider(snap, sourceApp: "App", sourceBundle: "com.foo.bar"), "忽略后不入库")
    try assertNil(history.consider(snap, sourceApp: "App", sourceBundle: "COM.FOO.BAR"), "忽略大小写不敏感")
    try assertNotNil(history.consider(snap, sourceApp: "Other", sourceBundle: "com.other"), "其他 app 不受影响")

    settings.ignoreApps = []
    try assertNotNil(history.consider(snap, sourceApp: "App", sourceBundle: "com.foo.bar"), "移除后恢复记录")
}

func suitePauseManual() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)
    let snap = PasteboardSnapshot(text: "内容", imageData: nil)

    settings.paused = true
    try assertNil(history.consider(snap, sourceApp: nil, sourceBundle: nil), "暂停期间不入库")
    settings.paused = false
    try assertNotNil(history.consider(snap, sourceApp: nil, sourceBundle: nil), "恢复后入库")

    // 手动新建
    try assertNotNil(history.addManualText("手动内容"), "手动新建成功")
    try assertNil(history.addManualText("   "), "空白忽略")
    try assertEqual(try store.count(), 2, "1 剪贴板 + 1 手动")
    try assertEqual(history.addManualText("https://example.com")?.kind, .link, "手动链接识别")
    try assertEqual(history.addManualText("手动内容")?.text, "手动内容", "手动重复去重置顶")
    try assertEqual(try store.count(), 3, "去重后仍 3 条")
}

func suiteRetentionInConsider() throws {
    let now = Date().timeIntervalSince1970
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)

    // 时间策略随 consider 触发
    _ = try store.add(sampleItem(text: "十日前", createdAt: now - 10 * 86400))
    settings.retentionDays = 7
    _ = history.consider(PasteboardSnapshot(text: "今天", imageData: nil), sourceApp: nil, sourceBundle: nil)
    let after = try store.search(query: "", filter: .all, limit: 10)
    try assertTrue(after.contains { $0.text == "今天" })
    try assertFalse(after.contains { $0.text == "十日前" }, "入库时自动清理过期内容")

    // 条数策略
    let (store2, p2) = try makeStore()
    defer { cleanupTemp(p2) }
    let settings2 = Settings(defaults: freshDefaults())
    let history2 = HistoryManager(store: store2, settings: settings2)
    settings2.retentionDays = 0
    settings2.retentionCount = 2
    _ = history2.consider(PasteboardSnapshot(text: "c1", imageData: nil), sourceApp: nil, sourceBundle: nil)
    _ = history2.consider(PasteboardSnapshot(text: "c2", imageData: nil), sourceApp: nil, sourceBundle: nil)
    _ = history2.consider(PasteboardSnapshot(text: "c3", imageData: nil), sourceApp: nil, sourceBundle: nil)
    let latest = try store2.search(query: "", filter: .all, limit: 10)
    try assertEqual(latest.map { $0.text }, ["c3", "c2"], "超过条数上限自动裁剪")
}

func suiteLinkFnv() throws {
    try assertTrue(isLinkString("https://example.com/path?q=1"))
    try assertTrue(isLinkString("http://a.b"))
    try assertFalse(isLinkString("hello world"))
    try assertFalse(isLinkString("https://"))
    try assertFalse(isLinkString("ftp://a.com"))
    try assertFalse(isLinkString(""))
    try assertEqual(fnv1a64(Data([1, 2, 3])), fnv1a64(Data([1, 2, 3])))
    try assertTrue(fnv1a64(Data([1, 2, 3])) != fnv1a64(Data([1, 2, 4])))
    let c = compareVersions("1.2.3", "1.2.10")
    try assertEqual(c, -1, "版本比较")
    try assertEqual(compareVersions("2.0", "1.9.9"), 1)
    try assertEqual(compareVersions("1.0", "1.0"), 0)
}

func suiteSettingsRoundtrip() throws {
    let name = "clip.tests.settings.\(UUID().uuidString)"
    let d1 = UserDefaults(suiteName: name)!
    let s1 = Settings(defaults: d1)
    try assertEqual(s1.retentionDays, 30, "默认 30 天")
    try assertEqual(s1.retentionCount, 0, "默认不限条数")
    try assertEqual(s1.hotkeyKeyCode, 9, "默认热键 V")
    try assertTrue(s1.hotkeyFlags == (NSEventModifierFlagsCommand | NSEventModifierFlagsShift), "默认 ⇧⌘")
    try assertEqual(s1.screenshotHotkeyKeyCode, 1, "默认截图热键 S")
    try assertTrue(s1.screenshotHotkeyFlags == (NSEventModifierFlagsShift | NSEventModifierFlagsOption), "默认截图热键 ⇧⌥")
    s1.retentionDays = 7
    s1.retentionCount = 50
    s1.hotkeyKeyCode = 15
    s1.hotkeyFlags = NSEventModifierFlagsCommand | NSEventModifierFlagsOption
    s1.screenshotHotkeyKeyCode = 17
    s1.screenshotHotkeyFlags = NSEventModifierFlagsCommand | NSEventModifierFlagsControl | NSEventModifierFlagsShift
    s1.pasteSimulate = false
    s1.paused = true
    s1.ignoreApps = ["com.a", "com.b"]
    s1.autoOCR = true
    s1.autoCheckUpdates = false
    s1.panelAppearance = 1

    let s2 = Settings(defaults: UserDefaults(suiteName: name)!)
    try assertEqual(s2.retentionDays, 7)
    try assertEqual(s2.retentionCount, 50)
    try assertEqual(s2.hotkeyKeyCode, 15)
    try assertEqual(s2.hotkeyFlags, NSEventModifierFlagsCommand | NSEventModifierFlagsOption)
    try assertEqual(s2.screenshotHotkeyKeyCode, 17, "截图热键 keyCode 持久化")
    try assertEqual(s2.screenshotHotkeyFlags,
                    NSEventModifierFlagsCommand | NSEventModifierFlagsControl | NSEventModifierFlagsShift,
                    "截图热键修饰键持久化")
    try assertEqual(s2.pasteSimulate, false)
    try assertEqual(s2.paused, true)
    try assertEqual(s2.ignoreApps, ["com.a", "com.b"])
    try assertEqual(s2.autoOCR, true)
    try assertEqual(s2.autoCheckUpdates, false)
    try assertEqual(s2.panelAppearance, 1, "面板外观持久化")
    try assertEqual(s2.isIgnored(bundle: "COM.A"), true, "忽略匹配大小写不敏感")
    try assertEqual(s2.isIgnored(bundle: "com.c"), false)

    // 清理二选一语义：两个维度并存时收敛为时间优先
    let d = UserDefaults(suiteName: name)!
    let s3 = Settings(defaults: d)
    s3.retentionDays = 7
    s3.retentionCount = 50
    s3.normalizeCleanup()
    try assertEqual(s3.retentionCount, 0, "并存时清空条数维度")
    try assertEqual(s3.retentionDays, 7, "保留时间维度")
    UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
}
