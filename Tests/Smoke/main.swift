import Darwin
import Foundation

setvbuf(stdout, nil, _IONBF, 0)  // 无缓冲输出，崩溃时保留现场

print("========================================")
print(" 剪贴簿 · 冒烟测试（真实 NSPasteboard 端到端）")
print("========================================")
TestContext.run("剪贴板监听端到端（文本/去重/图片）", suiteClipboardListenerSmoke)
TestContext.run("OCR 中文识别准确性", suiteOCRChineseSmoke)
TestContext.run("空剪贴板不产生记录", suiteEmptyPasteboardSmoke)
TestContext.run("暂停时监听不记录", suitePausedSmoke)
TestContext.run("文件与富文本粘贴端到端", suiteFilesAndRichTextSmoke)
exit(Int32(TestContext.summary()))
