import AppKit
import Combine
import SwiftUI

// MARK: - 快捷键显示与录制

/// 物理键码 → 可读按键名（Mac ANSI 键码并非字母/数字顺序，必须显式映射）
func keyDisplayName(_ keyCode: UInt) -> String {
    if let digit = digitForKeyCode(keyCode) { return String(digit) }
    switch Int(keyCode) {
    case 0: return "A"
    case 1: return "S"
    case 2: return "D"
    case 3: return "F"
    case 4: return "H"
    case 5: return "G"
    case 6: return "Z"
    case 7: return "X"
    case 8: return "C"
    case 9: return "V"
    case 11: return "B"
    case 12: return "Q"
    case 13: return "W"
    case 14: return "E"
    case 15: return "R"
    case 16: return "Y"
    case 17: return "T"
    case 24: return "="
    case 27: return "-"
    case 30: return "]"
    case 31: return "O"
    case 32: return "U"
    case 33: return "["
    case 34: return "I"
    case 35: return "P"
    case 37: return "L"
    case 38: return "J"
    case 39: return "'"
    case 40: return "K"
    case 41: return ";"
    case 42: return "\\"
    case 43: return ","
    case 44: return "/"
    case 45: return "N"
    case 46: return "M"
    case 47: return "."
    case 49: return "空格"
    case 50: return "`"
    case 36, 76: return "回车"
    case 48: return "Tab"
    case 51: return "⌫"
    case 53: return "Esc"
    default: return "键\(keyCode)"
    }
}

/// 把 keyCode + flags 格式化为可读字符串（如 ⇧⌘V）
func hotkeyDisplayString(keyCode: UInt, flags: UInt) -> String {
    var s = ""
    if flags & NSEventModifierFlagsControl != 0 { s += "⌃" }
    if flags & NSEventModifierFlagsOption != 0 { s += "⌥" }
    if flags & NSEventModifierFlagsShift != 0 { s += "⇧" }
    if flags & NSEventModifierFlagsCommand != 0 { s += "⌘" }
    s += keyDisplayName(keyCode)
    return s
}

/// 快捷键录制器：按下任意「修饰键 + 普通键」即录制完成；Esc 取消
struct HotkeyRecorder: NSViewRepresentable {
    @Binding var recording: Bool
    let onRecord: (UInt, UInt) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(recording: $recording, onRecord: onRecord) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onRecord = onRecord
        if recording && !context.coordinator.active { context.coordinator.start() }
        else if !recording && context.coordinator.active { context.coordinator.stop() }
    }

    final class Coordinator: NSObject {
        @Binding var recording: Bool
        var onRecord: (UInt, UInt) -> Void
        var active = false
        private var monitor: Any?

        init(recording: Binding<Bool>, onRecord: @escaping (UInt, UInt) -> Void) {
            self._recording = recording
            self.onRecord = onRecord
        }
        func start() {
            guard monitor == nil else { return }
            active = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e -> NSEvent? in
                guard let self = self else { return e }
                if e.keyCode == 53 {                       // Esc 取消
                    self.recording = false
                    return nil
                }
                let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
                guard !mods.isEmpty, e.keyCode != 48 else { return e }  // 需要修饰键；Tab(48) 忽略
                // 至少包含 ⌘/⌥/⌃ 之一，避免仅 Shift+字母 被注册为全局热键拦截日常输入
                guard mods.contains(.command) || mods.contains(.option) || mods.contains(.control) else { return e }
                self.onRecord(UInt(e.keyCode), mods.rawValue)
                self.recording = false
                return nil
            }
        }
        func stop() {
            if let m = monitor { NSEvent.removeMonitor(m) }
            monitor = nil
            active = false
        }
        deinit { stop() }
    }
}

// MARK: - 设置视图（卡片式重设计）

