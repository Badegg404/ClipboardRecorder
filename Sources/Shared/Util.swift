import CryptoKit
import Foundation

/// SHA-256 hex（热更新 zip 校验用）
func sha256HexString(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// 数据目录安全加固：目录 0700、文件 600（剪贴板历史含敏感内容，必须仅当前用户可读）。
/// 每次启动执行，也会顺带修复历史版本遗留的宽松权限。
func secureDataDirectory(_ dir: URL) {
    let fm = FileManager.default
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
        let p = dir.appendingPathComponent(name).path
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
    }
}
