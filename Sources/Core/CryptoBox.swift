import CryptoKit
import Foundation

/// 落盘加密工具：为 SQLite 中的文本、OCR、图片、富文本等字段提供 AES-GCM 加解密。
/// 密钥保存在数据目录下的隐藏文件（0600），与数据库分离；历史明文数据保持可读（无前缀即明文）。
final class CryptoBox {
    private let key: SymmetricKey
    private static let stringPrefix = "enc1:"
    private static let dataMagic = Data([0x45, 0x4E, 0x43, 0x31]) // "ENC1"

    /// 从密钥文件加载密钥；不存在则生成 32 字节随机密钥并以 0600 权限写入
    init(keyFile: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: keyFile), data.count == 32 {
            key = SymmetricKey(data: data)
        } else {
            let raw = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            key = SymmetricKey(data: raw)
            try? raw.write(to: keyFile, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        }
    }

    /// 加密文本；空串直接返回空串
    func encryptString(_ value: String) -> String {
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return value }
        guard let sealed = try? AES.GCM.seal(data, using: key),
              let combined = sealed.combined else { return value }
        return Self.stringPrefix + combined.base64EncodedString()
    }

    /// 解密文本；旧数据（无加密前缀）原样返回
    func decryptString(_ value: String) -> String {
        guard value.hasPrefix(Self.stringPrefix),
              let combined = Data(base64Encoded: String(value.dropFirst(Self.stringPrefix.count))),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let data = try? AES.GCM.open(box, using: key),
              let text = String(data: data, encoding: .utf8) else { return value }
        return text
    }

    /// 加密二进制数据（图片/缩略图/富文本）
    func encryptData(_ value: Data?) -> Data? {
        guard let value = value, !value.isEmpty else { return nil }
        guard let sealed = try? AES.GCM.seal(value, using: key),
              let combined = sealed.combined else { return nil }
        return Self.dataMagic + combined
    }

    /// 解密二进制数据；旧数据（无魔数前缀）原样返回；带加密前缀但校验失败的损坏/被篡改数据返回 nil
    func decryptData(_ value: Data?) -> Data? {
        guard let value = value, !value.isEmpty else { return nil }
        guard value.starts(with: Self.dataMagic) else { return value }
        let combined = value.dropFirst(Self.dataMagic.count)
        guard let box = try? AES.GCM.SealedBox(combined: Data(combined)),
              let data = try? AES.GCM.open(box, using: key) else { return nil }
        return data
    }

    /// 内容指纹（用于去重）：对文本做 SHA-256，避免 content_hash 泄露原文
    static func contentDigest(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
