import AppKit
import SwiftUI

/// 全局视觉主题：晴空蓝强调色（与新版蓝色图标一致）+ 蓝调玻璃质感背景
enum AppTheme {
    static let accent = Color(red: 0.29, green: 0.60, blue: 1.0)
    static let accentDeep = Color(red: 0.15, green: 0.35, blue: 0.82)
    static let teal = Color(red: 0.28, green: 0.78, blue: 0.72)
    static let violet = Color(red: 0.66, green: 0.52, blue: 1.0)
    static let blue = Color(red: 0.36, green: 0.62, blue: 1.0)
    static let accentGradient = LinearGradient(gradient: Gradient(colors: [accent, accentDeep]),
                                               startPoint: .topLeading, endPoint: .bottomTrailing)

    static func background(_ scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(gradient: Gradient(colors: [Color(red: 0.085, green: 0.115, blue: 0.18),
                                                              Color(red: 0.045, green: 0.06, blue: 0.11)]),
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(gradient: Gradient(colors: [Color(red: 0.965, green: 0.978, blue: 0.995),
                                                          Color(red: 0.915, green: 0.94, blue: 0.985)]),
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72)
    }

    static func cardStroke(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    static func kindColor(_ kind: ItemKind) -> Color {
        switch kind {
        case .text: return blue
        case .link: return teal
        case .image: return violet
        case .file: return accentDeep
        }
    }

    static func kindSymbol(_ kind: ItemKind) -> String {
        switch kind {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

/// 应用来源图标缓存（按 bundle id 查可执行文件并取图标）
final class SourceIconCache {
    static let shared = SourceIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(bundle: String) -> NSImage? {
        guard !bundle.isEmpty, bundle != "manual" else { return nil }
        if let cached = cache[bundle] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 28, height: 28)
        cache[bundle] = img
        return img
    }
}

/// 面板数据模型
final class PanelModel: ObservableObject {
    @Published var items: [ClipboardItem] = []
    @Published var query = ""
    @Published var kindFilter: FilterKind = .all
    @Published var boardFilter: String?
    @Published var boards: [String] = []
    @Published var selectedID: String?
    @Published var multiMode = false
    @Published var multiSelected: Set<String> = []
    @Published var paused = false
    @Published var toast: String?
    /// 防抖定时器
    var debounceTimer: Timer?
}

/// 搜索框 — NSViewRepresentable 包装 NSTextField，确保在无边框面板中正常工作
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
        field.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        field.textColor = NSColor.labelColor
        field.placeholderString = "搜索内容、来源或分组…"
        field.focusRingType = .none
        field.delegate = context.coordinator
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

/// 条目行（新版左栏卡片）
struct ItemRowView: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let isMultiSelected: Bool
    let multiMode: Bool
    let controller: PanelController?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            leadingVisual
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    Text(item.sourceApp.isEmpty ? "未知来源" : item.sourceApp)
                        .font(.system(size: 10.5))
                        .foregroundColor(.primary.opacity(0.48))
                    Circle().fill(Color.primary.opacity(0.2)).frame(width: 3, height: 3)
                    Text(relativeTime(item.createdAt))
                        .font(.system(size: 10.5))
                        .foregroundColor(.primary.opacity(0.48))
                    if !item.board.isEmpty {
                        Text(item.board)
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(AppTheme.accent.opacity(0.18)))
                            .foregroundColor(AppTheme.accent)
                    }
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundColor(AppTheme.accent)
                    }
                }
            }
            Spacer(minLength: 4)
            if multiMode {
                Image(systemName: isMultiSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundColor(isMultiSelected ? AppTheme.accent : .primary.opacity(0.25))
            } else if index < 9 {
                Text("\(index + 1)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.primary.opacity(0.25))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isSelected
                      ? AppTheme.accent.opacity(0.16)
                      : (isHovered ? Color.primary.opacity(0.055) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(isSelected ? AppTheme.accent.opacity(0.42) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .transition(.opacity)
        .onTapGesture { controller?.rowTapped(item: item) }
        .onTapGesture(count: 2) { controller?.pasteItem(item) }
        .onDrag { controller?.dragProvider(for: item) ?? NSItemProvider() }
        .contextMenu { itemMenu }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    @ViewBuilder private var leadingVisual: some View {
        if item.kind == .image, let data = item.thumbnailData ?? item.imageData, let nsImg = NSImage(data: data) {
            Image(nsImage: nsImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 36)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .onTapGesture(count: 2) { controller?.showImagePreview(item) }
        } else if let appIcon = SourceIconCache.shared.icon(bundle: item.sourceBundle) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 32, height: 32)
                Circle()
                    .fill(AppTheme.kindColor(item.kind))
                    .frame(width: 13, height: 13)
                    .overlay(
                        Image(systemName: AppTheme.kindSymbol(item.kind))
                            .font(.system(size: 6.5, weight: .bold))
                            .foregroundColor(.white)
                    )
                    .offset(x: 3, y: 3)
            }
            .frame(width: 36, height: 36)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(AppTheme.kindColor(item.kind).opacity(0.16))
                Image(systemName: AppTheme.kindSymbol(item.kind))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.kindColor(item.kind))
            }
            .frame(width: 36, height: 36)
        }
    }

    @ViewBuilder private var itemMenu: some View {
        Group {
            Button("复制") { controller?.copyItem(item) }
            if item.kind == .link {
                Button("在浏览器中打开") { controller?.openLink(item) }
            }
            if item.kind != .image {
                Button("编辑文本…（⌘E）") { controller?.editItem(item) }
            }
            Button(item.pinned ? "取消收藏（⌘P）" : "收藏（⌘P）") { controller?.pinItem(item) }
        }
        Divider()
        Group {
            Button("查看完整内容…") { controller?.showFullText(item) }
            Button("移动到分组…") { controller?.moveItemToBoard(item) }
            Button("重命名…（⌘R）") { controller?.renameItem(item) }
            if item.kind == .image {
                Button("提取文字到剪贴板（⌘O）") { controller?.extractTextToClipboard(item) }
                Button("全屏查看") { controller?.showImagePreview(item) }
                Button("保存图片…") { controller?.saveImage(item) }
            }
        }
        if !item.sourceBundle.isEmpty && item.sourceBundle != "manual" {
            Divider()
            Button("忽略来源「\(item.sourceApp)」") { controller?.ignoreSource(item) }
        }
        Divider()
        Button("删除（⌘⌫）") { controller?.deleteItem(item) }
    }
}

