import AppKit

/// 登录项自启管理（launchd LaunchAgent 方式，兼容 macOS 全版本）
enum LoginItem {
    private static var label: String { "com.clipboardrecorder.app" }
    private static var plistPath: String {
        NSHomeDirectory() + "/Library/LaunchAgents/com.clipboardrecorder.app.plist"
    }
    private static var appPath: String { Bundle.main.bundlePath }
    /// launchd 的 Program 必须是可执行文件路径，不能是 .app 目录（目录会导致登录自启静默失败）
    private static var appExecutablePath: String {
        Bundle.main.executablePath ?? Bundle.main.bundlePath
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistPath)
    }

    static func enable() {
        let fm = FileManager.default
        let dir = (plistPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "Program": appExecutablePath,
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: URL(fileURLWithPath: plistPath))
        }
        // 加载到 launchd
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["load", plistPath]
        try? proc.run()
        proc.waitUntilExit()
    }

    static func disable() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["unload", plistPath]
        try? proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(atPath: plistPath)
    }
}