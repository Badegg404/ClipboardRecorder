import Combine
import Foundation

/// 应用设置（UserDefaults 持久化；可注入独立 defaults 便于测试）
final class Settings: ObservableObject {
    static let shared = Settings()

    private enum Keys {
        static let retentionDays = "retentionDays"
        static let retentionCount = "retentionCount"
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyFlags = "hotkeyFlags"
        static let screenshotHotkeyKeyCode = "screenshotHotkeyKeyCode"
        static let screenshotHotkeyFlags = "screenshotHotkeyFlags"
        static let pasteSimulate = "pasteSimulate"
        static let paused = "paused"
        static let ignoreApps = "ignoreApps"
        static let autoOCR = "autoOCR"
        static let updateURL = "updateURL"
        static let autoCheckUpdates = "autoCheckUpdates"
        static let hasLaunchedBefore = "hasLaunchedBefore"
        static let launchAtLogin = "launchAtLogin"
        static let sensitiveSkip = "sensitiveSkip"
        static let panelAppearance = "panelAppearance"
        static let restoreClipboard = "restoreClipboard"
        static let lockOnOpen = "lockOnOpen"
        static let clearOnQuit = "clearOnQuit"
    }

    static let defaultUpdateURL =
        "https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/appcast.json"

    private let defaults: UserDefaults

