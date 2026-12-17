import AppKit
import SwiftUI

/// 微信式全屏图片查看器模型：负责缩放/平移状态
final class ImagePreviewModel: ObservableObject {
    let image: NSImage
    let imageSize: CGSize
    let onClose: () -> Void

    @Published var dismissing = false
    @Published var scale: CGFloat = 1.0
    @Published var offset: CGSize = .zero
    /// OCR 状态：idle 未识别 / working 识别中 / done(文本) 已识别
    @Published var ocrState: OCRPreviewState = .idle

    /// 来源条目（全屏查看器提供 OCR 上下文：识别/复制）
    var item: ClipboardItem?
    /// 异步提词请求：参数为（条目，是否强制重新识别）；completion 在主线程回传文本（nil = 无文字）
    var onOCRRequest: ((ClipboardItem, Bool, @escaping (String?) -> Void) -> Void)?
    /// 复制提取文字（直接回传当前展示的识别结果，避免依赖旧的 item 缓存）
    var onCopyOCR: ((String) -> Void)?

    enum OCRPreviewState: Equatable {
        case idle, working, done(String)
    }

    /// 手势过程状态
    var dragging = false
    var dragStart: CGSize = .zero
    var pinchFirst = true
    var pinchStartScale: CGFloat = 1.0

    init(image: NSImage, onClose: @escaping () -> Void) {
        self.image = image
        // 防御：NSImage.size 在 representation 未加载时可能是 0×0，取实际位图尺寸兜底
        var sz = image.size
        if sz.width <= 0 || sz.height <= 0 {
            if let rep = image.representations.first {
                sz = NSSize(width: rep.pixelsWide > 0 ? CGFloat(rep.pixelsWide) : 512,
                            height: rep.pixelsHigh > 0 ? CGFloat(rep.pixelsHigh) : 512)
            } else {
                sz = NSSize(width: 512, height: 512)
            }
        }
        self.imageSize = sz
        self.onClose = onClose
    }

    /// 开始 OCR；force=true 时忽略缓存强制重新识别（查看器「重新识别」按钮）
    func startOCR(force: Bool = false) {
        guard let it = item, let onReq = onOCRRequest else { return }
        if !force {
            if !it.ocrText.isEmpty {                           // 已提过词：直接展示缓存
                ocrState = .done(it.ocrText)
                return
            }
            if case .done = ocrState { return }                // 已在识别完成态
        }
        if case .working = ocrState { return }                 // 识别中不重复发起
        ocrState = .working
        onReq(it, force) { [weak self] text in
            guard let self = self else { return }
            if let t = text, !t.isEmpty { self.ocrState = .done(t) }
            else { self.ocrState = .idle }
        }
    }

    func copyOCR() {
        guard case .done(let t) = ocrState, !t.isEmpty else { return }
        onCopyOCR?(t)
    }

    static func clampScale(_ s: CGFloat) -> CGFloat { min(max(s, 0.15), 8.0) }

    /// 触控板捏合缩放（以视图中心为锚）
    func zoomCentered(_ magnification: CGFloat) {
        if pinchFirst { pinchStartScale = scale; pinchFirst = false }
        scale = Self.clampScale(pinchStartScale * magnification)
    }
    func pinchEnded() { pinchFirst = true }

    /// 滚轮缩放（以指针位置为锚，微信同款手感）。p 为 SwiftUI 坐标（左上原点）
    func zoomBy(deltaY: CGFloat, anchorInSwiftUI p: CGPoint, bounds: CGSize) {
        guard abs(deltaY) > 0.01 else { return }
        let factor = 1.0 + max(-0.5, min(0.5, deltaY / 40.0))
        let old = scale
        let new = Self.clampScale(old * factor)
        guard abs(new - old) > 0.0001 else { return }
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let v = CGPoint(x: p.x - center.x, y: p.y - center.y)
        let ratio = new / old
        let newX = v.x - (v.x - offset.width) * ratio
        let newY = v.y - (v.y - offset.height) * ratio
        scale = new
        offset = clampPan(CGSize(width: newX, height: newY), in: bounds)
    }

    /// 平移边界：不放大时归零；放大后允许内容滑出边缘一部分
    func clampPan(_ proposed: CGSize, in bounds: CGSize) -> CGSize {
        guard scale > 1.001 else { return .zero }
        let content = scaledContentSize(in: bounds)
        let slackX = max((content.width - bounds.width) / 2 + 40, 40)
        let slackY = max((content.height - bounds.height) / 2 + 40, 40)
        return CGSize(width: min(max(proposed.width, -slackX), slackX),
                      height: min(max(proposed.height, -slackY), slackY))
    }

    func scaledContentSize(in bounds: CGSize) -> CGSize {
        let rect = fitRect(imageSize, in: bounds)
        return CGSize(width: rect.width * scale, height: rect.height * scale)
    }

    func dragProposed(_ translation: CGSize) -> CGSize {
        CGSize(width: dragStart.width + translation.width,
               height: dragStart.height + translation.height)
    }

