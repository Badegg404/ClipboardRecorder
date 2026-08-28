import Darwin
import Foundation

setvbuf(stdout, nil, _IONBF, 0)  // 无缓冲输出，崩溃时保留现场

print("========================================")
print(" 剪贴板记录器 · 逻辑测试（存储/去重/搜索/过滤/排序/清理/隐私）")
print("========================================")
TestContext.run("历史存储 CRUD（增删改查）", suiteStoreCRUD)
TestContext.run("去重与置顶", suiteDedup)
TestContext.run("搜索（OCR/名称/通配符转义）", suiteSearch)
TestContext.run("类型过滤与排序", suiteFilterSort)
TestContext.run("收藏与统计", suitePinnedStats)
TestContext.run("自动清理（时间 + 条数）", suiteRetention)
TestContext.run("监听捕获与去重", suiteHistoryCapture)
TestContext.run("隐私：忽略来源 app", suiteIgnore)
TestContext.run("暂停与手动新建", suitePauseManual)
TestContext.run("入库时自动清理策略", suiteRetentionInConsider)
TestContext.run("链接识别/指纹/版本比较", suiteLinkFnv)
TestContext.run("设置读写", suiteSettingsRoundtrip)
TestContext.run("更新清单解析（sha256 必填）", suiteUpdaterManifest)
TestContext.run("敏感内容保护检测", suiteSensitiveText)
exit(Int32(TestContext.summary()))
