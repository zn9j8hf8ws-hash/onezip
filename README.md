<p align="center"><img src="docs/icon.png" width="128" alt="OneZip 图标"></p>

# OneZip

**一款个人自用的 macOS 原生解压缩工具。** 界面与操作习惯参考常见的 macOS 解压软件，底层直接调用内置的官方 `7zz` 与 `unar`，不依赖 Homebrew、不安装守护进程，也没有任何第三方 Swift 框架。

- 语言 / 框架：Swift、SwiftUI + AppKit
- 最低系统：macOS 14 Sonoma
- 当前版本：0.7.0（Build 18）
- 架构：Apple Silicon（arm64）
- 定位：个人使用、非商业发布，无内购、无试用计时、无功能锁

---

## 目录

- [功能一览](#功能一览)
- [支持的格式](#支持的格式)
- [界面与交互](#界面与交互)
- [安装](#安装)
- [从源码构建](#从源码构建)
- [测试](#测试)
- [项目结构](#项目结构)
- [架构说明](#架构说明)
- [Finder 与 QuickLook 扩展](#finder-与-quicklook-扩展)
- [已知限制](#已知限制)
- [拖拽手工验收](#拖拽手工验收)
- [依赖与许可](#依赖与许可)
- [免责声明](#免责声明)

---

## 功能一览

### 浏览

- 打开后直接以归档为根目录浏览，支持面包屑路径栏逐级跳转。
- 三种视图：**图标**（`NSCollectionView`）、**列表**（`NSTableView`，多列可排序）、**分栏**（`NSBrowser`）。
- 压缩包内实时搜索，命中结果高亮。
- 嵌套压缩包可直接进入浏览，像普通文件夹一样层层深入。
- 最近打开记录、按名称 / 大小 / 日期排序、深浅色主题跟随系统。
- 图片文件按需生成真实缩略图，内存 + 磁盘双层缓存，随最近使用自动清理。

### 解压

- 全部解压、选中项解压、解压到指定目录。
- 批量解压：一次拖入多个压缩包排队处理。
- 双击压缩包直接解压模式，按住 `Shift` 临时改为浏览。
- 加密包弹出密码输入框，当前会话内缓存密码；可选写入钥匙串，支持 Touch ID 解锁。
- 解压任务可取消，完成后发送系统通知。

### 压缩

- 创建 ZIP、7Z、TAR，支持加密压缩。
- 压缩强度、分卷大小可选。
- **Windows 用途预设**：默认过滤 `__MACOSX`、`.DS_Store` 等辅助文件，修复 Windows 非法文件名。
- 默认输出到第一个源文件所在目录；从 Finder 拖入归档或文件即可开始打包。

### 归档内编辑

- ZIP / 7Z / JAR / APK 支持在包内新建文件夹、添加、删除、重命名、剪切、复制、粘贴、移动。
- TAR 支持添加与删除（受底层引擎限制不提供重命名）。
- 批量重命名：查找替换、前后缀、连续编号、字母序号、可选保留扩展名。
- 右键菜单提供新建文件夹、添加、粘贴、重命名、删除、简介、完整性检查。

### 预览与快速操作

- 空格键或工具栏按钮调用 QuickLook，包内文件无需先解压。
- 选中文件后在后台预热预览缓存，按空格基本可以秒开。
- 按文件大小分级准备预览，最多并发 3 个提取任务，避免大包卡顿。
- **Flow 操作**：预览、进入嵌套包、安装字体、直接打开归档内的 `.app`。

### 拖拽

- 从归档里把单个文件、多个文件或文件夹拖到 Finder / 桌面，走 `NSFilePromiseProvider`，拖拽过程有进度、可 `Esc` 取消、不留临时文件。
- 从 Finder 拖文件或归档进窗口，自动进入打包流程。
- 拖到包内文件夹为**移动**，按住 `Option` 拖动为**复制**。
- 三种视图统一支持 `⌘A` 全选、`⌘+点击` 多选、`Shift+点击` 连选、鼠标框选、点击空白取消选择。

### 安全与校验

- 手动完整性检查与 CRC 校验。
- 解压前拦截不安全的相对路径（路径穿越）。
- 检测外部符号链接并提示。
- 解压前检查目标磁盘剩余空间。
- 本地诊断日志只记录操作状态，不保存密码和文件内容。

### 系统集成

- 注册常见归档类型的文件关联，可从 Finder「打开方式」使用 OneZip。
- Finder 服务菜单：浏览、快速解压、发送到 OneZip 压缩。
- Finder 右键扩展与 QuickLook 扩展（见下文）。

---

## 支持的格式

| 能力 | 格式 |
| --- | --- |
| 浏览 / 解压 | ZIP、ZIPX、7Z、RAR4、RAR5、CBR、TAR、TGZ、TBZ2、TXZ、GZ、BZ2、XZ、LZMA、LZ、JAR、APK、CAB、CPIO、ARJ、LHA/LZH、XAR、RPM、MSI、PKG |
| 创建 | ZIP、7Z、TAR（ZIP / 7Z 支持加密、分卷） |
| 包内编辑 | ZIP、7Z、JAR、APK（TAR 仅添加 / 删除） |

> 实际可读范围以内置 `7zz` 的能力为准；RAR5 遇到不支持的压缩方法时，回退到 `unar` / `lsar` 解压。

---

## 界面与交互

- 圆角卡片式窗口，圆形工具栏按钮，胶囊形路径栏，选中后浮出的操作栏。
- 侧边栏放最近打开与收藏位置，底部显示条目数、大小与任务状态。
- 所有耗时操作走异步任务队列，界面不阻塞，进度实时刷新。
- 深浅色主题、窗口尺寸记忆、字号与列表密度可在设置中调整。

---

## 安装

从 Releases 下载最新的 `OneZip-<版本>.zip`，解压后把 `OneZip.app` 拖进 `/Applications`。

首次打开时系统可能提示「无法验证开发者」——本应用使用本机开发签名，没有走公证流程。可以在「系统设置 → 隐私与安全性」里点「仍要打开」，或执行：

```bash
xattr -dr com.apple.quarantine /Applications/OneZip.app
open /Applications/OneZip.app
```

Release 里的安装包使用临时签名（ad-hoc），不含任何开发者证书信息，因此：

- 主应用功能完整可用，Finder 右键与 QuickLook 扩展不会加载；
- 需要扩展时，按 [Finder 与 QuickLook 扩展](#finder-与-quicklook-扩展) 用自己的 Team ID 重新构建并签名即可。

---

## 从源码构建

环境要求：macOS 14+、Xcode 命令行工具（Swift 5.9+）。扩展部分需要完整 Xcode。

```bash
# 1. 核心逻辑自测与轮次校验
scripts/test-core.sh
scripts/test-rounds.sh

# 2. 构建应用本体（Swift Package Manager）
scripts/build-app.sh

# 3. 运行
open dist/OneZip.app
```

`build-app.sh` 会用内置的 `Resources/7zz`、`unar`、`lsar` 组装 app 包，生成图标并做本机临时签名，产物输出到 `dist/OneZip.app`。

---

## 测试

| 脚本 | 内容 |
| --- | --- |
| `scripts/test-core.sh` | 核心引擎校验：路径校验、条目解析、输出路径解析、批量重命名规划 |
| `scripts/test-rounds.sh` | 轮次校验：多轮回归用例 |
| `scripts/test-extensions.sh` | Finder / QuickLook 扩展冒烟测试 |

---

## 项目结构

```
onezip/
├── Package.swift                    # SPM 描述：OneZip、OneZipCore、两组校验可执行
├── Sources/
│   ├── OneZipCore/                  # 与界面无关的核心逻辑
│   │   ├── ArchiveEngine.swift      # 7zz / unar 进程封装、解压、打包、校验、空间检查
│   │   ├── ArchiveEntryParser.swift # 归档清单解析
│   │   ├── ArchiveModels.swift      # 条目、任务、错误模型
│   │   ├── ArchivePathValidator.swift  # 路径穿越拦截、安全路径校验
│   │   ├── OutputPathResolver.swift # 输出路径与重名处理
│   │   ├── BatchRenamePlanner.swift # 批量重命名规则引擎
│   │   ├── WindowsPackagingStager.swift # Windows 用途打包暂存与文件名修复
│   │   └── OneZipDiagnostics.swift  # 本地诊断日志
│   ├── OneZip/                      # SwiftUI + AppKit 界面层
│   │   ├── OneZipApp.swift          # 应用入口、菜单、URL Scheme
│   │   ├── AppModel.swift           # 全局状态、任务调度、Flow 操作
│   │   ├── MainWindowView.swift     # 主窗口骨架
│   │   ├── ArchiveBrowserView.swift # 浏览区、路径栏、状态栏
│   │   ├── ArchiveCollectionView.swift # 图标视图
│   │   ├── ArchiveTableView.swift   # 列表视图
│   │   ├── ArchiveContextMenu.swift # 右键菜单
│   │   ├── ArchiveDragSupport.swift # 拖入拖出
│   │   ├── ArchiveHoverPreview.swift # 悬停预览
│   │   ├── QuickLookCoordinator.swift # QuickLook 调度与缓存预热
│   │   ├── PackagingSheet.swift     # 压缩设置面板
│   │   ├── BatchRenameSheet.swift   # 批量重命名面板
│   │   ├── PasswordVault.swift      # 会话密码缓存、钥匙串、Touch ID
│   │   ├── SettingsView.swift       # 设置
│   │   ├── AppTheme.swift           # 主题与视觉令牌
│   │   ├── BrowserChrome.swift      # 工具栏
│   │   ├── BrowserFooter.swift      # 底栏
│   │   └── FileIconCache / PermissionStatusStore / OneZipNotifier 等
│   ├── OneZipFinderSync/            # Finder 右键扩展
│   ├── OneZipQuickLook/             # QuickLook 预览扩展
│   ├── OneZipQuickLookThumbnail/    # 缩略图扩展
│   ├── OneZipCoreChecks/            # 核心校验可执行
│   └── OneZipRoundChecks/           # 轮次校验可执行
├── Extensions/                      # 三个扩展的 Xcode 工程（含 project.yml）
├── Resources/                       # 7zz、unar、lsar、图标、许可证文本
├── scripts/                         # 构建与测试脚本
├── Support/                         # 辅助文件
└── Tests/
```

---

## 架构说明

整体是「**核心无界面 + 界面薄壳**」的两层结构：

1. **OneZipCore** 不依赖窗口层，只负责把 `7zz`、`unar` 当子进程驱动：拼参数、读输出、解析清单、回报进度、处理密码与错误。因此核心逻辑可以用 `test-core.sh` 无界面验证。
2. **OneZip** 层只做状态与呈现：`AppModel` 持有当前归档、选中项与任务队列，三个视图各自独立成文件，但共用同一套选择模型和拖拽支持。
3. **扩展层**独立签名、独立进程，通过 App Group 与主应用共享数据，负责 Finder 菜单、QuickLook 预览与缩略图。

几个刻意的取舍：

- 不引入第三方 Swift 包，压缩能力全部交给成熟命令行工具，体积小、行为可预期。
- 预览缓存分「缩略图」与「普通预览」两套，普通预览退出即删，避免长期占用磁盘。
- 解压前统一过一遍路径校验与磁盘空间检查，把危险情况挡在写盘之前。

---

## Finder 与 QuickLook 扩展

扩展位于 `Extensions/`，三个目标：Finder 右键菜单、QuickLook 预览、缩略图。它们需要完整 Xcode 与本机 Apple Development 签名：

```bash
scripts/build-extensions.sh
```

脚本会读取 `ONEZIP_TEAM_ID` 环境变量（或从本机 Xcode 配置推断团队 ID）、构建三个扩展、嵌入 `dist/OneZip.app`、重新签名，并安装到 `/Applications/OneZip.app`，最后注册到 `pluginkit`。

> 扩展使用个人开发团队签名，只有在你自己的 Mac 上才能正常加载；其他人使用需要替换成自己的 Team ID 重新构建。

---

## 已知限制

- **不支持 DMG 与 ISO**：这两种格式需要挂载或特殊解析，和当前「以 7zz 为唯一引擎」的架构不匹配。
- **不提供文件盒（暂存区）功能。**
- TAR 包内不支持重命名，只能添加与删除。
- 不做 App Store 发布、自动更新与公证流程。
- 当前构建为 arm64，未打包通用二进制。
- 并发预览数上限为 3，超大压缩包首次预览需要等待缓存构建。

---

## 拖拽手工验收

拖拽依赖系统行为，无法完全自动化，发布前按这份清单手工过一遍：

- 单个文件拖到桌面。
- 多个文件和文件夹拖到 Finder 窗口。
- 拖动包内项目到另一个文件夹，确认执行移动。
- 按住 `Option` 拖动，确认执行复制。
- 拖动中途按 `Esc`，确认没有遗留临时文件。
- 拖动时切换窗口，确认应用不卡死。
- 只有密码未知的加密包不自动提取；按空格后再处理密码。
- 大文件拖动时检查准备进度与取消行为。

---

## 依赖与许可

| 组件 | 用途 | 许可 |
| --- | --- | --- |
| `7zz`（7-Zip 命令行） | 主要压缩 / 解压引擎 | GNU LGPL + unRAR 限制条款，见 `Resources/7zip-License.txt` |
| `unar` / `lsar`（The Unarchiver 内核） | RAR5 等格式后备解压 | GNU LGPL，见 `Resources/XADMaster-License.txt` |
| macOS SwiftUI / AppKit / QuickLook / UniformTypeIdentifiers | 界面与系统集成 | 系统框架 |

本项目自身代码为个人自用项目，未声明开源许可证；仓库公开仅为备份与查阅，不构成商业分发。

---

## 免责声明

这是一个个人使用的工具，按「现状」提供，不保证适用于任何特定用途。解压未知来源的压缩包始终存在风险（路径穿越、超大文件、恶意构造的归档头），请自行判断来源。作者不对数据丢失或任何间接损失负责。