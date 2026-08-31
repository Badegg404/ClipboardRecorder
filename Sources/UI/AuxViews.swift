import AppKit
import SwiftUI

// MARK: - 快捷键显示与录制

/// 把 keyCode + flags 格式化为可读字符串（如 ⇧⌘V）
func hotkeyDisplayString(keyCode: UInt, flags: UInt) -> String {
    var s = ""
    if flags & NSEventModifierFlagsControl != 0 { s += "⌃" }
    if flags & NSEventModifierFlagsOption != 0 { s += "⌥" }
    if flags & NSEventModifierFlagsShift != 0 { s += "⇧" }
    if flags & NSEventModifierFlagsCommand != 0 { s += "⌘" }
    let c = Int(keyCode)
    if c >= 18 && c <= 27 {
        s += String(UnicodeScalar(48 + (c - 18)) ?? "?")            // 1-0
    } else if c >= 0 && c < 26 {
        s += String(UnicodeScalar(97 + c) ?? "?")                   // a-z
    } else if c == 49 { s += "空格" }
    else if c == 53 { s += "Esc" }
    else if c == 36 || c == 76 { s += "回车" }
    else if c == 51 { s += "⌫" }
    else { s += "键\(c)" }
    return s
}

/// 快捷键录制器：按下任意「修饰键 + 普通键」即录制完成；Esc 取消
struct HotkeyRecorder: NSViewRepresentable {
    let settings: Settings
    @Binding var recording: Bool

    func makeCoordinator() -> Coordinator { Coordinator(settings: settings, recording: $recording) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        if recording && !context.coordinator.active { context.coordinator.start() }
        else if !recording && context.coordinator.active { context.coordinator.stop() }
    }

    final class Coordinator: NSObject {
        let settings: Settings
        @Binding var recording: Bool
        var active = false
        private var monitor: Any?

        init(settings: Settings, recording: Binding<Bool>) {
            self.settings = settings
            self._recording = recording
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
                self.settings.hotkeyKeyCode = UInt(e.keyCode)
                self.settings.hotkeyFlags = mods.rawValue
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

// MARK: - 设置视图

struct SettingsView: View {
    @ObservedObject var settings: Settings
    let store: Store
    let currentVersion: String
    let dataPath: String
    let onCheckUpdates: () -> Void
    let onClearHistory: () -> Void
    let onRequestAccessibility: () -> Void
    /// 当前热键是否注册成功（冲突时提示用户换键）
    let hotkeyOK: Bool
    @State private var recordingHotkey = false

    static let dayOptions: [(Int, String)] = [(0, "不限"), (1, "1 天"), (7, "7 天"), (30, "30 天"),
                                              (90, "90 天"), (180, "180 天"), (365, "365 天")]
    static let countOptions: [(Int, String)] = [(0, "不限"), (10, "10 次"), (20, "20 次"),
                                                (50, "50 次"), (100, "100 次"), (200, "200 次")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Group {
                    sectionTitle("自动清理")
                    cleanupSection
                    Divider()
                    sectionTitle("快捷键与粘贴")
                    hotkeySection
                    Divider()
                    sectionTitle("隐私")
                    privacySection
                    Divider()
                }
                Group {
                    sectionTitle("外观")
                    appearanceSection
                    Divider()
                    sectionTitle("记录")
                    recordingSection
                    Divider()
                    sectionTitle("更新")
                    updateSection
                    Divider()
                }
                Group {
                    sectionTitle("关于")
                    aboutSection
                    Spacer(minLength: 12)
                }
            }
            .padding(18)
            .frame(width: 480, alignment: .leading)
        }
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.headline)
    }

    /// 自动清理：时间与条数二选一（互斥），收藏项永不清理
    private var cleanupSection: some View {
        let mode = cleanupModeValue
        return VStack(alignment: .leading, spacing: 12) {
            // 当前生效策略（实时联动，改动即时可见）
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.green)
                Text("正在生效：\(cleanupSummary)")
                    .font(.system(size: 11, weight: .medium))
            }
            Text("设置即时保存，下次复制时自动执行清理；收藏项永不清理。")
                .font(.caption).foregroundColor(.secondary)

            Picker("清理方式", selection: cleanupModeBinding) {
                Text("不自动清理").tag(0)
                Text("按时间清理").tag(1)
                Text("按条数清理").tag(2)
            }
            .pickerStyle(SegmentedPickerStyle())

