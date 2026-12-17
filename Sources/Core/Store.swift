import Foundation
import SQLite3

enum StoreError: Error, LocalizedError {
    case openFailed
    case execFailed(String)
    case notFound
    case duplicate

    var errorDescription: String? {
        switch self {
        case .openFailed: return "无法打开数据库"
        case .execFailed(let msg): return msg
        case .notFound: return "条目不存在"
        case .duplicate: return "已有相同内容"
        }
    }
}

/// SQLite 存储：历史条目 CRUD、去重、搜索、过滤、排序、清理、统计、分组与落盘加密。
/// content_hash 唯一约束实现全局去重；add() 遇到重复时刷新原条目的时间戳与来源并置顶。
/// 所有文本与二进制字段在落盘前经 CryptoBox AES-GCM 加密，搜索与统计在解密后的内存数据上完成。
final class Store {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "clipboard.store")
    private let crypto: CryptoBox

    /// 内容指纹：文本走 SHA-256（不落原文），图片走 FNV-1a 内容哈希
    static func contentHash(kind: ItemKind, text: String, imageData: Data?) -> String {
        switch kind {
        case .text, .link, .file: return "txt:" + CryptoBox.contentDigest(text)
        case .image: return "img:" + String(fnv1a64(imageData ?? Data()), radix: 16)
        }
    }

    init(path: String) throws {
        let keyURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            .appendingPathComponent(".clip_key")
        crypto = CryptoBox(keyFile: keyURL)
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let h = handle else {
            throw StoreError.openFailed
        }
        db = h
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try exec("PRAGMA busy_timeout = 3000;")
        try exec("""
        CREATE TABLE IF NOT EXISTS items(
            id TEXT PRIMARY KEY,
            kind INTEGER NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            text TEXT NOT NULL DEFAULT '',
            ocr_text TEXT NOT NULL DEFAULT '',
            image_data BLOB,
            image_width INTEGER NOT NULL DEFAULT 0,
            image_height INTEGER NOT NULL DEFAULT 0,
            name TEXT NOT NULL DEFAULT '',
            source_app TEXT NOT NULL DEFAULT '',
            source_bundle TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0
        );
        """)
        try exec("CREATE INDEX IF NOT EXISTS idx_items_created ON items(created_at DESC);")
        try exec("CREATE INDEX IF NOT EXISTS idx_items_kind ON items(kind);")
        try exec("CREATE INDEX IF NOT EXISTS idx_items_kind_created ON items(kind, created_at DESC);")
        try runMigrations()
    }

    /// 版本化迁移：以 PRAGMA user_version 记录 schema 版本
    private func runMigrations() throws {
        var version = currentSchemaVersion()
        if version < 1 { try exec("PRAGMA user_version = 1;"); version = 1 }
        if version < 2 {
            // 历史版本曾使用 FTS5；v4 起改为内存搜索，这里仅推进版本号保持升级链路连续
            try exec("PRAGMA user_version = 2;"); version = 2
        }
        if version < 3 {
            try exec("PRAGMA user_version = 3;"); version = 3
        }
        if version < 4 {
            // v4：新增分组/富文本/缩略图字段，放弃明文 FTS 触发器，并把历史明文数据加密回写
            for column in [
                "ALTER TABLE items ADD COLUMN board TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE items ADD COLUMN rich_data BLOB;",
                "ALTER TABLE items ADD COLUMN rich_type TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE items ADD COLUMN thumb_data BLOB;",
            ] {
                try? exec(column)
            }
            for trigger in ["items_fts_ai", "items_fts_ad", "items_fts_au"] {
                try? exec("DROP TRIGGER IF EXISTS \(trigger);")
            }
            try? exec("DROP TABLE IF EXISTS items_fts;")
            try encryptLegacyRows()
            try exec("PRAGMA user_version = 4;")
            version = 4
        }
    }

    private func currentSchemaVersion() -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        var v = 0
        if sqlite3_step(stmt) == SQLITE_ROW { v = Int(sqlite3_column_int64(stmt, 0)) }
        return v
    }

    /// 把旧版明文条目重写为加密字段 + 新式内容指纹。
    /// 逐条读取/更新（避免一次性把超大图片全部读入内存），并用事务包裹提升批量迁移速度。
    private func encryptLegacyRows() throws {
        let ids = try queryRows("SELECT id FROM items", [], row: { self.sqliteText($0, 0) })
        guard !ids.isEmpty else { return }
        try exec("BEGIN IMMEDIATE;")
        do {
            for id in ids {
                guard let item = try fetchUnsynced(id: id) else { continue }
                let hash = Self.contentHash(kind: item.kind, text: item.text, imageData: item.imageData)
                let values: [BindValue] = [
                    .text(hash), .text(crypto.encryptString(item.text)),
                    .text(crypto.encryptString(item.ocrText)),
                    .text(crypto.encryptString(item.name)),
                    .text(crypto.encryptString(item.sourceApp)),
                    .text(crypto.encryptString(item.sourceBundle)),
                    .text(crypto.encryptString(item.board)),
                    .blob(crypto.encryptData(item.imageData)),
                    .blob(crypto.encryptData(item.richData)),
                    .text(crypto.encryptString(item.richType)),
                    .blob(crypto.encryptData(item.thumbnailData)),
                    .text(item.id),
                ]
                do {
                    try exec("""
                    UPDATE items SET content_hash=?1, text=?2, ocr_text=?3, name=?4, source_app=?5,
                    source_bundle=?6, board=?7, image_data=?8, rich_data=?9, rich_type=?10, thumb_data=?11
                    WHERE id=?12
                    """, values)
                } catch {
                    // 极少数旧库若存在新指纹冲突（如旧版文本/链接同文不同 hash），保留原记录跳过加密，避免旧库无法打开
                    if sqlite3_errcode(db) != SQLITE_CONSTRAINT { throw error }
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    deinit {
        if let db = db { sqlite3_close(db) }
    }

    // MARK: - 写入

    /// 插入或去重置顶。返回最终落库的条目
    @discardableResult
    func add(_ item: ClipboardItem) throws -> ClipboardItem {
        try queue.sync {
            let hash = Self.contentHash(kind: item.kind, text: item.text, imageData: item.imageData)
            // 已存在相同内容：刷新原条目的时间戳与来源并置顶（保留收藏/OCR/名称/分组）
            if let existing = try fetchByHash(hash) {
                return try bump(existing, with: item)
            }
            do {
                try insert(item, hash: hash)
                return item
            } catch {
                if sqlite3_errcode(db) == SQLITE_CONSTRAINT, let existing = try fetchByHash(hash) {
                    return try bump(existing, with: item)
                }
                throw error
            }
        }
    }

    /// 重复复制时刷新原条目：时间戳置顶 + 更新最近来源；补齐原条目缺失的富文本/缩略图
    private func bump(_ existing: ClipboardItem, with incoming: ClipboardItem) throws -> ClipboardItem {
        let sourceApp = incoming.sourceApp.isEmpty ? existing.sourceApp : incoming.sourceApp
        let sourceBundle = incoming.sourceBundle.isEmpty ? existing.sourceBundle : incoming.sourceBundle
        let richData = existing.richData ?? incoming.richData
        let richType = existing.richData != nil ? existing.richType : incoming.richType
        let thumbnailData = existing.thumbnailData ?? incoming.thumbnailData
        try exec("""
        UPDATE items SET created_at = ?1, source_app = ?2, source_bundle = ?3,
        rich_data = ?4, rich_type = ?5, thumb_data = ?6 WHERE id = ?7
        """,
                 [.double(incoming.createdAt), .text(crypto.encryptString(sourceApp)),
                  .text(crypto.encryptString(sourceBundle)),
                  .blob(crypto.encryptData(richData)), .text(crypto.encryptString(richType)),
                  .blob(crypto.encryptData(thumbnailData)), .text(existing.id)])
        var bumped = existing
        bumped.createdAt = incoming.createdAt
        bumped.sourceApp = sourceApp
        bumped.sourceBundle = sourceBundle
        bumped.richData = richData
        bumped.richType = richType
        bumped.thumbnailData = thumbnailData
        return bumped
    }

    /// 按原样插入（导入备份 / 撤销删除用）：保留 id、时间戳与全部字段；若 id 或内容已存在则跳过，返回是否插入成功
    @discardableResult
    func insertIfAbsent(_ item: ClipboardItem) throws -> Bool {
        try queue.sync {
            if try fetchUnsynced(id: item.id) != nil { return false }
            let hash = Self.contentHash(kind: item.kind, text: item.text, imageData: item.imageData)
            if try fetchByHash(hash) != nil { return false }
            do {
                try insert(item, hash: hash)
                return true
            } catch {
                if sqlite3_errcode(db) == SQLITE_CONSTRAINT { return false }
                throw error
            }
        }
    }

    private func insert(_ item: ClipboardItem, hash: String) throws {
        try exec("""
        INSERT INTO items(id, kind, content_hash, text, ocr_text, image_data, image_width, image_height,
                          name, source_app, source_bundle, created_at, pinned, board, rich_data, rich_type, thumb_data)
        VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17)
        """, [.text(item.id), .int(Int64(item.kind.rawValue)), .text(hash),
              .text(crypto.encryptString(item.text)), .text(crypto.encryptString(item.ocrText)),
              .blob(crypto.encryptData(item.imageData)), .int(Int64(item.imageWidth)),
              .int(Int64(item.imageHeight)), .text(crypto.encryptString(item.name)),
              .text(crypto.encryptString(item.sourceApp)), .text(crypto.encryptString(item.sourceBundle)),
              .double(item.createdAt), .int(item.pinned ? 1 : 0), .text(crypto.encryptString(item.board)),
              .blob(crypto.encryptData(item.richData)), .text(crypto.encryptString(item.richType)),
              .blob(crypto.encryptData(item.thumbnailData))])
    }

    // MARK: - 查询

    func fetch(id: String) throws -> ClipboardItem? {
        try queue.sync { try fetchUnsynced(id: id) }
    }

    private func fetchUnsynced(id: String) throws -> ClipboardItem? {
        try queryRows("SELECT * FROM items WHERE id = ?1 LIMIT 1", [.text(id)], row: itemFromRow).first
    }

    private func fetchByHash(_ hash: String) throws -> ClipboardItem? {
        try queryRows("SELECT * FROM items WHERE content_hash = ?1 LIMIT 1", [.text(hash)], row: itemFromRow).first
    }

    /// 完整搜索（含图片/富文本数据），供测试与导出一致使用
    func search(query: String, filter: FilterKind, limit: Int = 300, board: String? = nil) throws -> [ClipboardItem] {
        try queue.sync {
            try searchUnsynced(query: query, filter: filter, limit: limit, board: board, includeBlobs: true)
        }
    }

    /// 列表查询：不加载 image_data / rich_data 大字段，只带缩略图，降低首屏内存与刷新耗时
    func list(query: String, filter: FilterKind, limit: Int = 300, board: String? = nil) throws -> [ClipboardItem] {
        try queue.sync {
            try searchUnsynced(query: query, filter: filter, limit: limit, board: board, includeBlobs: false)
        }
    }

    private func searchUnsynced(query: String, filter: FilterKind, limit: Int, board: String?,
                                includeBlobs: Bool) throws -> [ClipboardItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var sql: String
        if includeBlobs {
            sql = "SELECT * FROM items WHERE 1=1"
        } else {
            sql = """
            SELECT id, kind, '' AS content_hash, text, ocr_text, NULL AS image_data, image_width, image_height,
                   name, source_app, source_bundle, created_at, pinned, board, NULL AS rich_data, rich_type, thumb_data
            FROM items WHERE 1=1
            """
        }
        var binds: [BindValue] = []
        if let kind = filter.matchingKind {
            sql += " AND kind = ?\(binds.count + 1)"
            binds.append(.int(Int64(kind.rawValue)))
        } else if filter == .pinned {
            sql += " AND pinned = 1"
        }
        sql += " ORDER BY created_at DESC, rowid DESC"
        // 流式逐行解密：满足过滤条件凑够 limit 条就立即停止，避免旧实现先把整库所有行（含全部缩略图）
        // 解密出来再裁剪，历史条目多时每次刷新都要付出上百毫秒并卡住主线程。
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw StoreError.execFailed("\(sql) | prepare: " + String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        bind(s, binds)
        let cap = max(1, limit)
        let columnCount = Int(sqlite3_column_count(s))
        var result: [ClipboardItem] = []
        result.reserveCapacity(min(cap, 128))
        while result.count < cap {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW {
                // 先只解密用于过滤/展示的轻量文本字段；未命中的行不解密缩略图等二进制
                let id = sqliteText(s, 0)
                let kind = ItemKind(rawValue: Int(sqlite3_column_int64(s, 1))) ?? .text
                let text = crypto.decryptString(sqliteText(s, 3))
                let ocrText = crypto.decryptString(sqliteText(s, 4))
                let name = crypto.decryptString(sqliteText(s, 8))
                let sourceApp = crypto.decryptString(sqliteText(s, 9))
                let sourceBundle = crypto.decryptString(sqliteText(s, 10))
                let rowBoard = columnCount > 13 ? crypto.decryptString(sqliteText(s, 13)) : ""
                if let b = board, !b.isEmpty, rowBoard != b { continue }
                if !q.isEmpty {
                    let hit = text.localizedCaseInsensitiveContains(q)
                        || ocrText.localizedCaseInsensitiveContains(q)
                        || name.localizedCaseInsensitiveContains(q)
                        || sourceApp.localizedCaseInsensitiveContains(q)
                        || rowBoard.localizedCaseInsensitiveContains(q)
                    if !hit { continue }
                }
                let imageData = includeBlobs
                    ? blobColumn(s, 5).flatMap { crypto.decryptData($0) } : nil
                let richData = includeBlobs && columnCount > 14
                    ? blobColumn(s, 14).flatMap { crypto.decryptData($0) } : nil
                let richType = columnCount > 15 ? crypto.decryptString(sqliteText(s, 15)) : ""
                let thumbData = columnCount > 16
                    ? blobColumn(s, 16).flatMap { crypto.decryptData($0) } : nil
                result.append(ClipboardItem(
                    id: id, kind: kind, text: text, ocrText: ocrText,
                    imageData: imageData,
                    imageWidth: Int(sqlite3_column_int64(s, 6)),
                    imageHeight: Int(sqlite3_column_int64(s, 7)),
                    name: name, sourceApp: sourceApp, sourceBundle: sourceBundle,
                    createdAt: sqlite3_column_double(s, 11),
                    pinned: sqlite3_column_int64(s, 12) != 0,
                    board: rowBoard, richData: richData, richType: richType,
                    thumbnailData: thumbData))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw StoreError.execFailed("\(sql) | step: " + String(cString: sqlite3_errmsg(db)))
            }
        }
        return result
    }

    /// 最近条目（测试/去重置顶用）
    func recent(limit: Int = 50) throws -> [ClipboardItem] {
        try search(query: "", filter: .all, limit: limit)
    }

    /// 导出用：全部条目（含完整二进制数据）
    func allItems() throws -> [ClipboardItem] {
        try queue.sync {
            try queryRows("SELECT * FROM items ORDER BY created_at DESC, rowid DESC", [], row: itemFromRow)
        }
    }

    func count() throws -> Int {
        try queue.sync {
            try queryRows("SELECT COUNT(*) FROM items", [], row: { Int(sqlite3_column_int64($0, 0)) }).first ?? 0
        }
    }

    /// 所有已使用的自定义分组名（去重排序）
    func boards() throws -> [String] {
        try queue.sync {
            let rows = try queryRows("SELECT board FROM items", [], row: { self.crypto.decryptString(self.sqliteText($0, 0)) })
            return Array(Set(rows.filter { !$0.isEmpty })).sorted { $0.localizedCompare($1) == .orderedAscending }
        }
    }

    /// 尚未识别文字的图片 id（调用方逐条 fetch，避免一次性加载全部大图）
    func imageIDsMissingOCR() throws -> [String] {
        try queue.sync {
            try queryRows("SELECT id FROM items WHERE kind = ?1 AND ocr_text = ''",
                          [.int(Int64(ItemKind.image.rawValue))], row: { self.sqliteText($0, 0) })
        }
    }

    /// 缺少缩略图的图片 id（旧数据补全用，避免一次性加载全部大图）
    func imageIDsMissingThumbnail() throws -> [String] {
        try queue.sync {
            try queryRows("SELECT id FROM items WHERE kind = ?1 AND thumb_data IS NULL",
                          [.int(Int64(ItemKind.image.rawValue))], row: { self.sqliteText($0, 0) })
        }
    }

    // MARK: - 更新

    func updateName(id: String, name: String) throws {
        try update("UPDATE items SET name = ?1 WHERE id = ?2", [.text(crypto.encryptString(name)), .text(id)])
    }

    /// 编辑文本内容（重算类型与去重指纹；与已有内容冲突则抛 duplicate）
    func updateText(id: String, newText: String) throws {
        try queue.sync {
            guard let item = try fetchUnsynced(id: id) else { throw StoreError.notFound }
            let newKind: ItemKind = item.kind == .image ? .image : (item.kind == .file ? .file : (isLinkString(newText) ? .link : .text))
            let hash = Self.contentHash(kind: newKind, text: newText, imageData: item.imageData)
            do {
                // 手动编辑为纯文本后清除原富文本格式，避免粘贴时格式与正文不一致
                try exec("UPDATE items SET kind = ?1, text = ?2, content_hash = ?3, rich_data = NULL, rich_type = '' WHERE id = ?4",
                         [.int(Int64(newKind.rawValue)), .text(crypto.encryptString(newText)), .text(hash), .text(id)])
            } catch {
                if sqlite3_errcode(db) == SQLITE_CONSTRAINT { throw StoreError.duplicate }
                throw error
            }
        }
    }

    func setOCR(id: String, text: String) throws {
        try update("UPDATE items SET ocr_text = ?1 WHERE id = ?2", [.text(crypto.encryptString(text)), .text(id)])
    }

    func setPinned(id: String, pinned: Bool) throws {
        try update("UPDATE items SET pinned = ?1 WHERE id = ?2", [.int(pinned ? 1 : 0), .text(id)])
    }

    func setBoard(id: String, board: String) throws {
        try update("UPDATE items SET board = ?1 WHERE id = ?2", [.text(crypto.encryptString(board)), .text(id)])
    }

    func setThumbnail(id: String, data: Data?) throws {
        try update("UPDATE items SET thumb_data = ?1 WHERE id = ?2", [.blob(crypto.encryptData(data)), .text(id)])
    }

    func setRichData(id: String, data: Data, type: String) throws {
        try update("UPDATE items SET rich_data = ?1, rich_type = ?2 WHERE id = ?3",
                   [.blob(crypto.encryptData(data)), .text(crypto.encryptString(type)), .text(id)])
    }

    // MARK: - 删除 / 清理

    func delete(id: String) throws {
        try update("DELETE FROM items WHERE id = ?1", [.text(id)])
    }

    /// 按时间清理：删除距今超过 days 天的非收藏条目，返回删除条数
    @discardableResult
    func purge(olderThanDays days: Int) throws -> Int {
        try queue.sync {
            guard days > 0 else { return 0 }
            let threshold = Date().timeIntervalSince1970 - Double(days) * 86400
            try exec("DELETE FROM items WHERE pinned = 0 AND created_at < ?1", [.double(threshold)])
            return Int(sqlite3_changes(db))
        }
    }

    /// 按条数清理：保留最新的 keep 条非收藏，删除更旧的，返回删除条数
    @discardableResult
    func trim(keepingLatest keep: Int) throws -> Int {
        try queue.sync {
            guard keep > 0 else { return 0 }
            try exec("""
            DELETE FROM items WHERE pinned = 0 AND id NOT IN (
                SELECT id FROM items WHERE pinned = 0
                ORDER BY created_at DESC, rowid DESC LIMIT ?
            )
            """, [.int(Int64(keep))])
            return Int(sqlite3_changes(db))
        }
    }

    func clearAll() throws {
        try queue.sync {
            try exec("DELETE FROM items")
            try exec("VACUUM")
        }
    }

    // MARK: - 统计（内存聚合，兼容加密字段）

    func stats() throws -> StoreStats {
        try queue.sync {
            var s = StoreStats()
            // 只查询统计所需字段，不加载加密图片/富文本大字段，避免大库打开统计时内存峰值与卡顿
            let rows = try queryRows("SELECT kind, source_app, created_at, pinned FROM items", [], row: { r -> (ItemKind, String, Double, Bool) in
                (ItemKind(rawValue: Int(sqlite3_column_int64(r, 0))) ?? .text,
                 self.crypto.decryptString(self.sqliteText(r, 1)),
                 sqlite3_column_double(r, 2),
                 sqlite3_column_int64(r, 3) != 0)
            })
            s.total = rows.count
            var sourceCounts: [String: Int] = [:]
            var dayCounts: [String: Int] = [:]
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            for (kind, sourceApp, createdAt, pinned) in rows {
                switch kind {
                case .text: s.texts += 1
                case .link: s.links += 1
                case .image: s.images += 1
                case .file: s.files += 1
                }
                if pinned { s.pinnedCount += 1 }
                if !sourceApp.isEmpty { sourceCounts[sourceApp, default: 0] += 1 }
                let day = formatter.string(from: Date(timeIntervalSince1970: createdAt))
                dayCounts[day, default: 0] += 1
            }
            s.topSources = sourceCounts.map { (name: $0.key, count: $0.value) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
                .prefix(10).map { $0 }
            let recentDays = dayCounts.keys.sorted(by: >).prefix(7)
            s.last7Days = recentDays.reversed().map { (day: $0, count: dayCounts[$0] ?? 0) }
            return s
        }
    }

    // MARK: - SQLite 辅助

    private enum BindValue {
        case text(String)
        case int(Int64)
        case double(Double)
        case blob(Data?)
    }

    private func bind(_ stmt: OpaquePointer?, _ values: [BindValue]) {
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case .text(let s):
                sqlite3_bind_text(stmt, idx, s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .int(let n):
                sqlite3_bind_int64(stmt, idx, n)
            case .double(let d):
                sqlite3_bind_double(stmt, idx, d)
            case .blob(let d):
                if let d = d {
                    _ = d.withUnsafeBytes { buf in
                        sqlite3_bind_blob(stmt, idx, buf.baseAddress, Int32(d.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    }
                } else {
                    sqlite3_bind_null(stmt, idx)
                }
            }
        }
    }

    private func exec(_ sql: String, _ values: [BindValue] = []) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw StoreError.execFailed("\(sql) | prepare: " + String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        bind(s, values)
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW { rc = sqlite3_step(s) }
        if rc != SQLITE_DONE {
            throw StoreError.execFailed("\(sql) | step: " + String(cString: sqlite3_errmsg(db)))
        }
    }

    private func update(_ sql: String, _ values: [BindValue]) throws {
        try queue.sync { try exec(sql, values) }
    }

    private func queryRows<T>(_ sql: String, _ values: [BindValue], row: (OpaquePointer) throws -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw StoreError.execFailed("\(sql) | prepare: " + String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(s) }
        bind(s, values)
        var out: [T] = []
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW {
            out.append(try row(s))
            rc = sqlite3_step(s)
        }
        if rc != SQLITE_DONE {
            throw StoreError.execFailed("\(sql) | step: " + String(cString: sqlite3_errmsg(db)))
        }
        return out
    }

    private func itemFromRow(_ r: OpaquePointer) -> ClipboardItem {
        let columnCount = Int(sqlite3_column_count(r))
        let imageData = columnCount > 5 ? blobColumn(r, 5).flatMap { crypto.decryptData($0) } : nil
        let richData = columnCount > 14 ? blobColumn(r, 14).flatMap { crypto.decryptData($0) } : nil
        let thumbData = columnCount > 16 ? blobColumn(r, 16).flatMap { crypto.decryptData($0) } : nil
        return ClipboardItem(
            id: sqliteText(r, 0),
            kind: ItemKind(rawValue: Int(sqlite3_column_int64(r, 1))) ?? .text,
            text: crypto.decryptString(sqliteText(r, 3)),
            ocrText: crypto.decryptString(sqliteText(r, 4)),
            imageData: imageData,
            imageWidth: Int(sqlite3_column_int64(r, 6)),
            imageHeight: Int(sqlite3_column_int64(r, 7)),
            name: crypto.decryptString(sqliteText(r, 8)),
            sourceApp: crypto.decryptString(sqliteText(r, 9)),
            sourceBundle: crypto.decryptString(sqliteText(r, 10)),
            createdAt: sqlite3_column_double(r, 11),
            pinned: sqlite3_column_int64(r, 12) != 0,
            board: columnCount > 13 ? crypto.decryptString(sqliteText(r, 13)) : "",
            richData: richData,
            richType: columnCount > 15 ? crypto.decryptString(sqliteText(r, 15)) : "",
            thumbnailData: thumbData
        )
    }

    private func blobColumn(_ r: OpaquePointer, _ index: Int32) -> Data? {
        guard let ptr = sqlite3_column_blob(r, index) else { return nil }
        let n = Int(sqlite3_column_bytes(r, index))
        return Data(bytes: ptr, count: n)
    }

    private func sqliteText(_ r: OpaquePointer, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(r, i) else { return "" }
        return String(cString: c)
    }
}
