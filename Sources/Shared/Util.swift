import CryptoKit
import Foundation

/// SHA-256 hex（热更新 zip 校验用）
func sha256HexString(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// 数据目录安全加固：目录 0700、文件 600（剪贴板历史含敏感内容，必须仅当前用户可读）。
/// 每次启动递归执行，也会顺带修复历史版本遗留的宽松权限及子目录权限误设为 600 的问题。
func secureDataDirectory(_ dir: URL) {
    let fm = FileManager.default
    func secure(_ url: URL) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        let mode: Int = isDir.boolValue ? 0o700 : 0o600
        try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        if isDir.boolValue {
            for name in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] {
                secure(url.appendingPathComponent(name))
            }
        }
    }
    secure(dir)
}

/// 物理数字键 keyCode → 数字（⌘1-9 快捷粘贴与快捷键显示共用；Mac 数字键码并非连续顺序）
func digitForKeyCode(_ keyCode: UInt) -> Int? {
    switch Int(keyCode) {
    case 18: return 1
    case 19: return 2
    case 20: return 3
    case 21: return 4
    case 23: return 5
    case 22: return 6
    case 26: return 7
    case 28: return 8
    case 25: return 9
    case 29: return 0
    default: return nil
    }
}
