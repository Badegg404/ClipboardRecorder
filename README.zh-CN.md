# 剪贴板记录器 ClipboardRecorder

[English](./README.md)

模仿 Paste 核心功能的 macOS 菜单栏剪贴板历史应用。Swift 原生实现，**零第三方依赖**（SwiftUI / AppKit / Foundation / SQLite3 / Vision / Carbon）。

## 功能

### 核心（MVP）
| 功能 | 说明 |
|---|---|
| 剪贴板历史 | 监听 NSPasteboard.changeCount，记录 **文本 / 链接 / 图片**；全局去重置顶；按时间倒序 |
| 打开方式 | 全局快捷键 **⇧⌘V**（可在设置录制修改）；菜单栏常驻图标（左键开面板 / 右键菜单） |
| 面板 UI | Paste 式悬浮窗：内容预览 + 来源 App + 相对时间；底部工具条；窗口可拖拽调高（矮于 260pt 自动进入紧凑模式） |
| 键盘导航 | ↑↓ 选择、回车粘贴、Esc 关闭、⌘F 搜索、Tab 不在列表导航（搜索框常驻焦点） |
| 实时搜索 + 过滤 | 名称 / 正文 / OCR 文本同时匹配（LIKE 通配符转义）；类型过滤：全部 / 文本 / 链接 / 图片 / 收藏 |
| 粘贴 | 写回剪贴板 + 模拟 ⌘V（需**辅助功能权限**）；无权限自动降级为仅复制并提示授权 |
| 收藏 Pinboards | 任意条目 ⌘P 收藏/取消收藏；收藏项**永不被自动清理** |
| 隐私 | 忽略指定来源 App（bundle id）；暂停开关（⌘T / 菜单 / 面板按钮），暂停期间不记录 |
| 自动清理 | **二选一**：按时间（1/7/30/90/180/365 天，可自定义）或 按复制条数（10/20/50/100/200，可自定义）；收藏项永不被清理 |

### 二期
| 功能 | 入口 |
|---|---|
| 编辑 / 重命名 / 新建 | ⌘E 编辑文本、⌘R 重命名、⌘N 新建文本项（右键菜单同样可用） |
| OCR 图片文字提取 | 图片条目 ⌘O（或右键）用 Vision 提词；设置可开启图片自动 OCR；提取文字可搜索 |
| 快捷粘贴 | 按住 ⌘ + 数字键 1-9 粘贴列表对应项 |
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
open build/ClipboardRecorder.app
```

> 若要让任何人“双击即装、零确认”，需 **Developer ID 签名 + 公证**（见 scripts/make-release.sh）。

## 热更新配置（分享给他人）

1. 每次发版：`./scripts/build.sh` → 修改 Info.plist 版本号 → `./scripts/make-upload-zip.sh`（产出 zip + sha256）
2. 把 zip 上传到 GitHub Release（或任意 HTTPS 静态托管）
3. 编辑并提交仓库根目录 `appcast.json`（version / url / sha256 / notes / minOS）到 main 分支
4. 用户端：默认更新地址已预置为 `https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/appcast.json`，无需配置；用户可在设置关闭「启动时自动检查更新」，或点「检查更新…」手动更新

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
- 数据目录：`~/Library/Application Support/ClipboardRecorder/clipboard.db`（SQLite）

## 项目结构

```
Sources/
├── Core/      # 纯逻辑：Types / Settings / Store(SQLite) / HistoryManager —— 全部可单测
├── Shared/    # Pasteboard（NSPasteboard 抽象）/ OCR(Vision) / Util(SHA-256·版本比较)
├── App/       # main / AppDelegate / Hotkey(Carbon) / ClipboardMonitor / PasteHelper / PanelController / Updater
└── UI/        # PanelView（时间线面板）/ AuxViews（设置·统计）
Tests/         # Support(断言运行器) / Suites / Logic / Smoke
scripts/       # build.sh / test.sh / make-icon.swift / make-upload-zip.sh
```

## 已知边界
- 未做 iCloud 同步 / 跨设备（订阅版 Paste 功能）
- 面板非全局无感悬浮（不使用录屏权限）
- 忽略列表按 bundle id 匹配；个别 App 可能不暴露 bundle id
