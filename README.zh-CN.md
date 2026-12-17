# 剪贴簿 ClipboardRecorder

[English](./README.md)

模仿 Paste 核心功能的 macOS 菜单栏剪贴板历史应用。Swift 原生实现，**零第三方依赖**（SwiftUI / AppKit / Foundation / SQLite3 / Vision / Carbon）。

## 功能

### 核心（MVP）
| 功能 | 说明 |
|---|---|
| 剪贴板历史 | 监听 NSPasteboard.changeCount，记录 **文本 / 链接 / 图片 / 文件（含多文件）/ 富文本（RTF·HTML）**；全局去重置顶（同一内容再次复制会刷新时间并回到最新） |
| 打开方式 | 全局快捷键 **⇧⌘V**（可在设置录制修改）；菜单栏常驻图标（左键开面板 / 右键菜单） |
| 面板 UI | 重设计的双栏悬浮窗（880×580）：左侧卡片列表 + 右侧完整内容详情/操作区；自动聚焦搜索框、默认选中第一条、打开窗口有轻动效 |
| 键盘导航 | ↑↓ 选择、回车粘贴、Esc（先清搜索/退出多选/关闭面板）、⌘F 搜索、⌘Z 撤销最近一次删除 |
| 实时搜索 + 过滤 | 名称 / 正文 / OCR 文本 / 来源 App 同时匹配（解密后内存搜索，大小写不敏感）；类型过滤：全部 / 文本 / 链接 / 图片 / 文件 / 收藏；支持按自定义分组过滤 |
| 粘贴 | 写回剪贴板 + 模拟 ⌘V（需**辅助功能权限**）；无权限自动降级为仅复制并提示授权；**粘贴后自动恢复原剪贴板**（可关） |
| 分组 Pinboards | 任意条目右键「移动到分组…」；面板顶部分组菜单筛选；收藏 ⌘P 且永不被自动清理；新建文本自动归入当前分组 |
| 隐私与安全 | 忽略指定来源 App；暂停开关；**数据库字段 AES-GCM 加密落盘**（密钥独立 0600 文件）；**打开面板时 Touch ID / 密码验证**；**退出时清空历史**；扩展敏感模式（OpenAI/GitHub/Stripe/Slack/JWT/AIza 等）；敏感跳过默认开启 |
| 自动清理 | **二选一**：按时间（1/7/30/90/180/365 天，可自定义）或 按条数（保留最新 10/20/50/100/200 条，可自定义）；收藏项永不被清理 |
| 数据迁移 | 菜单栏/设置中导出 JSON 备份（含文本、图片、富文本与分组）、导入自动去重合并 |
| 图片优化 | 捕获时生成缩略图并压缩超大图（>6MB 或边长>4096）；列表不加载大图；旧图片自动补全缩略图与 OCR |

### 二期
| 功能 | 入口 |
|---|---|
| 编辑 / 重命名 / 新建 | ⌘E 编辑文本、⌘R 重命名、⌘N 新建文本项（右键菜单同样可用） |
| OCR 图片文字提取 | 图片条目 ⌘O（或右键）用 Vision 提词；设置可开启图片自动 OCR；提取文字可搜索 |
| 快捷粘贴 | 按住 ⌘ + 数字键 1-9 粘贴列表对应项 |
| 拖拽与保存 | 列表条目可拖拽到其他应用（文本/图片/文件）；图片可保存到本地、全屏查看；链接可直接在浏览器打开 |
| 区域截图 | 面板顶部「截图」按钮：自动隐藏面板后鼠标任意框选屏幕区域，截图自动复制到系统剪贴板并作为最新内容写入历史，可立即 ⌘V 粘贴到任意应用 |
| 多选粘贴 / Paste Stack | 点击「多选」或 ⌘A 全选，⌘⏎ 按顺序逐个粘贴（间隔 0.24s） |
| 统计 | 菜单栏 → 统计：总数 / 类型分布 / 最近 7 天 / 来源 Top10 |

