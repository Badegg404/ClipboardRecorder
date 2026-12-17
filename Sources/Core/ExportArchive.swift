import Foundation

/// 可迁移的条目结构（JSON 导出/导入用，明文格式，由用户主动触发）
struct ArchivedItem: Codable {
    var kind: Int
    var text: String
    var ocrText: String
    var imageData: Data?
    var imageWidth: Int
    var imageHeight: Int
    var name: String
    var sourceApp: String
    var sourceBundle: String
    var createdAt: Double
    var pinned: Bool
    var board: String?
    var richData: Data?
    var richType: String?
    var thumbnailData: Data?
}

struct HistoryArchive: Codable {
    var version: Int
    var exportedAt: Double
    var items: [ArchivedItem]
}

enum HistoryArchiveCodec {
    static func encode(_ items: [ClipboardItem]) throws -> Data {
        let archived = items.map { item in
            ArchivedItem(kind: item.kind.rawValue, text: item.text, ocrText: item.ocrText,
                         imageData: item.imageData, imageWidth: item.imageWidth, imageHeight: item.imageHeight,
                         name: item.name, sourceApp: item.sourceApp, sourceBundle: item.sourceBundle,
                         createdAt: item.createdAt, pinned: item.pinned,
                         board: item.board.isEmpty ? nil : item.board,
                         richData: item.richData, richType: item.richType.isEmpty ? nil : item.richType,
                         thumbnailData: item.thumbnailData)
        }
        let archive = HistoryArchive(version: 1, exportedAt: Date().timeIntervalSince1970, items: archived)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    static func decode(_ data: Data) throws -> [ClipboardItem] {
        let archive = try JSONDecoder().decode(HistoryArchive.self, from: data)
        return archive.items.compactMap { a in
            guard let kind = ItemKind(rawValue: a.kind) else { return nil }
            return ClipboardItem(id: UUID().uuidString, kind: kind, text: a.text, ocrText: a.ocrText,
                                 imageData: a.imageData, imageWidth: a.imageWidth, imageHeight: a.imageHeight,
                                 name: a.name, sourceApp: a.sourceApp, sourceBundle: a.sourceBundle,
                                 createdAt: a.createdAt, pinned: a.pinned, board: a.board ?? "",
                                 richData: a.richData, richType: a.richType ?? "",
                                 thumbnailData: a.thumbnailData)
        }
    }
}