struct SettingsView: View {
    @ObservedObject var settings: Settings
    let store: Store
    let currentVersion: String
    let dataPath: String
    let onCheckUpdates: () -> Void
    let onClearHistory: () -> Void
    let onRequestAccessibility: () -> Void
    let onExportHistory: () -> Void
    let onImportHistory: () -> Void
    @State private var recordingHotkey = false
    @State private var recordingScreenshotHotkey = false
    @State private var addIgnoreText = ""
    // 自定义天数/条数的输入草稿：清空输入框时不会把设置重置为 0 导致清理方式跳回「不自动清理」
    @State private var customDaysSelected = false
    @State private var customDaysDraft = ""
    @State private var customCountSelected = false
    @State private var customCountDraft = ""
    @Environment(\.colorScheme) private var colorScheme

    static let dayOptions: [(Int, String)] = [(0, "不限"), (1, "1 天"), (7, "7 天"), (30, "30 天"),
                                              (90, "90 天"), (180, "180 天"), (365, "365 天")]
    static let countOptions: [(Int, String)] = [(0, "不限"), (10, "10 次"), (20, "20 次"),
                                                (50, "50 次"), (100, "100 次"), (200, "200 次")]

    var body: some View {
        ZStack {
            AppTheme.background(colorScheme).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppTheme.accentGradient)
                                .frame(width: 34, height: 34)
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("设置").font(.system(size: 18, weight: .bold))
                            Text("剪贴簿 v\(currentVersion)").font(.system(size: 10.5)).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    card("自动清理", icon: "trash") { cleanupSection }
                    card("快捷键与粘贴", icon: "keyboard") { hotkeySection }
                    card("隐私与安全", icon: "lock.shield") { privacySection }
                    card("外观", icon: "paintbrush") { appearanceSection }
                    card("记录与启动", icon: "record.circle") { recordingSection }
                    card("数据与备份", icon: "externaldrive") { dataSection }
                    card("更新", icon: "arrow.triangle.2.circlepath") { updateSection }
                    Spacer(minLength: 8)
                }
                .padding(20)
                .frame(width: 540, alignment: .leading)
            }
        }
        // 关闭设置窗口时停止快捷键录制，避免残留的本地键盘监听继续拦截其他窗口输入
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            recordingHotkey = false
            recordingScreenshotHotkey = false
        }
    }

    private func card<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AppTheme.accent)
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            content()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppTheme.card(colorScheme))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(AppTheme.cardStroke(colorScheme), lineWidth: 1))
        )
    }

    /// 自动清理：时间与条数二选一（互斥），收藏项永不清理
    private var cleanupSection: some View {
        let mode = cleanupModeValue
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.green)
                Text("正在生效：\(cleanupSummary)")
                    .font(.system(size: 11, weight: .medium))
            }
            Text("设置即时保存，下次复制时自动执行清理；收藏项永不清理。自定义数值输入后按回车或点「应用」生效。")
                .font(.caption).foregroundColor(.secondary)

            Picker("清理方式", selection: cleanupModeBinding) {
                Text("不自动清理").tag(0)
                Text("按时间清理").tag(1)
                Text("按条数清理").tag(2)
            }
            .pickerStyle(SegmentedPickerStyle())

            VStack(alignment: .leading, spacing: 6) {
                Text("保留最近").font(.system(size: 12, weight: .semibold))
                HStack {
                    Picker("", selection: dayPickerBinding()) {
                        ForEach(Self.dayOptions, id: \.0) { opt in Text(opt.1).tag(opt.0) }
                        Text("自定义天数…").tag(-1)
                    }
                    .pickerStyle(MenuPickerStyle()).labelsHidden().frame(width: 160)
                    if showCustomDays {
                        TextField("天数", text: $customDaysDraft, onCommit: { applyCustomDays(customDaysDraft) })
                            .frame(width: 90)
                        Text("天").font(.caption).foregroundColor(.secondary)
                        Button("应用") { applyCustomDays(customDaysDraft) }
                            .controlSize(.small)
                    }
                    Spacer()
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.08)))
            .disabled(mode != 1).opacity(mode == 1 ? 1 : 0.45)

            VStack(alignment: .leading, spacing: 6) {
                Text("保留最新").font(.system(size: 12, weight: .semibold))
                HStack {
                    Picker("", selection: countPickerBinding()) {
                        ForEach(Self.countOptions, id: \.0) { opt in Text(opt.1).tag(opt.0) }
                        Text("自定义条数…").tag(-1)
                    }
                    .pickerStyle(MenuPickerStyle()).labelsHidden().frame(width: 160)
                    if showCustomCount {
                        TextField("条数", text: $customCountDraft, onCommit: { applyCustomCount(customCountDraft) })
                            .frame(width: 90)
                        Text("条").font(.caption).foregroundColor(.secondary)
                        Button("应用") { applyCustomCount(customCountDraft) }
                            .controlSize(.small)
                    }
                    Spacer()
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.08)))
            .disabled(mode != 2).opacity(mode == 2 ? 1 : 0.45)
        }
        .onAppear { syncCustomDrafts() }
    }

    private var cleanupModeValue: Int {
        settings.retentionDays > 0 ? 1 : (settings.retentionCount > 0 ? 2 : 0)
    }

    private var cleanupSummary: String {
        if settings.retentionDays > 0 {
            return "按时间清理，保留最近 \(settings.retentionDays) 天"
        }
        if settings.retentionCount > 0 {
            return "按条数清理，保留最新 \(settings.retentionCount) 条"
        }
        return "不自动清理"
    }
    private var cleanupModeBinding: Binding<Int> {
        Binding(get: {
            settings.retentionDays > 0 ? 1 : (settings.retentionCount > 0 ? 2 : 0)
        }, set: { m in
            switch m {
            case 0:
                settings.retentionDays = 0
                settings.retentionCount = 0
                customDaysSelected = false
                customCountSelected = false
            case 1:
                settings.retentionCount = 0
                customCountSelected = false
                if settings.retentionDays == 0 { settings.retentionDays = 30 }
                if Self.dayOptions.contains(where: { $0.0 == settings.retentionDays }) {
                    customDaysSelected = false
                } else {
                    customDaysSelected = true
                    customDaysDraft = String(settings.retentionDays)
                }
            case 2:
                settings.retentionDays = 0
                customDaysSelected = false
                if settings.retentionCount == 0 { settings.retentionCount = 50 }
                if Self.countOptions.contains(where: { $0.0 == settings.retentionCount }) {
                    customCountSelected = false
                } else {
                    customCountSelected = true
                    customCountDraft = String(settings.retentionCount)
                }
            default: break
            }
        })
    }

    /// 是否显示自定义天数输入框（手动选择自定义，或当前值不在预设列表中）
    private var showCustomDays: Bool {
        if customDaysSelected { return true }
        let v = settings.retentionDays
        return v > 0 && !Self.dayOptions.contains(where: { $0.0 == v })
    }

    /// 是否显示自定义条数输入框（手动选择自定义，或当前值不在预设列表中）
    private var showCustomCount: Bool {
        if customCountSelected { return true }
        let v = settings.retentionCount
        return v > 0 && !Self.countOptions.contains(where: { $0.0 == v })
    }

    /// 初始化自定义输入草稿（处理旧设置里已是自定义值的情况）
    private func syncCustomDrafts() {
        if settings.retentionDays > 0 && !Self.dayOptions.contains(where: { $0.0 == settings.retentionDays }) {
            customDaysSelected = true
        }
        if showCustomDays && customDaysDraft.isEmpty {
            customDaysDraft = settings.retentionDays > 0 ? String(settings.retentionDays) : ""
        }
        if settings.retentionCount > 0 && !Self.countOptions.contains(where: { $0.0 == settings.retentionCount }) {
            customCountSelected = true
        }
        if showCustomCount && customCountDraft.isEmpty {
            customCountDraft = settings.retentionCount > 0 ? String(settings.retentionCount) : ""
        }
    }

    /// 输入合法正整数后（回车或点应用）写入设置；非法/清空时恢复显示当前生效值，避免清理方式被重置
    private func applyCustomDays(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let n = Int(trimmed), n >= 1, n <= 36500 else {
            customDaysDraft = settings.retentionDays > 0 ? String(settings.retentionDays) : ""
            return
        }
        settings.retentionDays = n
        settings.retentionCount = 0
        customDaysDraft = String(n)
    }

    private func applyCustomCount(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let n = Int(trimmed), n >= 1, n <= 100000 else {
            customCountDraft = settings.retentionCount > 0 ? String(settings.retentionCount) : ""
            return
        }
        settings.retentionCount = n
        settings.retentionDays = 0
        customCountDraft = String(n)
    }

    private func dayPickerBinding() -> Binding<Int> {
        Binding(get: {
            if customDaysSelected { return -1 }
            let v = settings.retentionDays
            return Self.dayOptions.contains(where: { $0.0 == v }) ? v : -1
        }, set: { newV in
            if newV == -1 {
                customDaysSelected = true
                if settings.retentionDays == 0 { settings.retentionDays = 30 }
                customDaysDraft = String(settings.retentionDays)
            } else {
                customDaysSelected = false
                settings.retentionDays = newV
                if newV > 0 { settings.retentionCount = 0 }
                customDaysDraft = newV > 0 ? String(newV) : ""
            }
        })
    }

    private func countPickerBinding() -> Binding<Int> {
        Binding(get: {
            if customCountSelected { return -1 }
            let v = settings.retentionCount
            return Self.countOptions.contains(where: { $0.0 == v }) ? v : -1
        }, set: { newV in
            if newV == -1 {
                customCountSelected = true
                if settings.retentionCount == 0 { settings.retentionCount = 50 }
                settings.retentionDays = 0
                customCountDraft = String(settings.retentionCount)
            } else {
                customCountSelected = false
                settings.retentionCount = newV
                if newV > 0 { settings.retentionDays = 0 }
                customCountDraft = newV > 0 ? String(newV) : ""
            }
        })
    }

    private func hotkeyRow(title: String, display: String, isRecording: Bool, available: Bool,
                           warning: String, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12.5))
                Text(display)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(AppTheme.accent.opacity(0.16)))
                    .foregroundColor(AppTheme.accent)
                Button(isRecording ? "按快捷键…（Esc 取消）" : "录制", action: toggle)
                    .controlSize(.small)
            }
            if !available {
                Text(warning)
                    .font(.caption).foregroundColor(.red)
            }
        }
    }

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            hotkeyRow(title: "打开面板快捷键",
                      display: hotkeyDisplayString(keyCode: settings.hotkeyKeyCode, flags: settings.hotkeyFlags),
                      isRecording: recordingHotkey,
                      available: settings.hotkeyAvailable,
                      warning: "⚠️ 热键当前无法注册（可能被其他应用占用），录制新组合后自动重试。") {
                recordingScreenshotHotkey = false
                recordingHotkey.toggle()
            }
            HotkeyRecorder(recording: $recordingHotkey) { code, flags in
                settings.hotkeyKeyCode = code
                settings.hotkeyFlags = flags
            }
            .frame(width: 0, height: 0)

            hotkeyRow(title: "区域截图快捷键",
                      display: hotkeyDisplayString(keyCode: settings.screenshotHotkeyKeyCode,
                                                   flags: settings.screenshotHotkeyFlags),
                      isRecording: recordingScreenshotHotkey,
                      available: settings.screenshotHotkeyAvailable,
                      warning: "⚠️ 截图热键当前无法注册（可能被其他应用占用），录制新组合后自动重试。") {
                recordingHotkey = false
                recordingScreenshotHotkey.toggle()
            }
            HotkeyRecorder(recording: $recordingScreenshotHotkey) { code, flags in
                settings.screenshotHotkeyKeyCode = code
                settings.screenshotHotkeyFlags = flags
            }
            .frame(width: 0, height: 0)
            Text("截图快捷键在任意应用下都可直接唤起框选截图，默认 ⇧⌥S。")
                .font(.caption).foregroundColor(.secondary)

            Toggle("有辅助功能权限时自动粘贴（模拟 ⌘V）", isOn: $settings.pasteSimulate)
                .toggleStyle(CheckboxToggleStyle())
            Toggle("粘贴后恢复原剪贴板", isOn: $settings.restoreClipboard)
                .toggleStyle(CheckboxToggleStyle())
            Text("开启后，从历史粘贴旧内容不会覆盖你当前刚复制的剪贴板内容。")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Text("辅助功能权限：").font(.system(size: 12))
                Text(PasteHelper.accessibilityGranted ? "已授权 ✓" : "未授权，粘贴将退化为仅复制")
                    .font(.system(size: 12))
                    .foregroundColor(PasteHelper.accessibilityGranted ? .green : .orange)
                Button("去授权…") { onRequestAccessibility() }
                    .controlSize(.small)
            }
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("打开面板时验证身份（Touch ID / 登录密码）", isOn: $settings.lockOnOpen)
                .toggleStyle(CheckboxToggleStyle())
            Toggle("退出应用时清空全部历史", isOn: $settings.clearOnQuit)
                .toggleStyle(CheckboxToggleStyle())
            Toggle("跳过常见敏感内容（私钥 / 云密钥 / 银行卡号 / 令牌）", isOn: $settings.sensitiveSkip)
                .toggleStyle(CheckboxToggleStyle())
            Text("命中敏感模式的内容将不被记录；历史文本与图片均经 AES-GCM 加密后写入数据库。")
                .font(.caption).foregroundColor(.secondary)
            Divider()
            Text("以下来源 App 复制的内容将不被记录：").font(.caption).foregroundColor(.secondary)
            ForEach(settings.ignoreApps, id: \.self) { app in
                HStack {
                    Text(app).font(.caption)
                    Spacer()
                    Button("移除") { settings.ignoreApps.removeAll { $0 == app } }
                        .controlSize(.small)
                }
            }
            HStack {
                TextField("输入 App bundle id 后回车添加", text: $addIgnoreText, onCommit: { addIgnore() })
                    .frame(width: 260)
                Button("添加") { addIgnore() }.controlSize(.small)
                Spacer()
            }
            Menu("常见建议") {
                Button("1Password（com.agilebits.onepassword7）") { addIgnore("com.agilebits.onepassword7") }
                Button("Bitwarden（com.8bit.bitwarden）") { addIgnore("com.8bit.bitwarden") }
                Button("Proton Pass（me.proton.pass）") { addIgnore("me.proton.pass") }
                Button("KeepassXC（org.keepassxc.keepassxc）") { addIgnore("org.keepassxc.keepassxc") }
            }
        }
    }

    private func addIgnore() {
        let t = addIgnoreText.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty && !settings.ignoreApps.contains(t) { settings.ignoreApps.append(t) }
        addIgnoreText = ""
    }
    private func addIgnore(_ b: String) {
        if !settings.ignoreApps.contains(b) { settings.ignoreApps.append(b) }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("面板外观", selection: $settings.panelAppearance) {
                Text("深色固定（默认）").tag(0)
                Text("跟随系统").tag(1)
            }
            .pickerStyle(RadioGroupPickerStyle())
            if settings.panelAppearance == 1 {
                Text("系统为浅色外观时面板将使用浅色配色；深色时自动保持深色。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("登录时自动启动", isOn: $settings.launchAtLogin)
                .toggleStyle(CheckboxToggleStyle())
            Toggle("图片自动 OCR（提取文字作为标题并可搜索）", isOn: $settings.autoOCR)
                .toggleStyle(CheckboxToggleStyle())
            if settings.autoOCR {
                Text("开启后新捕获的图片会自动识别；历史中未识别的图片也会补跑识别。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Toggle("启动时自动检查更新", isOn: $settings.autoCheckUpdates)
                .toggleStyle(CheckboxToggleStyle())
            Button("清空全部历史…") {
                let a = NSAlert()
                a.messageText = "清空全部历史？"
                a.informativeText = "此操作不可撤销，收藏项也会被删除。"
                a.addButton(withTitle: "清空")
                a.addButton(withTitle: "取消")
                if a.runModal() == .alertFirstButtonReturn { onClearHistory() }
            }
        }
    }

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button("导出历史…") { onExportHistory() }
                Button("导入历史…") { onImportHistory() }
            }
            Text("导出为 JSON 明文备份（含文本、图片与分组），导入时自动合并重复内容。")
                .font(.caption).foregroundColor(.secondary)
            Text(dataPath)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelectionIfAvailable()
        }
    }

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("更新清单地址（appcast.json）", text: $settings.updateURL)
            Button("检查更新…") { onCheckUpdates() }
                .controlSize(.small)
        }
    }
}