### 热更新（分享给他人用）
自研轻量更新器（Swift 原生，零依赖）：远程 appcast.json 版本清单 → 下载 zip → **SHA-256 校验** → 解压 → 替换 → 自动重启。详见下方「热更新配置」。

## 构建

> 本机（macOS 13+）无需 Xcode，**命令行工具链即可**：

```bash
cd ClipboardRecorder
./scripts/build.sh          # 产出 build/ClipboardRecorder.app（含图标、签名）
open build/ClipboardRecorder.app
```

有 Xcode 的机器也可直接打开本目录（Swift Package）在 Xcode 中构建运行。

## 使用说明

### 首次使用
1. 启动后菜单栏出现剪贴板图标（左键点开面板，右键出菜单）
2. **辅助功能权限**（自动粘贴必需）：
   应用内「面板 → 设置 → 辅助功能权限 → 去授权…」，或在
   系统设置 → 隐私与安全性 → 辅助功能 中勾选本应用
3. 任意应用复制内容，面板即可见；⇧⌘V 随时唤出

### 快捷键总表
| 快捷键 | 动作 |
|---|---|
| ⇧⌘V（可改） | 打开 / 关闭面板 |
| ↑ / ↓ | 选择条目 |
| ⏎ | 粘贴选中项 |
| ⌘⏎ | 按顺序粘贴多选项 |
| ⌘1-9 | 快捷粘贴列表对应项 |
| ⌘F | 聚焦搜索 |
| ⌘E / ⌘R / ⌘N | 编辑 / 重命名 / 新建 |
| ⌘P | 收藏 / 取消收藏 |
| ⌘O | OCR 提取图片文字 |
| ⌘T | 暂停 / 恢复记录 |
| ⌘A | 全选（多选粘贴） |
| ⌘⌫ | 删除选中 |
| ⌘Z | 撤销最近一次删除（搜索框为空时） |
| Esc | 关闭面板 |

## 测试

```bash
./scripts/test.sh
```

覆盖范围：
- **逻辑测试**（LogicTests）：存储增删改查、去重置顶、搜索（含 OCR/名称/通配符转义）、类型过滤、排序、收藏、统计、按时间/条数清理（含收藏豁免）、隐私忽略、暂停、手动新建、链接识别、指纹、版本比较、设置读写 —— 12 个套件
- **冒烟测试**（SmokeTests）：真实 NSPasteboard 端到端（文本捕获 / 去重 / 图片捕获与尺寸解析 / 空剪贴板无噪音 / 暂停不记录）
- **App 启动冒烟**：真实启动 .app 3 秒不崩溃

> 注：因机器只有 CommandLineTools、缺少 xctest 运行器，测试用自研轻量断言运行器（真实编译、真实执行、非零退出码），逻辑代码与 Xcode 下的 XCTest 结构一一对应。

## 下载安装（其他 Mac）

### DMG 拖拽安装（推荐给所有人）