            // 时间卡片：仅当选中「按时间」时可编辑，否则置灰
            VStack(alignment: .leading, spacing: 6) {
                Text("保留最近").font(.system(size: 12, weight: .semibold))
                HStack {
                    Picker("", selection: dayPickerBinding()) {
                        ForEach(Self.dayOptions, id: \.0) { opt in Text(opt.1).tag(opt.0) }
                        Text("自定义天数…").tag(-1)
                    }
                    .pickerStyle(MenuPickerStyle()).labelsHidden().frame(width: 160)
                    if dayPickerBinding().wrappedValue == -1 {
                        TextField("天数", text: customDaysText).frame(width: 90)
                        Text("天").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.08)))
            .disabled(mode != 1).opacity(mode == 1 ? 1 : 0.45)

            // 条数卡片：仅当选中「按条数」时可编辑，否则置灰
            VStack(alignment: .leading, spacing: 6) {
                Text("保留最新").font(.system(size: 12, weight: .semibold))
                HStack {
                    Picker("", selection: countPickerBinding()) {
                        ForEach(Self.countOptions, id: \.0) { opt in Text(opt.1).tag(opt.0) }
                        Text("自定义条数…").tag(-1)
                    }
                    .pickerStyle(MenuPickerStyle()).labelsHidden().frame(width: 160)
                    if countPickerBinding().wrappedValue == -1 {
                        TextField("条数", text: customCountText).frame(width: 90)
                        Text("条").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.08)))
            .disabled(mode != 2).opacity(mode == 2 ? 1 : 0.45)
        }
    }

    /// 当前生效的清理档位：0=不清理，1=按时间，2=按条数（时间优先，互斥由 set 保证）
    private var cleanupModeValue: Int {
        settings.retentionDays > 0 ? 1 : (settings.retentionCount > 0 ? 2 : 0)
    }

    /// 当前生效策略的可读摘要（用户无需猜测设置是否生效）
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
            case 0: settings.retentionDays = 0; settings.retentionCount = 0
            case 1:
                settings.retentionCount = 0   // 与条数互斥
                if settings.retentionDays == 0 { settings.retentionDays = 30 }
            case 2:
                settings.retentionDays = 0    // 与时间互斥
                if settings.retentionCount == 0 { settings.retentionCount = 50 }
            default: break
            }
        })
    }

    private var customDaysText: Binding<String> {
        Binding(get: {
            settings.retentionDays > 0 ? String(settings.retentionDays) : ""
        }, set: { v in
            let trimmed = v.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { settings.retentionDays = 0 }
            else if let n = Int(trimmed), n >= 0, n <= 36500 { settings.retentionDays = n }
        })
    }

    private var customCountText: Binding<String> {
        Binding(get: {
            settings.retentionCount > 0 ? String(settings.retentionCount) : ""
        }, set: { v in
            let trimmed = v.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { settings.retentionCount = 0 }
            else if let n = Int(trimmed), n >= 0, n <= 100000 { settings.retentionCount = n }
        })
    }

    private func dayPickerBinding() -> Binding<Int> {
        Binding(get: {
            let v = settings.retentionDays
            return Self.dayOptions.contains(where: { $0.0 == v }) ? v : -1
        }, set: { newV in if newV != -1 { settings.retentionDays = newV } })
    }

    private func countPickerBinding() -> Binding<Int> {
        Binding(get: {
            let v = settings.retentionCount
            return Self.countOptions.contains(where: { $0.0 == v }) ? v : -1
        }, set: { newV in if newV != -1 { settings.retentionCount = newV } })
    }

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("打开面板快捷键")
                Text(hotkeyDisplayString(keyCode: settings.hotkeyKeyCode, flags: settings.hotkeyFlags))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15)).cornerRadius(5)
                Button(recordingHotkey ? "按快捷键…（Esc 取消）" : "录制") {
                    recordingHotkey.toggle()
                }
                .controlSize(.small)
            }
            if !hotkeyOK {
                Text("⚠️ 热键当前无法注册（可能被其他应用占用），录制新组合后自动重试。")
                    .font(.caption).foregroundColor(.red)
            }
            HotkeyRecorder(settings: settings, recording: $recordingHotkey)
                .frame(width: 0, height: 0)
            Toggle("有辅助功能权限时自动粘贴（模拟 ⌘V）", isOn: $settings.pasteSimulate)
                .toggleStyle(CheckboxToggleStyle())
            HStack {
                Text("辅助功能权限：")
                Text(PasteHelper.accessibilityGranted ? "已授权 ✓" : "未授权，粘贴将退化为仅复制")
                    .foregroundColor(PasteHelper.accessibilityGranted ? .green : .orange)
                Button("去授权…") { onRequestAccessibility() }
                    .controlSize(.small)
            }
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("以下来源 App 复制的内容将不被记录：").font(.caption).foregroundColor(.secondary)
            ForEach(settings.ignoreApps, id: \.self) { app in
                HStack {
                    Text(app).font(.caption)
                    Spacer()
                    Button("移除") {
                        settings.ignoreApps.removeAll { $0 == app }
                    }.controlSize(.small)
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
            Divider()
            Toggle("跳过常见敏感内容（私钥 / AWS 密钥 / 银行卡号 / 身份证号）", isOn: $settings.sensitiveSkip)
                .toggleStyle(CheckboxToggleStyle())
            if settings.sensitiveSkip {
                Text("命中敏感模式的内容将不被记录。此开关仅影响之后复制的内容。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    @State private var addIgnoreText = ""
    private func addIgnore() {
        let t = addIgnoreText.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty && !settings.ignoreApps.contains(t) {
            settings.ignoreApps.append(t)
        }
        addIgnoreText = ""
    }
    private func addIgnore(_ b: String) {
        if !settings.ignoreApps.contains(b) { settings.ignoreApps.append(b) }
    }

    /// 面板外观：深色固定（悬浮窗观感）或跟随系统深浅色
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
            Toggle("登录时自动启动", isOn: Binding(
                get: { LoginItem.isEnabled },
                set: { enabled in
                    if enabled { LoginItem.enable() }
                    else { LoginItem.disable() }
                }
            )).toggleStyle(CheckboxToggleStyle())
            Toggle("图片自动 OCR（提取文字作为标题并可搜索）", isOn: $settings.autoOCR)
                .toggleStyle(CheckboxToggleStyle())
            if settings.autoOCR {
                Text("开启后新捕获的图片会自动识别文字；大图识别较耗时，也可在图右键或全屏查看器中手动识别。")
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

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("更新清单地址（appcast.json）", text: $settings.updateURL)
            Button("检查更新…") { onCheckUpdates() }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("剪贴板记录器 v\(currentVersion)").font(.caption)
            Text("数据目录：\(dataPath)").font(.caption).foregroundColor(.secondary)
        }
    }
}

// MARK: - 首次启动欢迎视图

struct WelcomeView: View {
    let settings: Settings
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 40))
                .foregroundColor(.accentColor)
            Text("欢迎使用剪贴板记录器")
                .font(.title2).bold()
            Text("你的剪贴板历史，随时可查。以下是基本操作：")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 10) {
                tipRow("⇧⌘V", "打开/关闭历史面板")
                tipRow("↑↓", "在条目间导航")
                tipRow("回车", "粘贴选中条目")
                tipRow("⌘F", "搜索历史内容")
                tipRow("⌘P", "收藏/取消收藏")
                tipRow("⌘O", "图片 OCR 提取文字")
                tipRow("⌘⌫", "删除条目")
            }
            .padding(.vertical, 8)

            Text("如果需要自动粘贴（模拟 ⌘V），请授予辅助功能权限。")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button("去授权…") {
                    PasteHelper.requestAccessibility()
                }
                .controlSize(.small)
                Button("我知道了") {
                    onDismiss()
                }
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
    }

    private func tipRow(_ key: String, _ desc: String) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.15)).cornerRadius(4)
            Text(desc).font(.caption)
        }
    }
}

