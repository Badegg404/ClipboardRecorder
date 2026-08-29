import AppKit
import Vision

/// 系统 Vision 框架 OCR：识别图片文字。
/// - 自动读取并传递 EXIF 方向（竖图/带方向的照片识别正确）
/// - 识别语言跟随系统：中文环境优先 zh-Hans，否则英文优先（修复中文识别乱码）
enum OCR {
    static func recognizeText(in imageData: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        // EXIF 方向：读取原图方向并交给 Vision 处理，避免竖图文字识别错乱
        var orientation: CGImagePropertyOrientation = .up
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let raw = props[kCGImagePropertyOrientation] as? UInt32,
           let o = CGImagePropertyOrientation(rawValue: raw) {
            orientation = o
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // 识别语言跟随系统：直接设置，不依赖 supportedRecognitionLanguages——
        // 该接口在部分系统上只返回 en-US（即使中文模型可用），按它过滤会把 zh-Hans 滤掉导致中文识别乱码
        let zhPreferred = Locale.preferredLanguages.contains { $0.hasPrefix("zh") }
        request.recognitionLanguages = zhPreferred
            ? ["zh-Hans", "zh-Hant", "en-US"]
            : ["en-US", "zh-Hans"]
        let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        let lines = (request.results as? [VNRecognizedTextObservation] ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}