import AppKit
import Foundation

/// 自研轻量热更新：远程版本清单 → 下载 zip → SHA-256 校验 → 解压 → 替换重启
/// 清单格式（appcast.json，HTTPS）：
/// { "version": "1.1.0", "url": "https://.../ClipboardRecorder-1.1.0.zip",
///   "sha256": "<hex>", "notes": "更新说明", "minOS": "13.0" }
final class Updater {
    struct Manifest {
        var version: String
        var url: URL
        var sha256: String
        var notes: String
        var minOS: String
    }

    let settings: Settings
    private var busy = false

    init(settings: Settings) { self.settings = settings }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    /// 解析更新清单（纯函数，可单测）。sha256 为必填项：缺失视为无效清单（fail closed）
    static func parseManifest(_ data: Data) -> Manifest? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["version"] as? String,
              let urlStr = obj["url"] as? String,
              let url = URL(string: urlStr),
              let sha = obj["sha256"] as? String, !sha.isEmpty else { return nil }
        return Manifest(version: version, url: url, sha256: sha,
                        notes: (obj["notes"] as? String) ?? "",
                        minOS: (obj["minOS"] as? String) ?? "")
    }

    /// 检查更新。completion 在主线程回调一段用户可见说明
    func check(force: Bool, completion: ((String) -> Void)?) {
        guard !busy else { return }
        guard let url = URL(string: settings.updateURL) else {
            completion?("更新地址无效，请在设置中检查。")
            return
        }
        busy = true
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                if let error = error {
                    completion?("检查更新失败：\(error.localizedDescription)")
                    return
                }
                guard let data = data, let m = self.parseManifest(data) else {
                    completion?("更新清单解析失败。")
                    return
                }
                let cmp = compareVersions(self.currentVersion, m.version)
                if cmp >= 0 {
                    completion?("已是最新版本（\(self.currentVersion)）。")
                    return
                }
                if !self.systemOK(m) {
                    completion?("新版本 \(m.version) 需要 macOS \(m.minOS) 以上，当前系统不满足。")
                    return
                }
                self.confirmAndInstall(m)
            }
        }
        task.resume()
    }

    private func systemOK(_ m: Manifest) -> Bool {
        guard !m.minOS.isEmpty else { return true }
        return compareVersions(SystemVersion.current, m.minOS) >= 0
    }

    private func parseManifest(_ data: Data) -> Manifest? {
        Self.parseManifest(data)
    }

    private func confirmAndInstall(_ m: Manifest) {
        let alert = NSAlert()
        alert.messageText = "发现新版本 \(m.version)（当前 \(currentVersion)）"
        alert.informativeText = m.notes.isEmpty ? "是否下载并安装？" : m.notes + "\n\n是否下载并安装？"
        alert.addButton(withTitle: "下载并安装")
        alert.addButton(withTitle: "稍后")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        busy = true
        let task = URLSession.shared.dataTask(with: m.url) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                if let error = error {
                    self.alert("下载失败", "\(error.localizedDescription)")
                    return
                }
                guard let data = data else {
                    self.alert("下载失败", "没有收到数据。")
                    return
                }
                if !m.sha256.isEmpty && sha256HexString(data) != m.sha256.lowercased() {
                    self.alert("校验失败", "下载文件 SHA-256 与清单不一致，已中止安装。")
                    return
                }
                self.install(data, version: m.version)
            }
        }
        task.resume()
    }

    /// 解压 zip 到临时目录，找到 .app，执行替换脚本后退出
    private func install(_ data: Data, version: String) {
        let fm = FileManager.default
        let tmp = NSTemporaryDirectory()
        let zipPath = tmp + "ClipboardRecorder-\(version)-" + UUID().uuidString + ".zip"
        let destDir = tmp + "ClipboardRecorder-update-" + UUID().uuidString
        do {
            try data.write(to: URL(fileURLWithPath: zipPath))
            try fm.createDirectory(atPath: destDir, withIntermediateDirectories: true)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-x", "-k", zipPath, destDir]
            try proc.run()
            proc.waitUntilExit()
            var entries: [String] = []
            if let e = try? fm.contentsOfDirectory(atPath: destDir) { entries = e }
            let candidates = entries.map { destDir + "/" + $0 }
            guard proc.terminationStatus == 0,
                  let newApp = candidates.first(where: { $0.hasSuffix(".app") }),
                  fm.fileExists(atPath: newApp) else {
                self.alert("安装失败", "解压后未找到应用包。")
                return
            }
            let oldPath = Bundle.main.bundleURL.path
            try InstallScript.launch(newAppPath: newApp, oldPath: oldPath)
            NSApp.terminate(nil)
        } catch {
            alert("安装失败", "\(error.localizedDescription)")
        }
    }

    private func alert(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.runModal()
    }
}

/// 更新安装器：等旧应用退出 → 定位目标位置（优先 /Applications）→ 替换 → 重新打开
/// 注意：替换 /Applications 下的 .app 需要管理员权限，通过 osascript 提权弹密码框
enum InstallScript {
    static func launch(newAppPath: String, oldPath: String) throws {
        let path = NSTemporaryDirectory() + "clipboard-update-install.sh"
        let script = """
        #!/bin/bash
        NEW="$1"; OLD="$2"
        NAME="$(basename "$OLD" .app)"
        killall -x "$NAME" 2>/dev/null
        for i in 1 2 3 4 5 6 7 8 9; do
            if ! pgrep -x "$NAME" >/dev/null 2>&1; then break; fi
            sleep 1
        done
        sleep 1
        TARGET=""
        for t in "/Applications/$NAME.app" "$(dirname "$OLD")/$NAME.app"; do
            if [ -d "$t" ]; then TARGET="$t"; break; fi
        done
        [ -n "$TARGET" ] || TARGET="$(dirname "$OLD")/$NAME.app"
        rm -rf "$TARGET"
        mv "$NEW" "$TARGET"
        open "$TARGET"
        """
        try script.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        let needsAuth = oldPath.hasPrefix("/Applications/")
        let proc = Process()
        if needsAuth {
            // /Applications 下需要管理员权限：用 osascript 弹密码框提权
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            let esc = { (s: String) -> String in
                "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            proc.arguments = ["-e",
                "do shell script \"bash \(esc(path)) \(esc(newAppPath)) \(esc(oldPath))\" with administrator privileges"]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/bin/bash")
            proc.arguments = [path, newAppPath, oldPath]
        }
        try proc.run() // 分离运行，本进程随即退出
    }
}

/// 当前系统版本（如 "13.1"）
enum SystemVersion {
    static let current: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)"
    }()
}