/// 主面板：左侧历史列表 + 右侧详情预览的双栏布局
struct PanelView: View {
    weak var controller: PanelController?
    @ObservedObject var model: PanelModel
    @Environment(\.colorScheme) private var colorScheme

    private var selectedItem: ClipboardItem? {
        guard let id = model.selectedID else { return nil }
        return model.items.first { $0.id == id }
    }

    var body: some View {
        ZStack {
            AppTheme.background(colorScheme).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if model.paused { pauseBanner }
                Divider().background(Color.primary.opacity(0.07))
                HStack(spacing: 0) {
                    leftColumn
                        .frame(width: 390)
                    Divider().background(Color.primary.opacity(0.07))
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider().background(Color.primary.opacity(0.07))
                footerBar
            }
            toastOverlay
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    // MARK: - 顶栏（品牌 + 搜索 + 过滤器 + 分组）

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AppTheme.accentGradient)
                        .frame(width: 30, height: 30)
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("剪贴簿")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.primary)
                    Text("历史 · 搜索 · 一键粘贴")
                        .font(.system(size: 9.5))
                        .foregroundColor(.primary.opacity(0.42))
                }
                Spacer()
                if model.paused {
                    badge("已暂停", systemImage: "pause.circle.fill", color: .orange)
                }
                if controller?.isPreviewVisible == true {
                    badge("查看中", systemImage: "eye.fill", color: AppTheme.teal)
                }
                Button(action: { controller?.startScreenshot() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("截图")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(AppTheme.accent)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(AppTheme.accent.opacity(0.14)))
                }
                .buttonStyle(PlainButtonStyle())
                .help("框选屏幕区域截图，自动复制并加入历史（快捷键可在设置自定义）")
                boardMenu
            }
            searchBar
            filterBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func badge(_ text: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage).font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary.opacity(0.42))
            SearchField(text: $model.query) { _ in controller?.scheduleReload() }
                .frame(maxWidth: .infinity)
            if !model.query.isEmpty {
                Button(action: {
                    controller?.clearSearch()
                    controller?.focusSearch()
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.primary.opacity(0.35))
                }
                .buttonStyle(PlainButtonStyle())
                .help("清除搜索")
            }
            Text("⌘F")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundColor(.primary.opacity(0.3))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AppTheme.card(colorScheme))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(AppTheme.cardStroke(colorScheme), lineWidth: 1))
        )
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(FilterKind.allCases, id: \.rawValue) { f in
                    Button(action: { controller?.setFilter(f) }) {
                        HStack(spacing: 4) {
                            Image(systemName: filterSymbol(f))
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(f.label)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(model.kindFilter == f ? .white : .primary.opacity(0.55))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(
                            Group {
                                if model.kindFilter == f {
                                    Capsule().fill(AppTheme.accentGradient)
                                } else {
                                    Capsule().fill(Color.primary.opacity(0.06))
                                }
                            }
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                    .animation(.easeOut(duration: 0.12), value: model.kindFilter)
                }
            }
        }
    }

    private func filterSymbol(_ f: FilterKind) -> String {
        switch f {
        case .all: return "square.grid.2x2"
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .pinned: return "pin"
        case .file: return "doc"
        }
    }

    private var boardMenu: some View {
        Menu {
            Button("全部分组") { controller?.setBoardFilter(nil) }
            if !model.boards.isEmpty {
                Divider()
                ForEach(model.boards, id: \.self) { b in
                    Button(b) { controller?.setBoardFilter(b) }
                }
            }
            Divider()
            Button("新建文本项…（⌘N）") { controller?.newTextItem() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 10, weight: .semibold))
                Text(model.boardFilter ?? "全部分组")
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(model.boardFilter == nil ? .primary.opacity(0.55) : AppTheme.accent)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(AppTheme.card(colorScheme)))
            .overlay(Capsule().stroke(AppTheme.cardStroke(colorScheme), lineWidth: 1))
        }
        .fixedSize()
    }

    private var pauseBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pause.circle.fill").font(.system(size: 11))
            Text("已暂停记录 — ⌘T 恢复").font(.system(size: 11, weight: .semibold))
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(LinearGradient(gradient: Gradient(colors: [Color.orange.opacity(0.9), Color.red.opacity(0.8)]),
                                   startPoint: .leading, endPoint: .trailing))
    }

    // MARK: - 左栏列表

    private var leftColumn: some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                emptyView
            } else {
                list
            }
        }
    }

    private var emptyView: some View {
        let hasQuery = !model.query.trimmingCharacters(in: .whitespaces).isEmpty
        let hasFilter = model.kindFilter != .all || model.boardFilter != nil
        return VStack(spacing: 12) {
            ZStack {
                Circle().fill(AppTheme.accent.opacity(0.1)).frame(width: 64, height: 64)
                Image(systemName: hasQuery || hasFilter ? "magnifyingglass" : "tray")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(AppTheme.accent.opacity(0.8))
            }
            if hasQuery {
                Text("未找到匹配记录")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.68))
                Text("试试其他关键词，或清除搜索条件")
                    .font(.system(size: 11))
                    .foregroundColor(.primary.opacity(0.4))
                Button("清除搜索") { controller?.clearSearch() }
                    .buttonStyle(PillButtonStyle(isSelected: true))
            } else if hasFilter {
                Text("当前条件下暂无记录")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.68))
                Button("查看全部") {
                    controller?.setFilter(.all)
                    controller?.setBoardFilter(nil)
                }
                .buttonStyle(PillButtonStyle(isSelected: true))
            } else {
                Text("还没有剪贴板记录")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.68))
                Text("复制文本、链接、图片或文件后会自动出现在这里")
                    .font(.system(size: 11))
                    .foregroundColor(.primary.opacity(0.4))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    // 预先枚举下标，避免每行再做一次 O(n) 的 firstIndex 查找
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { idx, item in
                        ItemRowView(item: item, index: idx,
                                    isSelected: model.selectedID == item.id,
                                    isMultiSelected: model.multiSelected.contains(item.id),
                                    multiMode: model.multiMode,
                                    controller: controller)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
            }
            .onChange(of: model.selectedID) { id in
                if let id = id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    // MARK: - 右栏详情

    @ViewBuilder private var detailPane: some View {
        if let item = selectedItem {
            detailContent(item)
        } else {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(AppTheme.accent.opacity(0.08))
                        .frame(width: 82, height: 82)
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 30, weight: .light))
                        .foregroundColor(AppTheme.accent.opacity(0.65))
                }
                Text("选择一条记录查看详情")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.55))
                Text("支持双击粘贴、拖拽到其他应用、全屏查看图片")
                    .font(.system(size: 11))
                    .foregroundColor(.primary.opacity(0.36))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func detailContent(_ item: ClipboardItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标题行
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AppTheme.kindColor(item.kind).opacity(0.16))
                        .frame(width: 26, height: 26)
                    Image(systemName: AppTheme.kindSymbol(item.kind))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.kindColor(item.kind))
                }
                Text(item.displayName.isEmpty ? item.kind.label : item.displayName)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Button(action: { controller?.pinItem(item) }) {
                    Image(systemName: item.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(item.pinned ? AppTheme.accent : .primary.opacity(0.45))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(PlainButtonStyle())
                .help(item.pinned ? "取消收藏" : "收藏")
            }

            // 元信息
            HStack(spacing: 8) {
                metaChip(icon: "app", text: item.sourceApp.isEmpty ? "未知来源" : item.sourceApp)
                metaChip(icon: "clock", text: relativeTime(item.createdAt))
                if !item.board.isEmpty {
                    metaChip(icon: "square.stack.3d.up", text: item.board)
                }
                if !item.richType.isEmpty {
                    metaChip(icon: "textformat", text: "富文本")
                }
            }

            // 内容预览卡片
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if item.kind == .image {
                        imagePreviewCard(item)
                        if !item.ocrText.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("识别文字")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(AppTheme.violet)
                                Text(item.ocrText)
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.primary.opacity(0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.violet.opacity(0.08)))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.kind == .file ? "文件路径" : "内容预览")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.primary.opacity(0.4))
                            Text(item.detailText)
                                .font(.system(size: 13))
                                .foregroundColor(.primary.opacity(0.9))
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(AppTheme.card(colorScheme))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(AppTheme.cardStroke(colorScheme), lineWidth: 1))
                        )
                    }
                }
            }
            .frame(maxHeight: .infinity)

            // 操作按钮区：最高优先级是复制，双击/回车仍可粘贴
            HStack(spacing: 8) {
                Button(action: { controller?.copyItem(item) }) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc.fill").font(.system(size: 11.5, weight: .semibold))
                        Text("复制").font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.accentGradient))
                }
                .buttonStyle(PlainButtonStyle())

                if item.kind == .link {
                    detailButton("打开", icon: "safari") { controller?.openLink(item) }
                }
                if item.kind == .image {
                    detailButton("全屏", icon: "arrow.up.left.and.arrow.down.right") { controller?.showImagePreview(item) }
                    detailButton("保存", icon: "square.and.arrow.down") { controller?.saveImage(item) }
                    detailButton("识别", icon: "text.viewfinder") { controller?.extractTextToClipboard(item) }
                } else {
                    detailButton("编辑", icon: "pencil") { controller?.editItem(item) }
                }
                detailButton("全文", icon: "doc.text") { controller?.showFullText(item) }
            }
        }
        .padding(16)
    }

    private func metaChip(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 8.5, weight: .medium))
            Text(text).font(.system(size: 10)).lineLimit(1)
        }
        .foregroundColor(.primary.opacity(0.5))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
    }

    private func detailButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 9.5, weight: .medium))
            }
            .foregroundColor(.primary.opacity(0.72))
            .frame(width: 48, height: 40)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(PlainButtonStyle())
        .help(title)
    }

    private func imagePreviewCard(_ item: ClipboardItem) -> some View {
        VStack(spacing: 8) {
            if let data = item.thumbnailData ?? item.imageData, let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 230)
                    .cornerRadius(10)
                    .onTapGesture(count: 2) { controller?.showImagePreview(item) }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(AppTheme.violet.opacity(0.08))
                    Image(systemName: "photo")
                        .font(.system(size: 34, weight: .light))
                        .foregroundColor(AppTheme.violet.opacity(0.65))
                }
                .frame(height: 180)
            }
            HStack(spacing: 8) {
                Text("\(item.imageWidth) × \(item.imageHeight)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.primary.opacity(0.45))
                Spacer()
                Button("全屏查看") { controller?.showImagePreview(item) }
                    .buttonStyle(PillButtonStyle(isSelected: false))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.card(colorScheme))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.cardStroke(colorScheme), lineWidth: 1))
        )
    }

    // MARK: - 底栏

    private var footerBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 10))
                Text(model.multiMode
                     ? "已选 \(model.multiSelected.count) / \(model.items.count) 项"
                     : "\(model.items.count) 项")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(.primary.opacity(0.42))

            Spacer()

            HStack(spacing: 3) {
                FooterButton(icon: model.multiMode ? "checkmark.square.fill" : "square.on.square",
                             tip: "多选", action: { controller?.toggleMulti() },
                             tint: model.multiMode ? AppTheme.accent : .primary)
                FooterButton(icon: model.paused ? "play.circle.fill" : "pause.circle",
                             tip: model.paused ? "继续" : "暂停", action: { controller?.togglePause() })
                FooterButton(icon: "camera.viewfinder", tip: "区域截图（快捷键可在设置自定义）",
                             action: { controller?.startScreenshot() }, tint: AppTheme.accent)
                FooterButton(icon: "chart.bar.xaxis", tip: "统计", action: { controller?.openStats() })
                FooterButton(icon: "arrow.triangle.2.circlepath", tip: "检查更新",
                             action: { controller?.checkUpdates() }, tint: AppTheme.accent)
                FooterButton(icon: "gearshape", tip: "设置", action: { controller?.openSettings() })
                FooterButton(icon: "power", tip: "退出", action: { controller?.quitApp() }, tint: .red)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var toastOverlay: some View {
        Group {
            if let toast = model.toast {
                Text(toast)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Capsule().fill(Color.black.opacity(0.82)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.25), radius: 10, y: 4)
                    .padding(.bottom, 46)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .animation(.easeOut(duration: 0.15), value: model.toast)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}

// MARK: - 按钮样式

struct PillButtonStyle: ButtonStyle {
    let isSelected: Bool
    var fillsWidth = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(isSelected ? .white : .primary.opacity(0.6))
            .padding(.horizontal, fillsWidth ? 0 : 11)
            .padding(.vertical, 5)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background(
                Group {
                    if isSelected {
                        Capsule().fill(AppTheme.accentGradient)
                    } else {
                        Capsule().fill(Color.primary.opacity(0.07))
                    }
                }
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
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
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
    let cal = Calendar.current
    if cal.component(.year, from: d) == cal.component(.year, from: Date()) {
        f.dateFormat = "MM-dd"
    } else {
        f.dateFormat = "yyyy-MM-dd"
    }
    return f.string(from: d)
}
