import CryptoKit
import Foundation

/// SHA-256 hex（热更新 zip 校验用）
func sha256HexString(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
