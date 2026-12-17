import Foundation

func suiteStoreCRUD() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let item = try store.add(sampleItem(kind: .text, text: "hello", createdAt: 1000))
    try assertEqual(try store.count(), 1, "插入后计数")

    let fetched = try store.fetch(id: item.id)
    try assertNotNil(fetched, "fetch")
    try assertEqual(fetched?.text, "hello")
    try assertEqual(fetched?.kind, .text)

    try store.updateName(id: item.id, name: "备忘")
    try assertEqual(try store.fetch(id: item.id)?.name, "备忘", "重命名")

    try store.updateText(id: item.id, newText: "world")
    try assertEqual(try store.fetch(id: item.id)?.text, "world", "编辑内容")

    try store.setOCR(id: item.id, text: "OCR内容")
    try assertEqual(try store.fetch(id: item.id)?.ocrText, "OCR内容", "写 OCR")

    try store.setPinned(id: item.id, pinned: true)
    try assertEqual(try store.fetch(id: item.id)?.pinned, true, "收藏")

    // 编辑成已有内容 → 唯一约束冲突抛错
    try _ = store.add(sampleItem(text: "dupe-goal", createdAt: 2000))
    var threw = false
    do { try store.updateText(id: item.id, newText: "dupe-goal") } catch { threw = true }
    try assertTrue(threw, "编辑到已有内容应报错")

    try store.delete(id: item.id)
    try assertEqual(try store.count(), 1, "删除后计数")

    try store.clearAll()
    try assertEqual(try store.count(), 0, "清空")
}

func suiteDedup() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    let first = try store.add(sampleItem(text: "相同内容", createdAt: 1000))
    let second = try store.add(sampleItem(text: "相同内容", createdAt: 2000))
    try assertEqual(try store.count(), 1, "相同文本只存一条")
    try assertEqual(first.id, second.id, "置顶复用原 id")
    try assertEqual(second.createdAt, 2000, "置顶后时间戳为最新")
    // 回归保护：去重必须真正更新数据库里原条目的 created_at，而不只是返回值的字段
    let afterDup = try store.search(query: "", filter: .all, limit: 10)
    try assertEqual(afterDup.first?.id, first.id, "去重后原条目在首位")
    try assertEqual(afterDup.first?.createdAt, 2000, "数据库中的时间已刷新")

    _ = try store.add(sampleItem(text: "另一条", createdAt: 3000))
    try assertEqual(try store.count(), 2, "不同内容新增")
    _ = try store.add(sampleItem(text: "相同内容", createdAt: 4000))
    let afterBump = try store.search(query: "", filter: .all, limit: 10)
    try assertEqual(afterBump.first?.text, "相同内容", "重复复制后重新置顶")
    try assertEqual(afterBump.first?.createdAt, 4000, "重复复制刷新时间")

    // 图片指纹去重
    let data = Data([1, 2, 3, 4])
    _ = try store.add(sampleItem(kind: .image, text: "", createdAt: 100, imageData: data))
    _ = try store.add(sampleItem(kind: .image, text: "", createdAt: 200, imageData: data))
    try assertEqual(try store.search(query: "", filter: .image, limit: 10).count, 1, "相同图片只存一条")
    _ = try store.add(sampleItem(kind: .image, text: "", createdAt: 300, imageData: Data([9, 9, 9])))
    try assertEqual(try store.search(query: "", filter: .image, limit: 10).count, 2, "不同图片分开存")
}

func suiteSearch() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    _ = try store.add(sampleItem(text: "Alpha Beta", createdAt: 1))
    _ = try store.add(sampleItem(text: "gamma-delta", createdAt: 2))
    _ = try store.add(sampleItem(text: "50% off 特惠", createdAt: 3))
    _ = try store.add(sampleItem(text: "abc_def", createdAt: 4))
    var img = sampleItem(kind: .image, text: "", createdAt: 5, imageData: Data([1]))
    img.id = "img-ocr"
    _ = try store.add(img)
    try store.setOCR(id: "img-ocr", text: "菜单上的激光雷达价格")
    var named = sampleItem(text: "原名", createdAt: 6)
    named.id = "named-1"
    _ = try store.add(named)
    try store.updateName(id: "named-1", name: "生日清单")

    try assertEqual(try store.search(query: "alpha", filter: .all, limit: 10).count, 1, "ASCII 大小写不敏感")
    try assertEqual(try store.search(query: "ALPHA", filter: .all, limit: 10).count, 1, "大写同样命中")
    try assertEqual(try store.search(query: "雷达", filter: .all, limit: 10).count, 1, "OCR 文本可搜索")
    try assertEqual(try store.search(query: "50%", filter: .all, limit: 10).count, 1, "% 通配符转义")
    try assertEqual(try store.search(query: "50%6", filter: .all, limit: 10).count, 0, "% 不误匹配")
    try assertEqual(try store.search(query: "abc_def", filter: .all, limit: 10).count, 1, "_ 精确匹配")
    try assertEqual(try store.search(query: "abc", filter: .all, limit: 10).count, 1)
    try assertEqual(try store.search(query: "生日清单", filter: .all, limit: 10).count, 1, "自定义名称可搜索")
    try assertEqual(try store.search(query: "不存在的关键字xyz", filter: .all, limit: 10).count, 0)

    let all = try store.search(query: "", filter: .all, limit: 10)
    try assertEqual(all.count, 6, "空查询返回全部")
    try assertTrue(all[0].createdAt == 6, "最新在前（排序）")
    try assertTrue(all[1].text == "原名" || all[1].text == "Alpha Beta" || all[1].createdAt == 5, "按时间倒序")
}

