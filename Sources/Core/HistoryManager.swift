import Foundation

/// 历史管理：决定一条剪贴板快照是否入库（暂停/忽略/内容检测），入库后执行清理策略
final class HistoryManager {
    let store: Store
    let settings: Settings

    init(store: Store, settings: Settings) {
        self.store = store
        self.settings = settings
    }

    /// 处理一条剪贴板快照。返回落库条目（去重置顶时返回置顶后的条目）；不入库返回 nil
    @discardableResult
    func consider(_ snap: PasteboardSnapshot, sourceApp: String?, sourceBundle: String?) -> ClipboardItem? {
        if settings.paused { return nil }
        if let bundle = sourceBundle, settings.isIgnored(bundle: bundle) { return nil }
        // 敏感内容保护：命中私钥/密钥/卡号等模式时跳过记录
        if settings.sensitiveSkip, let t = snap.text, isSensitiveText(t) { return nil }
        guard let item = makeItem(from: snap, sourceApp: sourceApp, sourceBundle: sourceBundle) else { return nil }

        guard let stored = try? store.add(item) else { return nil }
        // 双维度自动清理：时间 + 条数（互不冲突，可同时生效）
        if settings.retentionDays > 0 {
            _ = try? store.purge(olderThanDays: settings.retentionDays)
        }
        if settings.retentionCount > 0 {
            _ = try? store.trim(keepingLatest: settings.retentionCount)
        }
        return stored
    }

    /// 由快照构造条目（纯函数，便于测试）
    func makeItem(from snap: PasteboardSnapshot, sourceApp: String?, sourceBundle: String?) -> ClipboardItem? {
        let now = Date().timeIntervalSince1970
        if let t = snap.text, !t.isEmpty {
            return ClipboardItem(id: UUID().uuidString, kind: isLinkString(t) ? .link : .text,
                                 text: t, ocrText: "", imageData: nil, imageWidth: 0, imageHeight: 0,
                                 name: "", sourceApp: sourceApp ?? "", sourceBundle: sourceBundle ?? "",
                                 createdAt: now, pinned: false)
        }
        if let d = snap.imageData, !d.isEmpty {
            return ClipboardItem(id: UUID().uuidString, kind: .image, text: "", ocrText: "",
                                 imageData: d, imageWidth: snap.imageWidth, imageHeight: snap.imageHeight,
                                 name: "", sourceApp: sourceApp ?? "", sourceBundle: sourceBundle ?? "",
                                 createdAt: now, pinned: false)
        }
        return nil
    }

    /// 手动新建文本项（⌘N），不算剪贴板来源
    func addManualText(_ text: String) -> ClipboardItem? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let item = ClipboardItem(id: UUID().uuidString, kind: isLinkString(s) ? .link : .text,
                                 text: s, ocrText: "", imageData: nil, imageWidth: 0, imageHeight: 0,
                                 name: "", sourceApp: "手动创建", sourceBundle: "manual",
                                 createdAt: Date().timeIntervalSince1970, pinned: false)
        return try? store.add(item)
    }
}
