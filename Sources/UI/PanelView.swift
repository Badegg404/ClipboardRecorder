import AppKit
import SwiftUI

/// 面板数据模型
final class PanelModel: ObservableObject {
    @Published var items: [ClipboardItem] = []
    @Published var query = ""
    @Published var kindFilter: FilterKind = .all
    @Published var selectedID: String?
    @Published var multiMode = false
    @Published var multiSelected: Set<String> = []
    @Published var paused = false
    @Published var toast: String?
    @Published var compact = false
    /// 防抖定时器
    var debounceTimer: Timer?
}

/// 搜索框 — 用 NSViewRepresentable 包装 NSTextField，确保在 borderless 面板中正常工作
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let onTextChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.font = NSFont.systemFont(ofSize: 13)
        field.textColor = NSColor.labelColor
        field.placeholderString = "搜索…"
        field.focusRingType = .none
        field.delegate = context.coordinator
        field.bezelStyle = .roundedBezel
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text && !context.coordinator.isEditing {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField
        var isEditing = false

        init(parent: SearchField) { self.parent = parent }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            isEditing = true
            parent.text = field.stringValue
            parent.onTextChange(field.stringValue)
            isEditing = false
        }
    }
}

/// 条目行
struct ItemRowView: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let isMultiSelected: Bool
    let multiMode: Bool
    let compact: Bool
    let controller: PanelController?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            if item.kind == .image, let data = item.imageData, let nsImg = NSImage(data: data) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .cornerRadius(5)
                    .onTapGesture(count: 2) { controller?.showImagePreview(item) }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(kindColor(item.kind).opacity(0.15))
                        .frame(width: 28, height: 28)
                    Image(systemName: item.kind == .image ? "photo" : (item.kind == .link ? "link" : "doc.text"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(kindColor(item.kind))
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(compact ? 1 : 2)
                    .truncationMode(.tail)
                if !compact {
                    HStack(spacing: 5) {
                        Text(item.sourceApp.isEmpty ? "未知来源" : item.sourceApp)
                            .font(.system(size: 10.5))
                            .foregroundColor(.primary.opacity(0.45))
                        Circle().fill(Color.primary.opacity(0.2)).frame(width: 3, height: 3)
                        Text(relativeTime(item.createdAt))
                            .font(.system(size: 10.5))
                            .foregroundColor(.primary.opacity(0.45))
                        if item.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8))
                                .foregroundColor(Color.orange.opacity(0.8))
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if index < 9 && !compact {
                Text(String(index + 1))
                    .font(.system(size: 10, weight: .light, design: .monospaced))
                    .foregroundColor(.primary.opacity(0.2))
            }
            if multiMode {
                Image(systemName: isMultiSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundColor(isMultiSelected ? .accentColor : .primary.opacity(0.25))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 4 : 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isSelected
                    ? Color.accentColor.opacity(0.2)
                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .transition(.opacity)
        .onTapGesture { controller?.rowTapped(item: item) }
        .onTapGesture(count: 2) { controller?.pasteItem(item) }
        .contextMenu { itemMenu }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func kindColor(_ kind: ItemKind) -> Color {
        switch kind {
        case .text: return .blue
        case .link: return .green
        case .image: return .purple
        }
    }

    @ViewBuilder private var itemMenu: some View {
        Button("复制到剪贴板") { controller?.copyItem(item) }
        if item.kind != .image {
            Button("编辑文本…（⌘E）") { controller?.editItem(item) }
        }
        Button(item.pinned ? "取消收藏（⌘P）" : "收藏（⌘P）") { controller?.pinItem(item) }
        Divider()
        Button("粘贴") { controller?.pasteItem(item) }
        Button("重命名…（⌘R）") { controller?.renameItem(item) }
        if item.kind == .image {
            Button("提取文字到剪贴板（⌘O）") { controller?.extractTextToClipboard(item) }
        }
        if !item.sourceBundle.isEmpty {
            Divider()
            Button("忽略来源「\(item.sourceApp)」") { controller?.ignoreSource(item) }
        }
        Divider()
        Button("删除（⌘⌫）") { controller?.deleteItem(item) }
    }
}

/// 主面板
struct PanelView: View {
    weak var controller: PanelController?
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(Color.primary.opacity(0.08))
            if model.paused {
                HStack {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 11))
                    Text("已暂停记录 — ⌘T 恢复")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.85))
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.easeOut(duration: 0.2), value: model.paused)
            }
            if model.items.isEmpty {
                emptyView
            } else {
                list
            }
            Divider().background(Color.primary.opacity(0.08))
            footer
        }
        .overlay(
            Group {
                if let toast = model.toast {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.85)))
                        .padding(.bottom, 36)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .animation(.easeOut(duration: 0.15), value: model.toast)
                }
            },
            alignment: .bottom
        )
    }

    private var header: some View {
        // 两行布局：搜索框独占首行，五个过滤胶囊等宽均分第二行（选中/未选中字重一致，宽度恒定不跳动）
        VStack(spacing: 8) {
            SearchField(text: $model.query) { _ in controller?.scheduleReload() }
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                ForEach(FilterKind.allCases, id: \.rawValue) { f in
                    Button(f.label) { controller?.setFilter(f) }
                        .buttonStyle(PillButtonStyle(isSelected: model.kindFilter == f, fillsWidth: true))
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    /// 三态空状态：无数据 / 搜索无结果 / 过滤无结果（各自给出可执行的下一步）
    private var emptyView: some View {
        let hasQuery = !model.query.trimmingCharacters(in: .whitespaces).isEmpty
        let hasOtherFilter = model.kindFilter != .all
        return VStack(spacing: 10) {
            Image(systemName: hasQuery || hasOtherFilter ? "magnifyingglass" : "tray")
                .font(.system(size: 28))
                .foregroundColor(.primary.opacity(0.2))
            if hasQuery {
                Text("未找到与「\(model.query)」匹配的记录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button("清除搜索") { controller?.clearSearch() }
                    .buttonStyle(PillButtonStyle(isSelected: false))
            } else if hasOtherFilter {
                Text("当前过滤条件下暂无记录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary.opacity(0.5))
                Button("查看全部") { controller?.setFilter(.all) }
                    .buttonStyle(PillButtonStyle(isSelected: false))
            } else {
                Text("暂无记录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary.opacity(0.5))
                Text("复制文本、链接或图片后自动出现")
                    .font(.system(size: 11))
                    .foregroundColor(.primary.opacity(0.3))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(0..<model.items.count, id: \.self) { idx in
                        let item = model.items[idx]
                        ItemRowView(item: item, index: idx,
                                    isSelected: model.selectedID == item.id,
                                    isMultiSelected: model.multiSelected.contains(item.id),
                                    multiMode: model.multiMode, compact: model.compact,
                                    controller: controller)
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .onChange(of: model.selectedID) { id in
                if let id = id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 10))
                Text("\(model.items.count) 项")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(.primary.opacity(0.4))

            Spacer()

            HStack(spacing: 2) {
                FooterButton(icon: model.multiMode ? "checkmark.square" : "square.on.square",
                             tip: "多选", action: { controller?.toggleMulti() })
                FooterButton(icon: model.paused ? "play.circle" : "pause.circle",
                             tip: model.paused ? "继续" : "暂停", action: { controller?.togglePause() })
                FooterButton(icon: "chart.bar", tip: "统计", action: { controller?.openStats() })
                FooterButton(icon: "gearshape", tip: "设置", action: { controller?.openSettings() })
                FooterButton(icon: "xmark.square", tip: "退出", action: { controller?.quitApp() },
                             tint: .red)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

// MARK: - 按钮样式

/// 药丸形过滤按钮
/// 字重恒为 regular：选中用「白字 + accent 底」，未选中用「灰字 + 浅灰底」，宽度不随选中态变化
struct PillButtonStyle: ButtonStyle {
    let isSelected: Bool
    /// fillsWidth=true 时撑满父容器（过滤胶囊等宽）；false 时贴内容宽度（空状态小按钮）
    var fillsWidth = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .regular))
            .foregroundColor(isSelected ? .primary : .primary.opacity(0.5))
            .padding(.horizontal, fillsWidth ? 0 : 10)
            .padding(.vertical, 4)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isSelected)
    }
}

/// 底部图标按钮
struct FooterButton: View {
    let icon: String
    let tip: String
    let action: () -> Void
    var tint: Color = .primary

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(hovered ? tint : tint.opacity(0.5))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? tint.opacity(0.12) : Color.clear)
                )
        }
        .buttonStyle(PlainButtonStyle())
        .animation(.easeOut(duration: 0.12), value: hovered)
        .onHover { hovered = $0 }
        .help(tip)
    }
}

/// 相对时间
func relativeTime(_ t: Double) -> String {
    let d = Date(timeIntervalSince1970: t)
    let secs = Date().timeIntervalSince(d)
    if secs < 60 { return "刚刚" }
    if secs < 3600 { return "\(Int(secs / 60)) 分钟前" }
    if secs < 86400 { return "\(Int(secs / 3600)) 小时前" }
    if secs < 86400 * 7 { return "\(Int(secs / 86400)) 天前" }
    let f = DateFormatter()
    f.dateFormat = "MM-dd"
    return f.string(from: d)
}