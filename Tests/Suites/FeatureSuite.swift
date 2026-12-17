import Foundation

/// 回归：几天前复制过的内容再次复制，必须重新置顶出现在最新列表最前面
func suiteRecopyAfterDays() throws {
    let now = Date().timeIntervalSince1970
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let oldTime = now - 3 * 86400
    var oldItem = sampleItem(kind: .text, text: "几天前的内容", createdAt: oldTime)
    oldItem.id = "old-copy"
    let first = try store.add(oldItem)
    _ = try store.add(sampleItem(kind: .text, text: "更新的内容", createdAt: now - 3600))
    try assertEqual(try store.search(query: "", filter: .all, limit: 10).first?.text, "更新的内容", "初始最新为另一条")

    // 三天后（现在）再次复制同一内容
    let again = try store.add(sampleItem(kind: .text, text: "几天前的内容", createdAt: now))
    try assertEqual(again.id, first.id, "复用原条目 id")
    let list = try store.list(query: "", filter: .all, limit: 10)
    try assertEqual(list.first?.id, first.id, "再次复制后回到列表最前")
    try assertEqual(list.first?.text, "几天前的内容")
    try assertTrue((list.first?.createdAt ?? 0) > now - 1, "时间戳更新为当前时间")
    try assertEqual(try store.count(), 2, "不会产生重复条目")
}

/// 落盘加密：数据库文件里不应出现明文文本，解密后仍可读与搜索
func suiteEncryptionAtRest() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let secret = "超级机密文本-EncryptMe-9527"
    _ = try store.add(sampleItem(kind: .text, text: secret, createdAt: 100))
    _ = try store.add(sampleItem(kind: .text, text: "普通内容", createdAt: 200))

    var raw = Data()
    for suffix in ["", "-wal", "-shm"] {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: p + suffix)) { raw.append(d) }
    }
    let rawText = String(decoding: raw, as: UTF8.self)
    try assertFalse(rawText.contains(secret), "数据库文件中不应出现明文")
    try assertFalse(rawText.contains("普通内容"), "所有文本均应加密")

    let items = try store.search(query: secret, filter: .all, limit: 10)
    try assertEqual(items.count, 1, "密文入库后仍可搜索")
    try assertEqual(items.first?.text, secret, "读取时自动解密")
    let keyPath = (p as NSString).deletingLastPathComponent + "/.clip_key"
    try assertTrue(FileManager.default.fileExists(atPath: keyPath), "密钥文件应独立保存")
    let attrs = try FileManager.default.attributesOfItem(atPath: keyPath)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
    try assertEqual(perms, 0o600, "密钥文件权限 0600")
}

/// 分组、富文本字段、文件快照与导出/导入编解码
func suiteBoardsAndArchive() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    var a = sampleItem(kind: .text, text: "分组内容", createdAt: 100)
    a.id = "board-a"
    a.richData = Data([1, 2, 3])
    a.richType = "public.rtf"
    _ = try store.add(a)
    try store.setBoard(id: "board-a", board: "工作")
    _ = try store.add(sampleItem(kind: .text, text: "未分组内容", createdAt: 200))

    try assertEqual(try store.boards(), ["工作"], "分组列表")
    try assertEqual(try store.search(query: "", filter: .all, limit: 10, board: "工作").count, 1, "按分组过滤")
    let fetched = try store.fetch(id: "board-a")
    try assertEqual(fetched?.richType, "public.rtf", "富文本类型解密还原")
    try assertEqual(fetched?.richData, Data([1, 2, 3]), "富文本数据加密还原")

    // 文件快照构造
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)
    let fileSnap = PasteboardSnapshot(text: nil, imageData: nil, fileURLs: ["/tmp/a.txt", "/tmp/b.txt"])
    let fileItem = history.makeItem(from: fileSnap, sourceApp: "Finder", sourceBundle: "com.apple.finder")
    try assertEqual(fileItem?.kind, .file, "文件快照生成文件类型")
    try assertEqual(fileItem?.filePaths, ["/tmp/a.txt", "/tmp/b.txt"], "保留多个文件路径")

    // 导出 → 导入编解码
    let all = try store.allItems()
    let data = try HistoryArchiveCodec.encode(all)
    let decoded = try HistoryArchiveCodec.decode(data)
    try assertEqual(decoded.count, all.count, "导出导入条数一致")
    let workItem = decoded.first(where: { $0.board == "工作" })
    try assertNotNil(workItem, "分组随导出恢复")
    try assertEqual(workItem?.richData, Data([1, 2, 3]), "富文本随导出恢复")
}

