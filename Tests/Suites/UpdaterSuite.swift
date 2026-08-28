import Foundation

/// 更新清单解析（纯逻辑，不触网）
func suiteUpdaterManifest() throws {
    let good = Data("""
    {"version":"1.1.0","url":"https://example.com/CR-1.1.0.zip","sha256":"abc123","notes":"修复搜索","minOS":"13.0"}
    """.utf8)
    let m = Updater.parseManifest(good)
    try assertNotNil(m, "合法清单应解析成功")
    try assertEqual(m?.version, "1.1.0")
    try assertEqual(m?.sha256, "abc123")
    try assertEqual(m?.notes, "修复搜索")
    try assertEqual(m?.minOS, "13.0")

    // sha256 缺失 → fail closed（拒绝安装的前提是清单必须带校验值）
    let noSha = Data("""
    {"version":"1.1.0","url":"https://example.com/CR-1.1.0.zip"}
    """.utf8)
    try assertNil(Updater.parseManifest(noSha), "缺 sha256 视为无效清单")

    // sha256 为空串 → 同样无效
    let emptySha = Data("""
    {"version":"1.1.0","url":"https://example.com/CR-1.1.0.zip","sha256":""}
    """.utf8)
    try assertNil(Updater.parseManifest(emptySha), "空 sha256 视为无效清单")

    // 坏 JSON / 缺字段 / 非法 url → nil
    try assertNil(Updater.parseManifest(Data("not json".utf8)), "坏 JSON")
    try assertNil(Updater.parseManifest(Data(#"{"version":"1.0"}"#.utf8)), "缺 url")
    try assertNil(Updater.parseManifest(Data(#"{"url":"https://x.com/z.zip","sha256":"s"}"#.utf8)), "缺 version")

    // notes / minOS 可缺省
    let minimal = Data("""
    {"version":"2.0","url":"https://example.com/CR-2.0.zip","sha256":"s"}
    """.utf8)
    let mm = Updater.parseManifest(minimal)
    try assertNotNil(mm, "最小合法清单")
    try assertEqual(mm?.notes, "")
    try assertEqual(mm?.minOS, "")
}

/// 敏感内容保护检测（私钥 / AWS 密钥 / 银行卡 / SSN）
func suiteSensitiveText() throws {
    try assertTrue(isSensitiveText("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA..."), "RSA 私钥块")
    try assertTrue(isSensitiveText("ssh 私钥:\n-----BEGIN OPENSSH PRIVATE KEY-----"), "OPENSSH 私钥")
    try assertTrue(isSensitiveText("key=AKIAIOSFODNN7EXAMPLE"), "AWS 访问密钥 AKIA")
    try assertTrue(isSensitiveText("token ghp_abcDEF0123456789"), "GitHub PAT")
    try assertTrue(isSensitiveText("卡号 6222 0212 3456 7890 125"), "19 位银行卡（空格分组）")
    try assertTrue(isSensitiveText("SSN 123-45-6789"), "美国 SSN")
    try assertFalse(isSensitiveText("普通文本 12345"), "短数字不误判")
    try assertFalse(isSensitiveText("https://example.com/path?q=1"), "链接不误判")
    try assertFalse(isSensitiveText("AKIA 只有前缀不足16位"), "AKIA 长度不足不误判")
    try assertFalse(isSensitiveText(""), "空串不误判")
}