// 兼容旧版 SwiftUI：无 textSelection 修饰符时提供空实现
private extension View {
    func textSelectionIfAvailable() -> some View { self }
}

// MARK: - 首次启动欢迎视图

struct WelcomeView: View {
    let settings: Settings
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            AppTheme.background(.dark).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: AppTheme.accent.opacity(0.35), radius: 16, y: 6)
                VStack(spacing: 4) {
                    Text("欢迎使用剪贴簿")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white)
                    Text("复制过的内容，随时找回，一键粘贴")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.55))
                }

                VStack(alignment: .leading, spacing: 9) {
                    tipRow("⇧⌘V", "打开 / 关闭历史面板")
                    tipRow("↑ ↓", "在条目间导航，回车粘贴")
                    tipRow("⌘F", "实时搜索内容、来源与分组")
                    tipRow("⌘P", "收藏重要条目，永不被清理")
                    tipRow("⌘1-9", "快捷粘贴第 N 条")
                    tipRow("⌘Z", "撤销最近一次删除")
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1))

                Text("自动粘贴需要授予辅助功能权限；不授权也可以仅复制后手动 ⌘V。")
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.45))
                    .multilineTextAlignment(.center)

                HStack(spacing: 12) {
                    Button("去授权…") { PasteHelper.requestAccessibility() }
                        .controlSize(.small)
                    Button("开始使用") { onDismiss() }
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
        }
        .frame(width: 400, height: 480)
    }

    private func tipRow(_ key: String, _ desc: String) -> some View {
        HStack(spacing: 9) {
            Text(key)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundColor(AppTheme.accent)
                .frame(width: 58, alignment: .leading)
            Text(desc).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.78))
            Spacer()
        }
    }
}