从 [Releases 页面](https://github.com/Badegg404/ClipboardRecorder/releases/latest) 下载最新的 `ClipboardRecorder.dmg`，打开后将 App 拖入 `Applications` 文件夹。

> **首次打开**：App 为 ad-hoc 签名，Gatekeeper 会拦截。右键 app → **打开** → 再次点击 **打开** 即可（仅需一次）。

### 一键脚本安装（备选）

```bash
curl -sSL https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/scripts/download-install.sh | bash
```

### 源码构建

```bash
git clone https://github.com/Badegg404/ClipboardRecorder.git
cd ClipboardRecorder
./scripts/build.sh
open build/剪贴簿.app
```

> 若要让任何人“双击即装、零确认”，需 **Developer ID 签名 + 公证**（见 scripts/make-release.sh）。

## 在线升级（分享给家人/朋友）

已内置在线更新：默认更新地址为 `https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/appcast.json`。

### 对方首次安装（只需一次）
1. 把 `ClipboardRecorder-<版本>.zip` 或 GitHub Releases 里的安装包发给对方（AirDrop / 下载链接均可）
2. 解压后把「剪贴簿.app」拖进「应用程序」
3. 首次打开若被 Gatekeeper 拦截：右键应用 →「打开」→ 再点「打开」（仅需一次）

之后无需再传文件：应用启动时自动检查更新，菜单栏常驻期间每 3 小时也会检查一次；菜单栏或设置里点「检查更新…」可随时手动检查。发现新版本后弹窗点击「下载并安装」→ 自动下载 zip → SHA-256 校验 → 解压替换原应用 → 自动重启；目标目录可写时直接替换无需密码，不可写才弹管理员密码框。

### 发布新版本（你这边一条命令）
```bash
cd /Users/huaidan/Desktop/ClipboardRecorder
./scripts/publish.sh                    # 自动递增 patch 版本并发布
./scripts/publish.sh "修复了xxx问题"     # 带更新说明
./scripts/publish.sh minor "新增xxx"     # 递增 minor
./scripts/publish.sh 1.2.0 "更新说明"    # 指定版本号
./scripts/publish.sh --local 1.2.0 "说明" # 只本地构建 zip + appcast.json，不上传
```

`publish.sh` 会自动：递增 `VERSION`/`BUILD_NUMBER` → 构建 → 打包 zip → 计算 sha256 → 创建/更新 GitHub Release 并上传更新包 → 更新仓库根目录 `appcast.json`。

发布前需保证 GitHub Token 有效（按顺序读取 `GH_TOKEN`、`~/.dsh/github-token`、`~/.zshrc` 的 `GITHUB_TOKEN`、环境变量 `GITHUB_TOKEN`，自动选用第一个有效凭据）。

> 构建会优先使用 `~/.dsh/ClipboardRecorder.keychain-db` 中的持久自签名证书（密码/指纹分别在 `~/.dsh/clipboard-signing-password`、`~/.dsh/clipboard-signing-identity`）。这样不同版本保持相同的 designated requirement，系统录屏权限在应用更新后不会失效。请不要删除这些文件；更换电脑构建时需一并迁移。

### appcast.json 格式
```json
{
  "version": "1.0.1",
  "url": "https://.../ClipboardRecorder-1.0.1.zip",
  "sha256": "<zip 的 sha256>",   // 校验失败自动中止，防止篡改/损坏
  "notes": "更新说明",
  "minOS": "13.0"                 // 可选，低于则提示
}
```

### 分发注意
- ad-hoc 签名的 App 仅限本机使用；对外分享需 Apple Developer ID 签名 + 公证（notarization），否则 Gatekeeper 会拦截
- 数据目录：`~/Library/Application Support/ClipboardRecorder/clipboard.db`（SQLite，字段级 AES-GCM 加密；密钥同目录 `.clip_key` 权限 0600）

## 项目结构

```
Sources/
├── Core/      # 纯逻辑：Types / Settings / Store(SQLite) / HistoryManager —— 全部可单测
├── Shared/    # Pasteboard（NSPasteboard 抽象）/ OCR(Vision) / Util(SHA-256·版本比较)
├── App/       # main / AppDelegate / Hotkey(Carbon) / ClipboardMonitor / PasteHelper / PanelController / Updater
└── UI/        # PanelView（时间线面板）/ AuxViews（设置·统计）
Tests/         # Support(断言运行器) / Suites / Logic / Smoke
scripts/       # build.sh / test.sh / publish.sh / publish.py / make-icon.swift / make-upload-zip.sh
```

## 已知边界
- 未做 iCloud 同步 / 跨设备（订阅版 Paste 功能）
- 面板为非入侵式悬浮窗，不走录屏全局抓取
- 忽略列表按 bundle id 匹配；个别 App 可能不暴露 bundle id
- 导出 JSON 为明文备份，请自行妥善保管
