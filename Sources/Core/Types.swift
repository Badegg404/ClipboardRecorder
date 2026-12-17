import Foundation

/// 剪贴板条目类型
enum ItemKind: Int, Codable, Equatable, CaseIterable {
    case text = 0, link = 1, image = 2, file = 3

    var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        }
    }
}

/// 一条剪贴板历史
struct ClipboardItem: Identifiable, Equatable {
    var id: String
    var kind: ItemKind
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
    /// 自定义分组（Pinboard）名称，空串表示未分组
    var board: String = ""
    /// 富文本原始数据（RTF / HTML），用于还原带格式的粘贴
    var richData: Data? = nil
    var richType: String = ""
    /// 图片缩略图（列表展示用，避免首屏加载大图）
    var thumbnailData: Data? = nil

    /// 文件条目以换行分隔保存多个路径
    var filePaths: [String] {
        guard kind == .file else { return [] }
        return text.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// 展示标题：优先自定义名称，其次内容预览
    var displayName: String {
        if !name.isEmpty { return name }
        switch kind {
        case .text, .link: return text
        case .image:
            if !ocrText.isEmpty { return ocrText }
            if imageWidth > 0 && imageHeight > 0 { return "图片 \(imageWidth)×\(imageHeight)" }
            return "图片"
        case .file:
            let paths = filePaths
            let first = paths.first.map { ($0 as NSString).lastPathComponent } ?? "文件"
            return paths.count > 1 ? "\(first) 等 \(paths.count) 个文件" : first
        }
    }

    /// 详情区展示的完整正文（图片展示 OCR 文本）
    var detailText: String {
        if kind == .image { return ocrText }
        if kind == .file { return filePaths.joined(separator: "\n") }
        return text
    }
}

/// 剪贴板快照（与具体 pasteboard 解耦，便于测试）
struct PasteboardSnapshot {
    var text: String?
    var imageData: Data?
    var imageWidth: Int = 0
    var imageHeight: Int = 0
    var fileURLs: [String] = []
    var richData: Data? = nil
    var richType: String = ""
    var thumbnailData: Data? = nil
    var isEmpty: Bool {
        (text?.isEmpty ?? true) && imageData == nil && fileURLs.isEmpty
    }
}

/// 面板过滤器
enum FilterKind: Int, Codable, CaseIterable {
    case all = 0, text = 1, link = 2, image = 3, pinned = 4, file = 5
    var label: String {
        switch self {
        case .all: return "全部"
        case .text: return "文本"
        case .link: return "链接"
        case .image: return "图片"
        case .pinned: return "收藏"
        case .file: return "文件"
        }
    }
    /// 与该过滤器对应的条目类型（全部/收藏不限定类型，返回 nil）
    var matchingKind: ItemKind? {
        switch self {
        case .text: return .text
        case .link: return .link
        case .image: return .image
        case .file: return .file
        case .all, .pinned: return nil
        }
    }
}

/// 统计信息
struct StoreStats {
    var total: Int = 0
    var texts: Int = 0
    var links: Int = 0
    var images: Int = 0
    var files: Int = 0
    var pinnedCount: Int = 0
    var topSources: [(name: String, count: Int)] = []
    var last7Days: [(day: String, count: Int)] = []
}

/// 高置信敏感内容检测（供「敏感内容保护」开关使用）：
/// 命中私钥块 / AWS 密钥 / 银行卡号 / 美国 SSN 时返回 true，调用方跳过记录
func isSensitiveText(_ s: String) -> Bool {
    let lower = s.lowercased()
    // PEM 私钥块（含换行变体）
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if lower.contains("begin rsa private key")
        || lower.contains("begin private key")
        || lower.contains("begin openssh private key")
        || lower.contains("begin ec private key")
        || lower.contains("begin dsa private key")
        || lower.contains("begin openpgp private key block") {
        return true
    }
    // AWS 访问密钥：AKIA + 16 位大写字母数字
    let awsPattern = "AKIA[0-9A-Z]{16}"
    if s.range(of: awsPattern, options: .regularExpression) != nil { return true }
    // 常见令牌前缀（GitHub / Stripe / Slack / OpenAI / Google API 等）
    if lower.contains("ghp_") || lower.contains("gho_") || lower.contains("ghu_")
        || lower.contains("ghs_") || lower.contains("github_pat_") { return true }
    if lower.contains("sk_live_") || lower.contains("sk_test_") || lower.contains("rk_live_") { return true }
    if lower.contains("xoxb-") || lower.contains("xoxp-") || lower.contains("xoxa-")
        || lower.contains("xoxr-") || lower.contains("xoxs-") { return true }
    if lower.range(of: "(^|[^a-z0-9])sk-[a-z0-9_-]{20,}", options: .regularExpression) != nil { return true }
    if s.range(of: "AIza[0-9A-Za-z_-]{30,}", options: .regularExpression) != nil { return true }
    // JWT：三段 Base64Url，以 eyJ 开头
    if s.range(of: "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}", options: .regularExpression) != nil {
        return true
    }
    // 银行卡号：连续「数字/空格/连字符」段中，纯数字位数 13–19 即视为敏感
    let segments = trimmed.split { !($0.isNumber || $0 == " " || $0 == "-") }
    for seg in segments {
        let digits = seg.filter { $0.isNumber }
        if digits.count >= 13 && digits.count <= 19 { return true }
    }
    // 美国 SSN：XXX-XX-XXXX（子串扫描，不锚定整串）
    if trimmed.range(of: "[0-9]{3}-[0-9]{2}-[0-9]{4}", options: .regularExpression) != nil { return true }
    return false
}

/// 判断字符串是 http(s) 链接
func isLinkString(_ s: String) -> Bool {
    guard let u = URL(string: s), let scheme = u.scheme?.lowercased(),
          scheme == "http" || scheme == "https", u.host != nil else { return false }
    return !s.contains(" ")
}

/// 版本比较：a < b 返回 -1，相等 0，a > b 返回 1；优先比较数字段，忽略非数字后缀
func compareVersions(_ a: String, _ b: String) -> Int {
    let pa = a.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
    let n = max(pa.count, pb.count)
    for i in 0..<n {
        let x = i < pa.count ? pa[i] : 0
        let y = i < pb.count ? pb[i] : 0
        if x != y { return x < y ? -1 : 1 }
    }
    return 0
}

/// FNV-1a 64：图片内容指纹（用于去重）
func fnv1a64(_ data: Data) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in data {
        h ^= UInt64(b)
        h &*= 0x100000001b3
    }
    return h
}