func suiteFilterSort() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    _ = try store.add(sampleItem(kind: .text, text: "text1", createdAt: 1))
    _ = try store.add(sampleItem(kind: .link, text: "https://a.com", createdAt: 2))
    _ = try store.add(sampleItem(kind: .image, text: "", createdAt: 3, imageData: Data([1])))
    try assertEqual(try store.search(query: "", filter: .text, limit: 10).count, 1, "文本过滤")
    try assertEqual(try store.search(query: "", filter: .link, limit: 10).count, 1, "链接过滤")
    try assertEqual(try store.search(query: "", filter: .image, limit: 10).count, 1, "图片过滤")
    try assertEqual(try store.search(query: "", filter: .all, limit: 10).count, 3, "全部")
    let recent = try store.search(query: "", filter: .all, limit: 10)
    try assertEqual(recent.map { $0.kind }, [.image, .link, .text], "createdAt 倒序")

    var pinned = sampleItem(text: "pinned-1", createdAt: 10)
    pinned.id = "pin-id"
    _ = try store.add(pinned)
    try store.setPinned(id: "pin-id", pinned: true)
    let pinnedList = try store.search(query: "", filter: .pinned, limit: 10)
    try assertEqual(pinnedList.count, 1, "收藏过滤")
    try assertEqual(pinnedList.first?.text, "pinned-1")
}

func suitePinnedStats() throws {
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    _ = try store.add(sampleItem(kind: .text, text: "a", createdAt: 1, sourceApp: "AppA"))
    _ = try store.add(sampleItem(kind: .link, text: "https://b.com", createdAt: 2, sourceApp: "AppB"))
    _ = try store.add(sampleItem(kind: .text, text: "c", createdAt: 3, sourceApp: "AppA"))
    _ = try store.add(sampleItem(kind: .image, text: "", createdAt: 4, imageData: Data([1]), sourceApp: "AppC"))
    let stats = try store.stats()
    try assertEqual(stats.total, 4)
    try assertEqual(stats.texts, 2)
    try assertEqual(stats.links, 1)
    try assertEqual(stats.images, 1)
    try assertEqual(stats.pinnedCount, 0)
    try assertTrue(stats.topSources.first?.name == "AppA" && stats.topSources.first?.count == 2, "来源 Top 统计")
}

func suiteRetention() throws {
    let now = Date().timeIntervalSince1970

    // 时间清理
    let (store, p) = try makeStore()
    defer { cleanupTemp(p) }
    _ = try store.add(sampleItem(text: "旧文本", createdAt: now - 10 * 86400))
    _ = try store.add(sampleItem(text: "新文本", createdAt: now - 3600))
    var oldPinned = sampleItem(text: "旧收藏", createdAt: now - 20 * 86400)
    oldPinned.id = "old-pin"
    _ = try store.add(oldPinned)
    try store.setPinned(id: "old-pin", pinned: true)
    let removed = try store.purge(olderThanDays: 7)
    try assertEqual(removed, 1, "只删一条旧的非收藏")
    let after = try store.search(query: "", filter: .all, limit: 10)
    try assertTrue(after.contains { $0.pinned && $0.text == "旧收藏" }, "收藏不受时间清理影响")
    try assertFalse(after.contains { $0.text == "旧文本" }, "旧的非收藏被清掉")

    // 条数清理（保留最新 N 条）
    let (store2, p2) = try makeStore()
    defer { cleanupTemp(p2) }
    for i in 0..<4 { _ = try store2.add(sampleItem(text: "item\(i)", createdAt: Double(i))) }
    let trimmed = try store2.trim(keepingLatest: 2)
    try assertEqual(trimmed, 2, "删除最旧 2 条")
    let remaining = try store2.search(query: "", filter: .all, limit: 10)
    try assertEqual(remaining.map { $0.text }, ["item3", "item2"], "保留最新两条")

    // 收藏不受条数清理影响
    let (store3, p3) = try makeStore()
    defer { cleanupTemp(p3) }
    for i in 0..<3 { _ = try store3.add(sampleItem(text: "x\(i)", createdAt: Double(i))) }
    var keep = sampleItem(text: "keepme", createdAt: 100)
    keep.id = "keep-pin"
    _ = try store3.add(keep)
    try store3.setPinned(id: "keep-pin", pinned: true)
    let removed2 = try store3.trim(keepingLatest: 2)
    try assertEqual(removed2, 1, "3 条非收藏中删 1 条最旧")
    let after3 = try store3.search(query: "", filter: .all, limit: 10)
    try assertTrue(after3.contains { $0.text == "keepme" }, "收藏保留")
    try assertEqual(after3.count, 3, "2 最新 + 1 收藏")
    try assertEqual(try store3.trim(keepingLatest: 0), 0, "0 表示不限")
}