    /// 双击：满屏⇄还原
    func toggleZoom(in bounds: CGSize) {
        if scale > 1.02 { scale = 1.0; offset = .zero }
        else {
            scale = 2.2
            offset = clampPan(.zero, in: bounds)
        }
    }
}

/// 图片在容器内的 fit 矩形（居中）
func fitRect(_ size: CGSize, in container: CGSize) -> CGRect {
    guard size.width > 0, size.height > 0, container.width > 0, container.height > 0 else { return .zero }
    let s = min(container.width / size.width, container.height / size.height)
    let w = size.width * s, h = size.height * s
    return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
}

/// 微信式全屏图片查看器：独立全屏窗口内容
/// 交互：单击图片/背景关闭｜Esc 关闭｜滚轮缩放（指针为锚）｜双指捏合缩放｜拖拽平移｜双击还原
struct ImagePreviewView: View {
    @ObservedObject var model: ImagePreviewModel
    @State private var appeared = false
    @State private var showHint = true

    var body: some View {
        GeometryReader { geo in
            let fit = fitRect(model.imageSize, in: geo.size)
            ZStack {
                // 暗色遮罩（点击关闭）
                Color.black
                    .opacity(model.dismissing ? 0 : 0.92)
                    .opacity(appeared ? 1 : 0)
                    .animation(.easeOut(duration: 0.18), value: model.dismissing)
                    .animation(.easeOut(duration: 0.22), value: appeared)
                    .onTapGesture(count: 1) { model.onClose() }

                // 图片
                Image(nsImage: model.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: fit.width, height: fit.height)
                    .scaleEffect(model.scale)
                    .offset(model.offset)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .opacity(model.dismissing ? 0 : (appeared ? 1 : 0))
                    .scaleEffect(model.dismissing ? 0.88 : (appeared ? 1 : 0.88))
                    .animation(.easeOut(duration: 0.18), value: model.dismissing)
                    .animation(.easeOut(duration: 0.22), value: appeared)
                    .contentShape(Rectangle())
                    .gesture(tapGesture(in: geo.size))
                    .simultaneousGesture(dragGesture(in: geo.size))
                    .simultaneousGesture(magnifyGesture(in: geo.size))

                // OCR 工具条：识别文字 / 复制文字（微信式查看场景下的提词入口）
                if model.item != nil {
                    VStack(spacing: 8) {
                        if case .working = model.ocrState {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在识别文字…").font(.system(size: 12)).foregroundColor(.white.opacity(0.85))
                            }
                        } else if case .done(let t) = model.ocrState, !t.isEmpty {
                            Text("已识别 \(t.components(separatedBy: .newlines).count) 行")
                                .font(.system(size: 11)).foregroundColor(.white.opacity(0.55))
                            HStack(spacing: 8) {
                                PreviewToolButton(icon: "doc.on.clipboard", title: "复制文字") { model.copyOCR() }
                                PreviewToolButton(icon: "arrow.clockwise", title: "重新识别") {
                                    model.startOCR(force: true)
                                }
                            }
                        } else {
                            PreviewToolButton(icon: "text.viewfinder", title: "识别图片中的文字") { model.startOCR() }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }

                // 短暂操作提示
                if showHint {
                    Text("点击任意处关闭 · 滚轮 / 捏合缩放 · 双击还原")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.1)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 18)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                withAnimation(.easeOut(duration: 0.22)) { appeared = true }
                withAnimation(.easeOut(duration: 0.4).delay(2.0)) { showHint = false }
            }
            .onExitCommand { model.onClose() }
        }
    }

    /// 单击关闭 / 双击缩放：用互斥手势保证双击不会先触发单击关闭
    private func tapGesture(in size: CGSize) -> some Gesture {
        TapGesture(count: 2)
            .onEnded { withAnimation(.easeOut(duration: 0.18)) { model.toggleZoom(in: size) } }
            .exclusively(before: TapGesture(count: 1).onEnded { model.onClose() })
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if !model.dragging {
                    model.dragging = true
                    model.dragStart = model.offset
                }
                let proposed = model.dragProposed(v.translation)
                withAnimation(.linear(duration: 0.01)) {
                    model.offset = model.clampPan(proposed, in: size)
                }
            }
            .onEnded { _ in
                model.dragging = false
                model.offset = model.clampPan(model.offset, in: size)
            }
    }

    private func magnifyGesture(in size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { m in model.zoomCentered(m) }
            .onEnded { m in
                model.zoomCentered(m)
                model.pinchEnded()
                model.offset = model.clampPan(model.offset, in: size)
            }
    }
}

/// 全屏查看器底部工具按钮：深色半透胶囊（图标 + 短文案，hover 提亮）
private struct PreviewToolButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(hovered ? .white : .white.opacity(0.85))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(hovered ? Color.white.opacity(0.24) : Color.white.opacity(0.12)))
            .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hovered = $0 }
    }
}