/// 内测回归：分组搜索、编辑清富文本、去重升级富文本、按原样插入、暂停主动入库、键码映射、权限加固、篡改密文
func suiteInternalAuditRegressions() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }

    // 1. 分组名称可被搜索（与搜索框占位提示一致）
    var grouped = sampleItem(kind: .text, text: "正文不含分组词", createdAt: 100)
    grouped.id = "group-search-1"
    _ = try store.add(grouped)
    try store.setBoard(id: "group-search-1", board: "旅行清单")
    try assertEqual(try store.search(query: "旅行", filter: .all, limit: 10).count, 1, "按分组名搜索应命中")

    // 2. 编辑文本后应清除旧富文本格式，避免粘贴格式与正文不一致
    var richEdit = sampleItem(kind: .text, text: "旧正文", createdAt: 101)
    richEdit.id = "rich-edit"
    richEdit.richData = Data([1, 2, 3])
    richEdit.richType = "public.rtf"
    _ = try store.add(richEdit)
    try store.updateText(id: "rich-edit", newText: "新正文")
    let edited = try store.fetch(id: "rich-edit")
    try assertEqual(edited?.text, "新正文")
    try assertNil(edited?.richData, "编辑后旧富文本数据应清空")
    try assertEqual(edited?.richType, "", "编辑后旧富文本类型应清空")

    // 3. 同文本先普通后富文本再次复制：去重置顶并补齐富文本
    _ = try store.add(sampleItem(kind: .text, text: "同文本富文本", createdAt: 102))
    var richCopy = sampleItem(kind: .text, text: "同文本富文本", createdAt: 103)
    richCopy.richData = Data([9, 8, 7])
    richCopy.richType = "public.html"
    let bumped = try store.add(richCopy)
    try assertEqual(bumped.richData, Data([9, 8, 7]), "返回值应带上补齐的富文本")
    let bumpedDB = try store.fetch(id: bumped.id)
    try assertEqual(bumpedDB?.richData, Data([9, 8, 7]), "数据库中富文本应补齐")
    try assertEqual(bumpedDB?.richType, "public.html")
    try assertEqual(bumpedDB?.createdAt, 103, "时间戳仍应置顶")

    // 4. insertIfAbsent：原样保留 id/时间/收藏/分组/缩略图；重复内容跳过且不重排现有条目
    var archived = sampleItem(kind: .text, text: "归档条目", createdAt: 55)
    archived.id = "arch-1"
    archived.pinned = true
    archived.board = "归档"
    archived.thumbnailData = Data([5, 5])
    try assertTrue(try store.insertIfAbsent(archived), "首次插入成功")
    let archivedDB = try store.fetch(id: "arch-1")
    try assertEqual(archivedDB?.createdAt, 55, "保留原时间戳")
    try assertEqual(archivedDB?.pinned, true, "保留收藏")
    try assertEqual(archivedDB?.board, "归档", "保留分组")
    try assertEqual(archivedDB?.thumbnailData, Data([5, 5]), "保留缩略图")
    var duplicateArchive = sampleItem(kind: .text, text: "归档条目", createdAt: 999)
    duplicateArchive.id = "arch-2"
    try assertFalse(try store.insertIfAbsent(duplicateArchive), "重复内容应跳过")
    try assertEqual(try store.fetch(id: "arch-1")?.createdAt, 55, "重复导入不应把原条目时间改成归档时间")
    try assertNil(try store.fetch(id: "arch-2"), "重复内容不应插入新条目")

    // 5. 暂停时普通捕获不入库，主动截图（bypassPause）入库
    let settings = Settings(defaults: freshDefaults())
    let history = HistoryManager(store: store, settings: settings)
    settings.paused = true
    let activeSnap = PasteboardSnapshot(text: "暂停期间主动截图", imageData: nil)
    try assertNil(history.consider(activeSnap, sourceApp: "截图", sourceBundle: "com.shot"), "暂停时普通捕获不入库")
    try assertNotNil(history.consider(activeSnap, sourceApp: "截图", sourceBundle: "com.shot", bypassPause: true),
                    "暂停时主动截图应允许入库")

    // 6. Mac 物理数字键码映射（⌘1-9 快捷粘贴）与默认热键显示
    try assertEqual(digitForKeyCode(18), 1)
    try assertEqual(digitForKeyCode(23), 5, "物理 5 键 keyCode 23")
    try assertEqual(digitForKeyCode(22), 6, "物理 6 键 keyCode 22")
    try assertEqual(digitForKeyCode(26), 7)
    try assertEqual(digitForKeyCode(28), 8)
    try assertEqual(digitForKeyCode(25), 9)
    try assertEqual(digitForKeyCode(29), 0)
    try assertNil(digitForKeyCode(9), "V 键不是数字")

    // 7. 数据目录权限递归修复：子目录 0700（不能误设 0600 导致不可访问）、文件 0600
    let base = NSTemporaryDirectory() + "clip-perm-" + UUID().uuidString
    let sub = base + "/backup"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: true)
    let file = sub + "/backup.db"
    FileManager.default.createFile(atPath: file, contents: Data([1]))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
    secureDataDirectory(URL(fileURLWithPath: base))
    let subPerm = (try FileManager.default.attributesOfItem(atPath: sub)[.posixPermissions] as? NSNumber)?.intValue ?? 0
    let filePerm = (try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue ?? 0
    try assertEqual(subPerm, 0o700, "子目录权限应为 0700")
    try assertEqual(filePerm, 0o600, "子文件权限应为 0600")
    try? FileManager.default.removeItem(atPath: base)

    // 8. 被篡改的密文应解密失败返回 nil，而不是把密文当明文返回
    let keyDir = NSTemporaryDirectory() + "clip-key-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: keyDir, withIntermediateDirectories: true)
    let box = CryptoBox(keyFile: URL(fileURLWithPath: keyDir + "/.key"))
    var enc = box.encryptData(Data([1, 2, 3, 4]))!
    enc[enc.count - 1] ^= 0xFF
    try assertNil(box.decryptData(enc), "篡改密文应返回 nil")
    try? FileManager.default.removeItem(atPath: keyDir)
}

/// 新增敏感模式检测
func suiteSensitivePatterns() throws {
    try assertTrue(isSensitiveText("Authorization: Bearer sk-proj-abcdefghijklmnopqrstuvwxyz012345"), "OpenAI 风格密钥")
    try assertTrue(isSensitiveText("token=github_pat_11AAABBBCCC_abcdefghijklmnop"), "GitHub fine-grained token")
    try assertTrue(isSensitiveText("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"), "JWT")
    try assertTrue(isSensitiveText("xoxb-1234567890-abcdefghij"), "Slack token")
    try assertFalse(isSensitiveText("普通的一行文字，没有敏感内容"), "普通文本不误判")
}
