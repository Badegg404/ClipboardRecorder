import Foundation
import SQLite3

enum StoreError: Error {
    case openFailed
    case execFailed(String)
    case notFound
}

/// SQLite 存储：历史条目 CRUD、去重、搜索、过滤、排序、按时间清理、按条数清理、统计
/// content_hash 唯一约束实现全局去重；add() 遇到重复时置顶并刷新时间戳
final class Store {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "clipboard.store")

    static func contentHash(kind: ItemKind, text: String, imageData: Data?) -> String {
        switch kind {
        case .text, .link: return text
        case .image: return "img:" + String(fnv1a64(imageData ?? Data()), radix: 16)
        }
    }

    init(path: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let h = handle else {
            throw StoreError.openFailed
        }
        db = h
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        // 多进程/多实例写等待：SQLITE_BUSY 时最多等 3s 而不是立即报错
        try exec("PRAGMA busy_timeout = 3000;")
        // 注意：exec() 每调用只执行第一条语句，建表/索引必须逐条执行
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

    /// 版本化迁移：以 PRAGMA user_version 记录 schema 版本，未来改表结构在此按序追加
    private func runMigrations() throws {
        var version = currentSchemaVersion()
        if version < 1 {
            // v1 = 初始表结构（上方 CREATE 已覆盖），标记版本即可
            try exec("PRAGMA user_version = 1;")
            version = 1
        }
        if version < 2 {
            // v2：FTS5 全文搜索（trigram tokenizer，大小写不敏感，≥3 字符子串匹配）
            try exec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                text, ocr_text, name, tokenize='trigram case_sensitive 0'
            );
            """)
            try createFtsTriggers()
            try executFtsRebuild()
            try exec("PRAGMA user_version = 2;")
            version = 2
        }
        if version < 3 {
            // v3：补偿早期版本 exec() 多语句缺陷——只创建了 INSERT 触发器、UPDATE/DELETE 触发器与
            // 索引缺失；全量重建触发器并回填，保证任何历史库状态收敛到一致
            try createFtsTriggers()
            try executFtsRebuild()
            try exec("PRAGMA user_version = 3;")
            version = 3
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

    /// 创建 FTS 增量同步触发器（每条单独 exec，避免多语句只执行第一条）
    private func createFtsTriggers() throws {
        try exec("""
        CREATE TRIGGER IF NOT EXISTS items_fts_ai AFTER INSERT ON items BEGIN
            INSERT INTO items_fts(rowid, text, ocr_text, name)
            VALUES (new.rowid, new.text, new.ocr_text, new.name);
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS items_fts_ad AFTER DELETE ON items BEGIN
            DELETE FROM items_fts WHERE rowid = old.rowid;
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS items_fts_au AFTER UPDATE OF text, ocr_text, name ON items BEGIN
            DELETE FROM items_fts WHERE rowid = old.rowid;
            INSERT INTO items_fts(rowid, text, ocr_text, name)
            VALUES (new.rowid, new.text, new.ocr_text, new.name);
        END;
        """)
    }

    /// 全量重建 FTS 索引（清空后从 items 回填；UPDATE/DELETE 触发器未就绪的库也必须收敛）
    private func executFtsRebuild() throws {
        try exec("DELETE FROM items_fts;")
        try exec("INSERT INTO items_fts(rowid, text, ocr_text, name) SELECT rowid, text, ocr_text, name FROM items;")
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
            do {
                try insert(item, hash: hash)
                return item
            } catch {
                // 唯一约束 → 已有相同内容，置顶刷新时间
                if let existing = try fetchByHash(hash) {
                    let bumped = ClipboardItem(id: existing.id, kind: existing.kind, text: existing.text,
                                               ocrText: existing.ocrText, imageData: existing.imageData,
                                               imageWidth: existing.imageWidth, imageHeight: existing.imageHeight,
                                               name: existing.name, sourceApp: existing.sourceApp,
                                               sourceBundle: existing.sourceBundle, createdAt: item.createdAt,
                                               pinned: existing.pinned)
                    try exec("UPDATE items SET created_at = ?1 WHERE id = ?2", [.double(item.createdAt), .text(item.id)])
                    return bumped
                }
                throw error
            }
        }
    }

    private func insert(_ item: ClipboardItem, hash: String) throws {
        try exec("""
        INSERT INTO items(id, kind, content_hash, text, ocr_text, image_data, image_width, image_height,
                          name, source_app, source_bundle, created_at, pinned)
        VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13)
        """, [.text(item.id), .int(Int64(item.kind.rawValue)), .text(hash), .text(item.text),
              .text(item.ocrText), .blob(item.imageData), .int(Int64(item.imageWidth)),
              .int(Int64(item.imageHeight)), .text(item.name), .text(item.sourceApp),
              .text(item.sourceBundle), .double(item.createdAt), .int(item.pinned ? 1 : 0)])
    }

    // MARK: - 查询

    func fetch(id: String) throws -> ClipboardItem? {
        try queue.sync { try fetchUnsynced(id: id) }
    }

    /// 无锁版（须在 queue.sync 内调用）
    private func fetchUnsynced(id: String) throws -> ClipboardItem? {
        try queryRows("SELECT * FROM items WHERE id = ?1 LIMIT 1", [.text(id)], row: itemFromRow).first
    }

    private func fetchByHash(_ hash: String) throws -> ClipboardItem? {
        try queryRows("SELECT * FROM items WHERE content_hash = ?1 LIMIT 1", [.text(hash)], row: itemFromRow).first
    }

    /// 搜索 + 类型过滤；query 为空则返回最近记录。名称/正文/OCR 文本都参与匹配
    func search(query: String, filter: FilterKind, limit: Int = 300) throws -> [ClipboardItem] {
        try queue.sync {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var sql = "SELECT * FROM items WHERE 1=1"
            var binds: [BindValue] = []
            if !q.isEmpty {
                // ≥3 字符走 FTS5（trigram 子串匹配、大小写不敏感、索引加速）；
                // 1-2 字符 trigram 无法索引（最小 3 字符），回退 LIKE（保留通配符转义语义）
                if q.count >= 3 {
                    sql += " AND rowid IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?1)"
                    binds.append(.text(Self.escapeFtsQuery(q)))
                } else {
                    let escaped = escapeLike(q)
                    sql += " AND (text LIKE ?1 ESCAPE '!' OR ocr_text LIKE ?1 ESCAPE '!' OR name LIKE ?1 ESCAPE '!')"
                    binds.append(.text("%" + escaped + "%"))
                }
            }
            switch filter {
            case .all: break
            case .text, .link, .image:
                sql += " AND kind = ?\(binds.count + 1)"
                binds.append(.int(Int64(filter.rawValue - 1)))
            case .pinned:
                sql += " AND pinned = 1"
            }
            sql += " ORDER BY created_at DESC, rowid DESC LIMIT \(max(1, limit))"
            return try queryRows(sql, binds, row: itemFromRow)
        }
    }

    /// 最近条目（测试/去重置顶用）
    func recent(limit: Int = 50) throws -> [ClipboardItem] {
        try search(query: "", filter: .all, limit: limit)
    }

    func count() throws -> Int {
        try queue.sync {
            try queryRows("SELECT COUNT(*) FROM items", [], row: { Int(sqlite3_column_int64($0, 0)) }).first ?? 0
        }
    }

    // MARK: - 更新

    func updateName(id: String, name: String) throws {
        try update("UPDATE items SET name = ?1 WHERE id = ?2", [.text(name), .text(id)])
    }

    /// 编辑文本内容（重算去重指纹；与已有内容冲突则抛错）
    func updateText(id: String, newText: String) throws {
        try queue.sync {
            guard let item = try fetchUnsynced(id: id) else { throw StoreError.notFound }
            let hash = Self.contentHash(kind: item.kind, text: newText, imageData: item.imageData)
            do {
                try exec("UPDATE items SET text = ?1, content_hash = ?2 WHERE id = ?3",
                         [.text(newText), .text(hash), .text(id)])
            } catch {
                if try fetchByHash(hash) != nil { throw StoreError.execFailed("已有相同内容") }
                throw error
            }
        }
    }

    func setOCR(id: String, text: String) throws {
        try update("UPDATE items SET ocr_text = ?1 WHERE id = ?2", [.text(text), .text(id)])
    }

    func setPinned(id: String, pinned: Bool) throws {
        try update("UPDATE items SET pinned = ?1 WHERE id = ?2", [.int(pinned ? 1 : 0), .text(id)])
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
            try exec("DELETE FROM items_fts")   // 幂等：DELETE 触发器也会清，双保险
            try exec("VACUUM")
        }
    }

    // MARK: - 统计

    func stats() throws -> StoreStats {
        try queue.sync {
            var s = StoreStats()
            if let row = try queryRows("""
                SELECT COUNT(*), COALESCE(SUM(kind=0),0), COALESCE(SUM(kind=1),0),
                       COALESCE(SUM(kind=2),0), COALESCE(SUM(pinned),0) FROM items
                """, [], row: { (r: OpaquePointer) -> [Int64] in
                    (0..<5).map { sqlite3_column_int64(r, Int32($0)) }
                }).first {
                s.total = Int(row[0]); s.texts = Int(row[1]); s.links = Int(row[2])
                s.images = Int(row[3]); s.pinnedCount = Int(row[4])
            }
            s.topSources = try queryRows("""
                SELECT source_app, COUNT(*) FROM items WHERE source_app != ''
                GROUP BY source_app ORDER BY COUNT(*) DESC, source_app LIMIT 10
                """, [], row: { (r: OpaquePointer) -> (String, Int) in
                    (sqliteText(r, 0), Int(sqlite3_column_int64(r, 1)))
                })
            s.last7Days = try queryRows("""
                SELECT date(created_at, 'unixepoch', 'localtime'), COUNT(*) FROM items
                GROUP BY date(created_at, 'unixepoch', 'localtime')
                ORDER BY date(created_at, 'unixepoch', 'localtime') DESC LIMIT 7
                """, [], row: { (r: OpaquePointer) -> (String, Int) in
                    (sqliteText(r, 0), Int(sqlite3_column_int64(r, 1)))
                }).reversed()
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
        while rc == SQLITE_ROW { rc = sqlite3_step(s) }  // PRAGMA 等会返回行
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
        let data: Data?
        if let ptr = sqlite3_column_blob(r, 5) {
            let n = Int(sqlite3_column_bytes(r, 5))
            data = Data(bytes: ptr, count: n)
        } else {
            data = nil
        }
        return ClipboardItem(
            id: sqliteText(r, 0),
            kind: ItemKind(rawValue: Int(sqlite3_column_int64(r, 1))) ?? .text,
            text: sqliteText(r, 3),
            ocrText: sqliteText(r, 4),
            imageData: data,
            imageWidth: Int(sqlite3_column_int64(r, 6)),
            imageHeight: Int(sqlite3_column_int64(r, 7)),
            name: sqliteText(r, 8),
            sourceApp: sqliteText(r, 9),
            sourceBundle: sqliteText(r, 10),
            createdAt: sqlite3_column_double(r, 11),
            pinned: sqlite3_column_int64(r, 12) != 0
        )
    }

    private func sqliteText(_ r: OpaquePointer, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(r, i) else { return "" }
        return String(cString: c)
    }

    /// LIKE 模式转义（! 为转义符，避免 % _ 被当作通配符）
    private func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "!", with: "!!")
         .replacingOccurrences(of: "%", with: "!%")
         .replacingOccurrences(of: "_", with: "!_")
    }

    /// FTS5 MATCH 查询串转义：双引号包裹为一个字符串字面量，内部双引号双写；
    /// trigram tokenizer 对查询做连续 3 字符子串匹配（大小写不敏感，由建表参数决定）
    private static func escapeFtsQuery(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