// MARK: - 统计视图（新版）

struct StatisticsView: View {
    let store: Store
    @State private var stats = StoreStats()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AppTheme.background(colorScheme).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(AppTheme.accent)
                        Text("剪贴簿统计").font(.system(size: 17, weight: .bold))
                        Spacer()
                        Text("共 \(stats.total) 条").font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        statCard("总数", String(stats.total), color: AppTheme.accent)
                        statCard("文本", String(stats.texts), color: AppTheme.blue)
                        statCard("链接", String(stats.links), color: AppTheme.teal)
                        statCard("图片", String(stats.images), color: AppTheme.violet)
                        statCard("文件", String(stats.files), color: AppTheme.accent)
                        statCard("收藏", String(stats.pinnedCount), color: .yellow)
                    }
                    if !stats.last7Days.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("最近 7 天").font(.system(size: 12, weight: .semibold))
                            let maxDay = max(stats.last7Days.map { $0.count }.max() ?? 1, 1)
                            ForEach(stats.last7Days, id: \.day) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.day).font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary).frame(width: 82, alignment: .leading)
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.primary.opacity(0.07))
                                            Capsule().fill(AppTheme.accentGradient)
                                                .frame(width: max(4, geo.size.width * CGFloat(entry.count) / CGFloat(maxDay)))
                                        }
                                    }
                                    .frame(height: 7)
                                    Text("\(entry.count)").font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(.secondary).frame(width: 26, alignment: .trailing)
                                }
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.card(colorScheme)))
                    }
                    if !stats.topSources.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("来源 Top10").font(.system(size: 12, weight: .semibold))
                            ForEach(Array(stats.topSources.enumerated()), id: \.offset) { pair in
                                HStack(spacing: 8) {
                                    Text(String(pair.offset + 1))
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundColor(AppTheme.accent)
                                        .frame(width: 16)
                                    Text(pair.element.name).font(.system(size: 11.5)).lineLimit(1)
                                    Spacer()
                                    Text("\(pair.element.count)").font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.card(colorScheme)))
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 420, height: 470)
        .onAppear { stats = (try? store.stats()) ?? StoreStats() }
    }

    private func statCard(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundColor(color)
            Text(title).font(.system(size: 10.5)).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(color.opacity(0.16), lineWidth: 1))
    }
}