    // 时间清理（天数，0 = 不限）
    @Published var retentionDays: Int { didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) } }
    // 条数清理（复制次数上限，0 = 不限）
    @Published var retentionCount: Int { didSet { defaults.set(retentionCount, forKey: Keys.retentionCount) } }
    // 全局快捷键（NSEvent keyCode + ModifierFlags.rawValue）
    @Published var hotkeyKeyCode: UInt { didSet { defaults.set(Int(hotkeyKeyCode), forKey: Keys.hotkeyKeyCode) } }
    @Published var hotkeyFlags: UInt { didSet { defaults.set(Int(hotkeyFlags), forKey: Keys.hotkeyFlags) } }
    // 区域截图全局快捷键（默认 ⇧⌥S，可在设置中自定义）
    @Published var screenshotHotkeyKeyCode: UInt { didSet { defaults.set(Int(screenshotHotkeyKeyCode), forKey: Keys.screenshotHotkeyKeyCode) } }
    @Published var screenshotHotkeyFlags: UInt { didSet { defaults.set(Int(screenshotHotkeyFlags), forKey: Keys.screenshotHotkeyFlags) } }
    // 有权限时模拟 Cmd+V；否则仅复制到剪贴板
    @Published var pasteSimulate: Bool { didSet { defaults.set(pasteSimulate, forKey: Keys.pasteSimulate) } }
    // 暂停记录
    @Published var paused: Bool { didSet { defaults.set(paused, forKey: Keys.paused) } }
    // 忽略来源 app（bundle id 列表）
    @Published var ignoreApps: [String] { didSet { defaults.set(ignoreApps, forKey: Keys.ignoreApps) } }
    // 图片自动 OCR
    @Published var autoOCR: Bool { didSet { defaults.set(autoOCR, forKey: Keys.autoOCR) } }
    // 远程更新地址
    @Published var updateURL: String { didSet { defaults.set(updateURL, forKey: Keys.updateURL) } }
    @Published var autoCheckUpdates: Bool { didSet { defaults.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates) } }
    // 首次启动引导
    @Published var hasLaunchedBefore: Bool { didSet { defaults.set(hasLaunchedBefore, forKey: Keys.hasLaunchedBefore) } }
    // 登录项自启
    @Published var launchAtLogin: Bool { didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) } }
    // 敏感内容保护：复制内容命中敏感模式时跳过不记录
    @Published var sensitiveSkip: Bool { didSet { defaults.set(sensitiveSkip, forKey: Keys.sensitiveSkip) } }
    // 面板外观：0 = 深色固定（默认，悬浮窗深色观感），1 = 跟随系统深浅色
    @Published var panelAppearance: Int { didSet { defaults.set(panelAppearance, forKey: Keys.panelAppearance) } }
    // 粘贴后恢复原剪贴板（模拟 ⌘V 发出后再把用户原有剪贴板还原）
    @Published var restoreClipboard: Bool { didSet { defaults.set(restoreClipboard, forKey: Keys.restoreClipboard) } }
    // 打开面板时要求系统认证（Touch ID / 登录密码）
    @Published var lockOnOpen: Bool { didSet { defaults.set(lockOnOpen, forKey: Keys.lockOnOpen) } }
    // 退出应用时清空全部历史
    @Published var clearOnQuit: Bool { didSet { defaults.set(clearOnQuit, forKey: Keys.clearOnQuit) } }
    // 运行期状态：全局热键是否注册成功（不持久化，供设置页实时提示）
    @Published var hotkeyAvailable = true
    @Published var screenshotHotkeyAvailable = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.retentionDays: 30,
            Keys.retentionCount: 0,
            Keys.hotkeyKeyCode: 9,          // V
            Keys.hotkeyFlags: Int(NSEventModifierFlagsCommand | NSEventModifierFlagsShift),
            Keys.screenshotHotkeyKeyCode: 1, // S
            Keys.screenshotHotkeyFlags: Int(NSEventModifierFlagsShift | NSEventModifierFlagsOption),
            Keys.pasteSimulate: true,
            Keys.paused: false,
            Keys.ignoreApps: [String](),
            Keys.autoOCR: false,
            Keys.updateURL: Settings.defaultUpdateURL,
            Keys.autoCheckUpdates: true,
            Keys.hasLaunchedBefore: false,
            Keys.launchAtLogin: false,
            Keys.sensitiveSkip: true,
            Keys.panelAppearance: 0,
            Keys.restoreClipboard: true,
            Keys.lockOnOpen: false,
            Keys.clearOnQuit: false,
        ])
        retentionDays = defaults.integer(forKey: Keys.retentionDays)
        retentionCount = defaults.integer(forKey: Keys.retentionCount)
        hotkeyKeyCode = UInt(defaults.integer(forKey: Keys.hotkeyKeyCode))
        hotkeyFlags = UInt(defaults.integer(forKey: Keys.hotkeyFlags))
        screenshotHotkeyKeyCode = UInt(defaults.integer(forKey: Keys.screenshotHotkeyKeyCode))
        screenshotHotkeyFlags = UInt(defaults.integer(forKey: Keys.screenshotHotkeyFlags))
        pasteSimulate = defaults.bool(forKey: Keys.pasteSimulate)
        paused = defaults.bool(forKey: Keys.paused)
        ignoreApps = defaults.stringArray(forKey: Keys.ignoreApps) ?? []
        autoOCR = defaults.bool(forKey: Keys.autoOCR)
        updateURL = defaults.string(forKey: Keys.updateURL) ?? Settings.defaultUpdateURL
        autoCheckUpdates = defaults.bool(forKey: Keys.autoCheckUpdates)
        hasLaunchedBefore = defaults.bool(forKey: Keys.hasLaunchedBefore)
        launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        sensitiveSkip = defaults.bool(forKey: Keys.sensitiveSkip)
        panelAppearance = defaults.integer(forKey: Keys.panelAppearance)
        restoreClipboard = defaults.bool(forKey: Keys.restoreClipboard)
        lockOnOpen = defaults.bool(forKey: Keys.lockOnOpen)
        clearOnQuit = defaults.bool(forKey: Keys.clearOnQuit)
    }

    func isIgnored(bundle: String) -> Bool {
        let b = bundle.lowercased()
        return ignoreApps.contains { $0.lowercased() == b }
    }
    /// 清理二选一语义收敛：时间优先，若历史版本同时设置了两个维度则清空条数
    func normalizeCleanup() {
        if retentionDays > 0 && retentionCount > 0 { retentionCount = 0 }
    }
    func togglePause() { paused.toggle() }
}

// NSEvent 掩码常量（避免 UI 层依赖注入到 Core）
let NSEventModifierFlagsCommand: UInt = 1 << 20
let NSEventModifierFlagsShift: UInt = 1 << 17
let NSEventModifierFlagsControl: UInt = 1 << 18
let NSEventModifierFlagsOption: UInt = 1 << 19