// MARK: - 统计视图

struct StatisticsView: View {
    let store: Store
    @State private var stats = StoreStats()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("剪贴板统计").font(.title3).bold()
                HStack(spacing: 10) {
                    card("总数", String(stats.total))
                    card("文本", String(stats.texts))
                    card("链接", String(stats.links))
                    card("图片", String(stats.images))
                    card("收藏", String(stats.pinnedCount))
                }
                Divider()
                Text("最近 7 天").font(.headline)
                let maxDay = max(stats.last7Days.map { $0.count }.max() ?? 1, 1)
                ForEach(stats.last7Days, id: \.day) { entry in
                    HStack {
                        Text(entry.day).font(.caption).frame(width: 70, alignment: .leading)
                        ProgressView(value: Double(entry.count), total: Double(maxDay))
                            .frame(width: 170)
                        Text("\(entry.count)").font(.caption).foregroundColor(.secondary)
                    }
                }
                Divider()
                Text("来源 Top10").font(.headline)
                ForEach(stats.topSources, id: \.name) { entry in
                    HStack {
                        Text(entry.name).font(.caption).lineLimit(1)
                        Spacer()
                        Text("\(entry.count)").font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            .padding(18)
        }
        .frame(width: 400, height: 430)
        .onAppear { stats = (try? store.stats()) ?? StoreStats() }
    }

    private func card(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 18, weight: .bold))
            Text(title).font(.caption2).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.gray.opacity(0.12)).cornerRadius(8)
    }
}
