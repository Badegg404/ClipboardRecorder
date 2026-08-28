import Foundation

/// 极简测试框架（本机工具链缺少 xctest 运行器，改用直接编译 + 断言运行器）
/// 每个用例抛错即失败；run 负责收集并打印
enum TestContext {
    static var failures = 0
    static var passed = 0

    static func run(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            passed += 1
            print("  ✓ \(name)")
        } catch {
            failures += 1
            print("  ✗ \(name): \(error)")
        }
    }

    static func summary() -> Int {
        print("\n结果：通过 \(passed) 项，失败 \(failures) 项")
        return failures == 0 ? 0 : 1
    }
}

struct TestError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

func assertEqual<T: Equatable>(_ got: T, _ want: T, _ msg: String = "") throws {
    if got != want {
        throw TestError(message: msg.isEmpty ? "期望 \(want) 实际 \(got)" : "\(msg)：期望 \(want) 实际 \(got)")
    }
}
func assertTrue(_ v: Bool, _ msg: String = "") throws {
    if !v { throw TestError(message: msg.isEmpty ? "条件不成立" : msg) }
}
func assertFalse(_ v: Bool, _ msg: String = "") throws {
    if v { throw TestError(message: msg.isEmpty ? "条件应不成立" : msg) }
}
func assertNil<T>(_ v: T?, _ msg: String = "") throws {
    if let v = v { throw TestError(message: "\(msg)：期望 nil 实际 \(v)") }
}
func assertNotNil<T>(_ v: T?, _ msg: String = "") throws {
    if v == nil { throw TestError(message: msg.isEmpty ? "期望非 nil" : msg) }
}

// MARK: - 测试夹具

/// 独立 UserDefaults，避免污染 / 被污染
func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "clip.tests.\(UUID().uuidString)") ?? .standard
}

func tempDBPath() -> String {
    let dir = NSTemporaryDirectory() + "clip-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir + "/test.db"
}

func cleanupTemp(_ path: String) {
    for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: path + suffix)
    }
    try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
}

func makeStore() throws -> (Store, String) {
    let p = tempDBPath()
    return (try Store(path: p), p)
}

func sampleItem(kind: ItemKind = .text, text: String = "x", createdAt: Double = 1,
                imageData: Data? = nil, sourceApp: String = "TestApp") -> ClipboardItem {
    ClipboardItem(id: UUID().uuidString, kind: kind, text: text, ocrText: "",
                  imageData: imageData, imageWidth: 8, imageHeight: 8, name: "",
                  sourceApp: sourceApp, sourceBundle: "com.test.app",
                  createdAt: createdAt, pinned: false)
}
