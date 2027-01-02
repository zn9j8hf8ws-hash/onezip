<p align="center"><img src="docs/icon.png" width="128" alt="OneZip 图标"></p>

# OneZip

**一款个人自用的 macOS 原生解压缩工具。** 界面与操作习惯参考常见的 macOS 解压软件，底层内置增强版 `7zz`（7-Zip ZS，支持 Zstandard 等格式）与 `unar` / `lsar`，并在核心中集成 `libdeflate` C 源码与原生 ZIP 解析 / 解压路径；不依赖 Homebrew 运行、不安装守护进程，也没有任何第三方 Swift 框架。

- 语言 / 框架：Swift、SwiftUI + AppKit（含内置 C 库 `CLibdeflate`）
- 最低系统：macOS 14 Sonoma
- 当前版本：1.1.1（Build 27）
- 架构：仅 Apple Silicon（arm64），不提供 Intel 版本
- 界面语言：简体中文、英文（跟随系统、简体中文、English 三档，切换后重启生效）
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

- 打开后直接以归档为根目录浏览，支持面包屑路径栏逐级跳转、上一级（`⌘↑`）、后退（`⌘[`）与前进（`⌘]`）。
- 三种视图：**图标**（`NSCollectionView`）、**列表**（`NSTableView`，多列可排序）、**分栏**（`BrowserViewMode` 提供 icons / list / columns 三种模式；按实际目录层级自动增加列，列数不设上限，超出窗口宽度时横向滚动，支持鼠标逐列点选与方向键逐层下钻）。
- 压缩包内实时搜索（`⌘F`）与命中高亮；可在视图设置中一键**显示 / 隐藏系统辅助文件**（`__MACOSX`、`._*`、`.DS_Store` 等），状态栏同步提示隐藏数量。
- 嵌套压缩包可直接进入浏览（进入嵌套层级后包内编辑自动锁定为只读，避免误改内层包）。
- 最近打开记录、按名称 / 大小 / 日期排序、深浅色主题跟随系统。
- 图片文件按需生成真实缩略图（内存 + 磁盘双层缓存，自动清理）；内置 11 种压缩格式专属文件图标（`Resources/FileIcons/`）。
- 鼠标悬停预览开关，支持音频悬浮预览自动播放；支持从系统隔离属性安全提示到右键菜单的一整套原生交互。

### 解压

- 全部解压（`⌘E`）、解压所选项目（`⇧⌘E`）、解压到指定目录（`⌥⌘E` / `⌥⇧⌘E`）。
- 批量解压：一次拖入多个压缩包排队处理，统一任务队列（`ProgressCenter`）展示进度，可取消并在完成后发送系统通知。
- **双击直接解压模式**：由设置中「双击压缩包直接解压」开关控制，与浏览模式互切，按住 `Shift` 临时反向；也可在「设置 → Mini」开启**默认用 Mini 窗口打开压缩包**。
- **原生 ZIP 并行解压**：内置 `NativeZIPExtractor` 与 `libdeflate` 加速，开启「ZIP 启用并行解压路线（失败自动回退）」后自动加速 ZIP 解压，异常时回退到通用引擎。
- **解压整理与同名保护**：`ExtractionPlanner` 负责单项目保留原名、多项目放入压缩包同名文件夹、重名自动编号；支持解压同名冲突策略设置；通过大小写与 Unicode 折叠冲突键（`collisionKey`）自动改名避让，防止不同条目互相覆盖导致静默丢数据。
- **密码与钥匙串**：加密包弹出密码输入框，当前会话内缓存密码；可选将成功使用的密码写入钥匙串并启用 Touch ID 读取解锁；支持「移除压缩包密码…」操作。
- **解压选项**：完成后在访达显示并选中结果、完成后自动关闭窗口、解压后移除隔离属性（标注仅用于可信来源）、过滤系统辅助文件、磁盘剩余空间检查。
- 引擎报错解析优化：过滤无信息量的 `System ERROR:` 行，分卷包不支持追加等失败能直接显示底层真实原因（如 `E_NOTIMPL`）。

### 压缩

- **支持 6 种输出格式**：ZIP、7Z、TAR、TAR.GZ、TAR.BZ2、TAR.XZ。
- 压缩强度、分卷大小可选（分卷与加密支持 ZIP / 7Z；TAR 家族仅打包不加密、不分卷）。
- **压缩预设与排除规则**：内置并可自定义压缩预设（`PackagingPresets` / `PackagingPresetEditor`），支持按通配符等规则设置排除项，支持把文件拖入排除规则列表。
- **Windows 用途预设**：默认过滤 `__MACOSX`、`.DS_Store` 等辅助文件，修复 Windows 非法文件名，经 `WindowsPackagingStager` 暂存打包。
- **智能命名推荐**：本机生成压缩包命名建议（不联网），可在设置中开关。
- 多种建包入口：菜单「创建压缩包…」（`⌘N`）、「新建待创建压缩包…」（`⌥⌘N` 草稿包先组装后落盘）、「为每个项目分别创建压缩包…」，以及从访达拖文件进窗口打包。
- 默认输出到第一个源文件所在目录。

### 归档内编辑

- **开放包内写操作的格式**：`ZIP`、`ZIPX`、`7Z`、`TAR`（仅未二次压缩的 `.tar`）、`JAR`、`WAR`、`APK`（与代码 `canEditCurrentArchive` 一致）。
- **自动锁定只读的情况**：嵌套浏览内层归档、已执行恢复的归档、草稿以外的只读格式（如 `.tgz` / `.tar.gz` 等二次压缩包）不可直接编辑。
- 支持在包内新建文件夹、添加、删除、重命名、剪切、复制、粘贴、移动；菜单「移动到此处」（`⌥⌘V`）。
- **签名类包回写提示**：编辑 `JAR` / `WAR` / `APK` 会在保存后自动回写，并明确提示可能破坏原签名；状态栏显示「外部编辑已回写」标记。
- 批量重命名（`⌥⌘R`）：查找替换、前后缀、连续编号、字母序号、可选保留扩展名。

### 预览与快速操作（Flow）

- 空格键或工具栏按钮调用 QuickLook，包内文件无需先解压。
- 选中文件后在后台预热预览缓存，按空格基本可以秒开。
- 按文件大小分级准备预览，最多并发 3 个提取任务，避免大包卡顿。
- **Flow 动作矩阵**：打开文件、打开所在目录、快速预览、快速解压、解压到指定位置、在访达中显示、进入嵌套包、安装字体、打开归档内应用、安装应用、解压所选、全部解压等（`FlowActionKind`），可在「设置 → Flow」单独配置。

### Mini 窗口模式

- 独立的轻量浏览窗口（`MiniWindow`）：支持从菜单「用 Mini 窗口打开当前压缩包」或设置为默认打开方式；默认在鼠标指针附近弹出，按住 `Shift` 临时改用完整主窗口。
- 支持列表 / 图标两种默认视图切换，可单独设置是否显示彩色窗口控制按钮。
- 支持「经典毛玻璃」与「Liquid 质感」（macOS 26+ 使用系统 Liquid Glass，低版本使用近似材质）窗口材质，以及可自定义并一键恢复默认的标题栏布局。

### 拖拽

- 从归档里把单个文件、多个文件或文件夹拖到 Finder / 桌面，走 `NSFilePromiseProvider`，拖拽过程有进度、可 `Esc` 取消、不留临时文件。
- 从 Finder 拖文件或归档进窗口，自动进入打包流程。
- 拖到包内文件夹为**移动**，按住 `Option` 拖动为**复制**。
- 三种视图统一支持 `⌘A` 全选、`⌘+点击` 多选、`Shift+点击` 连选、鼠标框选、点击空白取消选择。

### 安全与校验

- 手动完整性检查与 CRC 校验。
- 解压前拦截路径穿越（`..` 越界）与 Windows 盘符路径（`C:`、`C:/`、`C:\`），同时放行正常的冒号文件名（如 `a:b.txt`），列表、测试与解压三入口规则一致。
- 控制字符、特殊路径与符号链接检测，异常项安全处理。
- 解压前检查目标磁盘剩余空间。
- 本地诊断日志只记录操作状态，不保存密码和文件内容；智能命名完全本机计算。

### 系统集成与访达菜单

- 文件关联：向系统注册 64 个扩展名关联（`Info.plist`），可在「设置 → 格式关联」按后缀细分开关，提供只读关联验证脚本 `verify-associations.swift`。
- **访达右键扩展与独立总开关**：「设置 → 访达」提供「在访达右键菜单中显示 OneZip」总开关（默认开启），关闭后立即隐藏全部 OneZip 右键项，且下方自定义菜单配置保留。
- **自定义菜单编辑器**：可视化配置 OneZip 右键菜单项，不受系统「服务」开关影响。
- **系统服务子菜单开关**：单独控制右键「服务」子菜单中的各 OneZip 系统服务项（不影响访达扩展菜单），支持一键修复访达菜单项与检查扩展注册/签名状态，可设置移动存储设备是否显示菜单。
- QuickLook 预览扩展与缩略图扩展（与主程序共享 `OneZipCore` 的 ZIP 解析器）。

---

## 支持的格式

| 能力 | 格式与说明 |
| --- | --- |
| 浏览 / 解压（引擎支持集） | **ZIP 容器家族**：`zip`、`zipx`、`jar`、`war`、`apk`、`ipa`、`xpi`、`vsix`、`appx`、`nupkg`、`whl`；**7Z**；**RAR 4 / RAR 5**：`rar`、`cbr`；**TAR 与压缩归档**：`tar`、`tgz`、`tbz`、`tbz2`、`tbx`、`txz`、`tar.zst`、`tzst`；**单流压缩**：`gz`、`gzip`、`bz2`、`bzip2`、`xz`、`lzma`、`lz`、`lz4`、`zst`（Zstandard）；**分卷**：`.001` 系列（001–010 关联）、`.z01`–`.z09`、`.r00`–`.r01` 等；**镜像与安装包**：`iso`、`dmg`（只读浏览 / 解压）、`cab`、`cpio`、`arj`、`lha`、`lzh`、`xar`、`rpm`、`msi`、`pkg`、`wim`、`swm`、`esd`、`arc`、`exe`、`swf`；**办公 / 电子书 / 其他容器**：`odt`、`ods`、`odp`、`epub`、`cbz`、`cbt`、`cb7`、`itz` 等（`ArchiveFormat.archiveExtensions` 共 80 个后缀） |
| Finder 文件关联 | `Support/Info.plist` 注册 **64 个扩展名**（含 `iso`、`dmg`、`vsix`、`appx` 等）。`exe`、`swf`、`ear`、`odt` 等后缀在引擎可读集中但未默认注册关联，可用「打开方式」或自行调整关联 |
| 创建（新建压缩） | **6 种**：`ZIP`、`7Z`、`TAR`、`TAR.GZ`、`TAR.BZ2`、`TAR.XZ` |
| 包内编辑 | **7 种**：`ZIP`、`ZIPX`、`7Z`、`TAR`（仅 `.tar` 本体）、`JAR`、`WAR`、`APK`（后三者保存时自动回写并提示签名风险） |

各格式的压缩能力差异（与 `ArchiveFormat` 枚举严格一致）：

| 创建格式 | 压缩强度可调 | 加密压缩 | 分卷压缩 | 包内直接编辑 |
| --- | --- | --- | --- | --- |
| ZIP | 是 | 是 | 是 | 是（含 `.zipx` 编辑） |
| 7Z | 是 | 是 | 是 | 是 |
| TAR | 否（纯打包） | 否 | 否 | 是（仅未压缩的 `.tar`） |
| TAR.GZ / TAR.BZ2 / TAR.XZ | 是 | 否 | 否 | 否（只读解压） |

> - 实际可读范围以内置 `7zz`（7-Zip ZS 增强版）与 `unar` / `lsar` 的能力为准；RAR5 遇到不支持的压缩方法时，回退到 `unar` / `lsar` 解压。
> - DMG、ISO、EXE、WIM 等安装包或镜像格式为**只读解压 / 浏览**，不支持写入或重新打包为该格式。

---

## 界面与交互

- **窗口骨架**：圆角窗口，自绘红黄绿窗口控制按钮（左起 20pt、直径 14pt、间距 9pt、垂直居中），工具栏与胶囊路径栏，选中项浮出操作栏。
- **右侧详情面板（`⌥⌘I` 显示 / 隐藏，菜单文案「显示详情 / 隐藏详情」）**：
  - 默认宽度 **312pt**，正常宽度范围 **240–420pt**；分隔线悬停显示 2pt 紫色线并变为左右拖动光标（拖动热区宽 16pt：分隔线左 4pt、右 12pt），拖动时面板实时跟手、不加动画，松手后才保存宽度。
  - 向右拖过 240pt 后不再夹住，面板继续随鼠标变窄；**松手时宽度低于 120pt 即收起**，120–240pt 之间松手回弹到 240pt；未松手时往回拖可随时拉宽恢复。
  - 收起动画 0.36s（曲线 `(0.32, 0.72, 0, 1)`），内容 0.18s 淡出并右移 24pt；0.22s 后窗口最右侧、内容区垂直居中滑入淡紫色竖胶囊（16×64pt、全圆角、距右边缘 4pt，悬停变宽至 22pt 且箭头左移，提示「显示详情」）。
  - 点击胶囊、`⌥⌘I` 或菜单均恢复到 312pt；双击分隔线同样恢复 312pt；系统开启「减弱动态效果」时取消位移与回弹动画，直接切换。
  - 工具栏不新增 sidebar 按钮；是否展开的状态重启后保持。
  - 补全图片像素尺寸、文档扩展元数据、文件夹递归项目数量与总大小（`InspectorMetadata`）。
- **主题与外观**：深浅色主题可跟随系统或指定；**6 个主题色预设**（默认紫色 `#6438E0`），选择后实时同步全界面 accent 色；图标列数（3–8 列）可调。
- **任务中心与反馈**：所有耗时操作走统一异步队列，不阻塞界面；失败任务置顶且不重复渲染，错误信息直接展示可读原因。
- **多语言**：「设置 → 高级 → 语言」提供跟随系统 / 简体中文 / English 三档，切换后提示重启生效；「跟随系统」下系统语言以 `zh` 开头（含繁体环境）落到简体，其他语言落到英文。
- **设置共 10 个分页**：通用、压缩、解压、密码本、Flow、Mini、访达、格式关联、高级、关于。
- **软件更新**：「设置 → 关于 → 软件更新」展示当前版本、更新状态卡片与真实下载进度；点击「更新并重启」后自动替换当前应用并重启，启动失败会回滚旧版本。启动时自动检查（每 7 天一次，只提示、不强制），也可从应用菜单「检查更新…」手动检查；连接不上 GitHub 时提示检查联网环境，并支持选择本地已下载的安装包。

### 常用快捷键速查

| 功能 | 快捷键 | 功能 | 快捷键 |
| --- | --- | --- | --- |
| 打开压缩包 | `⌘O` | 在新窗口中打开压缩包 | `⇧⌘O` |
| 创建压缩包 | `⌘N` | 新建待创建压缩包（草稿） | `⌥⌘N` |
| 全部解压 | `⌘E` | 解压所选项目 | `⇧⌘E` |
| 全部解压到… | `⌥⌘E` | 解压所选项目到… | `⌥⇧⌘E` |
| 新建文件夹 | `⌘⇧N` | 批量重命名 | `⌥⌘R` |
| 显示 / 隐藏详情 | `⌥⌘I` | 移动到此处 | `⌥⌘V` |
| 搜索包内条目 | `⌘F` | 关闭当前压缩包 | `⇧⌘W` |

---

## 安装

从 GitHub Releases 下载最新的 `OneZip-<版本>.zip`，解压后把 `OneZip.app` 拖进 `/Applications`。

`v1.0.1` 起的 Release 安装包使用 **Apple Development 固定证书签名**（未走 Apple 公证流程）。首次打开时系统可能提示「无法验证开发者」——可在「系统设置 → 隐私与安全性」里点「仍要打开」，或执行：

```bash
xattr -dr com.apple.quarantine /Applications/OneZip.app
open /Applications/OneZip.app
```

- 主应用功能完整可用；包内的 Finder 右键与 QuickLook / 缩略图扩展（同样使用固定证书签名）会在本机签名受信任时加载。
- 更新应用只替换应用包，偏好设置、钥匙串中的密码与预设等数据保留；从旧版 Release 切换到固定证书签名时，系统可能再次询问一次权限。
- 需要自行构建扩展时，按 [Finder 与 QuickLook 扩展](#finder-与-quicklook-扩展) 用本机 Apple Development Team ID 重新构建并签名即可（本机构建版会自动安装到 `/Applications/OneZip.app` 并注册扩展）。

---

## 从源码构建

环境要求：

- macOS 14+ 与**完整 Xcode**（仅装命令行工具不够，因为扩展通过 `xcodebuild` 编译且需要 Apple Development 签名）。
- 已安装 **XcodeGen**（`scripts/build-extensions.sh` 会调用 `xcodegen generate`，可用 `brew install xcodegen` 安装）。
- Swift 工具链：默认 Xcode Swift 6.0 与 Swift 6.3.2 工具链均可通过 Release 编译。

构建步骤：

```bash
# 1. 核心逻辑自测与轮次校验
scripts/test-core.sh
scripts/test-rounds.sh

# 2. 完整构建主程序 + 三个扩展并安装（Apple Development 签名）
scripts/build-app.sh

# 3. 运行已安装应用
open /Applications/OneZip.app
```

> **重要：本机构建脚本的实际行为**
> `scripts/build-app.sh` 会先用 SPM 编译 Release 版主程序，将 `Resources/7zz`、`unar`、`lsar`（自动精简为 arm64）、图标、多语言资源与许可证文本组装进 `dist/OneZip.app`，随后自动调用 `scripts/build-extensions.sh`：
> 1. 自动查找本机第一个 Apple Development 证书并从 Xcode 偏好推断 Team ID（也可通过 `ONEZIP_SIGNING_IDENTITY` / `ONEZIP_TEAM_ID` 显式指定）；
> 2. 通过 XcodeGen 与 `xcodebuild` 编译三个扩展并嵌入 `Contents/PlugIns`；
> 3. 对内置工具与主 App 用该开发证书签名；
> 4. **删除并替换 `/Applications/OneZip.app`**，最后执行 `pluginkit` 注册并启用三个扩展。

如果你只想编译主程序二进制、不触发扩展签名与 `/Applications` 覆盖安装，可直接执行 `swift build -c release --product OneZip`。

---

## 测试

| 脚本 / 工具 | 内容与运行方式 |
| --- | --- |
| `scripts/test-core.sh` | 核心引擎与回归自测（`OneZipCoreChecks`）：20 项基础检查 + 第 5 轮新增回归断言（`a:b.txt` 冒号文件名三入口一致、盘符路径拦截、`.7z.001` 分卷 `addFiles` 报错文案等） |
| `scripts/test-rounds.sh` | 轮次对抗与压力校验（`OneZipRoundChecks`）：20/20 轮，覆盖多格式压缩解压、多层嵌套、恶意路径 / 控制字符 / 符号链接、2000 文件压力、大文件并发与取消 |
| `scripts/test-extensions.sh` | Finder / QuickLook 扩展冒烟测试 |
| `scripts/check-localization.py` | 本地化覆盖检查：`python3 scripts/check-localization.py` 静态扫描代码中的中文文案与动态文案，核对英文词条表覆盖率 |
| `scripts/verify-associations.swift` | 只读文件关联核验：`swift scripts/verify-associations.swift`（仅调用 LaunchServices 查询接口，绝不修改系统默认打开方式） |

---

## 项目结构

```text
onezip/
├── Package.swift                    # SPM 描述：5 个 target（CLibdeflate、OneZipCore、OneZip、OneZipCoreChecks、OneZipRoundChecks）
├── Sources/
│   ├── CLibdeflate/                 # libdeflate C 源码（DEFLATE / zlib / gzip / CRC32 加速）与 modulemap
│   ├── OneZipCore/                  # 与界面无关的核心逻辑
│   │   ├── ArchiveEngine.swift      # 7zz / unar 进程封装、解压、打包、校验、空间检查、报错归类
│   │   ├── NativeZIPExtractor.swift # 原生并行 ZIP 解压与同名冲突避让
│   │   ├── ZIPDirectoryReader.swift # 共享 ZIP 目录解析器（主程序 / QuickLook / 缩略图共用）
│   │   ├── ArchiveEntryParser.swift # 归档清单解析
│   │   ├── ArchiveModels.swift      # 条目、任务、格式枚举（ArchiveFormat 等）与错误模型
│   │   ├── ArchivePathValidator.swift # 路径穿越、盘符与冒号文件名规则、collisionKey 冲突键
│   │   ├── OutputPathResolver.swift # 输出路径与重名处理
│   │   ├── ExtractionPlanner.swift  # 解压目录整理与同名冲突策略
│   │   ├── PackagingPlanner.swift   # 压缩规划与参数生成
│   │   ├── BatchRenamePlanner.swift # 批量重命名规则引擎
│   │   ├── WindowsPackagingStager.swift # Windows 用途打包暂存与文件名修复
│   │   ├── ArchiveCommentReader.swift  # 压缩包注释读取
│   │   ├── OneZipLocalization.swift # 中英文本地化语言解析（zh* → 简中，其余 → 英文）
│   │   └── OneZipDiagnostics.swift  # 本地诊断日志
│   ├── OneZip/                      # SwiftUI + AppKit 界面层
│   │   ├── OneZipApp.swift          # 应用入口、菜单命令与快捷键、URL Scheme
│   │   ├── AppModel.swift           # 全局状态、浏览 / 编辑 / 解压调度、Flow 动作
│   │   ├── MainWindowView.swift     # 主窗口骨架与详情面板宽度规则
│   │   ├── ArchiveBrowserView.swift # 浏览区、路径栏、状态栏
│   │   ├── ArchiveCollectionView.swift / ArchiveTableView.swift # 图标与列表视图（另有分栏视图支持）
│   │   ├── ArchiveSelectionTableView.swift / ArchiveContextMenu.swift # 选择与右键菜单
│   │   ├── ArchiveDragSupport.swift # 拖入拖出
│   │   ├── ArchiveInspectorView.swift / InspectorMetadata.swift # 右侧详情面板与元数据计算
│   │   ├── InlineRenameController.swift # 列表原地重命名控制器
│   │   ├── ArchiveHoverPreview.swift / PreviewSupport.swift / QuickLookCoordinator.swift # 预览与预热
│   │   ├── PackagingSheet.swift / PackagingSettingsEditor.swift # 压缩面板与设置编辑器
│   │   ├── PackagingPresets.swift / PackagingPresetEditor.swift # 压缩预设与编辑器
│   │   ├── BatchRenameSheet.swift   # 批量重命名面板
│   │   ├── PasswordVault.swift / PasswordBookSettings.swift # 钥匙串 / Touch ID 与密码本管理
│   │   ├── ProgressCenter.swift     # 异步任务队列与进度中心（Completion 显式回传 taskID）
│   │   ├── TrafficLightsView.swift  # 自绘红黄绿窗口按钮
│   │   ├── MiniWindow.swift         # Mini 轻量窗口
│   │   ├── FinderMenuConfig.swift   # 访达右键总开关与自定义菜单配置
│   │   ├── SystemFeatures.swift / AppInfoPanels.swift / P3Support.swift # 系统集成、关于 / 引导面板等
│   │   ├── SettingsView.swift       # 10 分页设置中心
│   │   ├── AppTheme.swift           # 主题色（6 预设，默认 #6438E0）与视觉令牌
│   │   └── BrowserChrome.swift / BrowserFooter.swift / WindowRegistry.swift / WindowResizeOverlay.swift 等
│   ├── OneZipFinderSync/            # Finder 右键扩展
│   ├── OneZipQuickLook/             # QuickLook 预览扩展
│   ├── OneZipQuickLookThumbnail/    # 缩略图扩展
│   ├── OneZipCoreChecks/            # 核心自测可执行
│   └── OneZipRoundChecks/           # 轮次校验可执行
├── Extensions/                      # 三个扩展的 Xcode 工程（project.yml、Info.plist、entitlements，CLibdeflate 静态库目标）
├── Resources/                       # 7zz、unar、lsar、AppIcon.icns
│   ├── FileIcons/                   # 11 种压缩格式专属 .icns 图标
│   ├── Localization/                # strings.json 中英对照表与 en.lproj/Localizable.strings
│   └── *.txt                        # 7-Zip / 7zz / libdeflate / XADMaster 许可证与修改声明
├── scripts/                         # 构建、签名、测试、本地化检查、图标生成与关联验证脚本
├── Support/                         # Info.plist（版本、64 个格式关联声明、语言声明）
├── Tests/                           # 测试目录
└── docs/                            # README 顶部图标等文档资源
```

---

## 架构说明

整体是「**底层加速与引擎封装 + 无界面核心 + 界面薄壳 + 独立扩展**」的结构：

1. **CLibdeflate（C 层）**：作为独立 SPM C target 被 `OneZipCore` 依赖，提供底层压缩 / 解压缩与 CRC32 加速能力；扩展工程中也作为静态库编译链接。
2. **OneZipCore** 不依赖窗口层，混合采用三种方式驱动格式能力：调用增强版 `7zz` 与 `unar` / `lsar` 子进程、通过 `NativeZIPExtractor` + `CLibdeflate` 直接处理 ZIP、用共享的 `ZIPDirectoryReader` 解析 ZIP 目录。所有写盘前统一经过路径校验与磁盘空间检查。
3. **OneZip** 层负责状态与呈现：`AppModel` 持有归档浏览状态与 Flow 调度，耗时任务统一交给 `ProgressCenter` 队列管理；`OneZipLocalization` 统一处理简中 / 英文案解析。
4. **扩展层**独立签名、独立进程，通过 App Group 与主应用共享数据，负责 Finder 菜单、QuickLook 预览与缩略图；QuickLook 扩展直接链接并复用 `OneZipCore` 的 `ZIPDirectoryReader` 与 `libdeflate`，不再维护两套 ZIP 解析代码。

几个刻意的取舍：

- 不引入第三方 Swift 包；除内置的 `libdeflate` C 源码外，压缩能力主要交给成熟命令行工具，体积小、行为可预期。
- 预览缓存分「缩略图」与「普通预览」两套，普通预览退出即删，避免长期占用磁盘。
- 同名与冲突处理优先保证「不静默覆盖用户数据」，宁可自动编号或询问也不直接丢失条目。

---

## Finder 与 QuickLook 扩展

扩展位于 `Extensions/`，三个目标：Finder 右键菜单、QuickLook 预览、缩略图。它们需要完整 Xcode、XcodeGen 与本机 Apple Development 签名：

```bash
scripts/build-extensions.sh
```

脚本会读取 `ONEZIP_TEAM_ID` 环境变量（或从本机 Xcode 配置推断团队 ID）、通过 XcodeGen 生成工程并构建三个扩展、嵌入 `dist/OneZip.app`、重新签名，并安装到 `/Applications/OneZip.app`，最后注册到 `pluginkit`。平时直接运行 `scripts/build-app.sh` 会自动串起这一流程。

> 扩展使用个人开发团队签名，只有在你自己的 Mac 上才能正常加载；其他人使用需要替换成自己的 Team ID 重新构建。

---

## 已知限制

- **镜像与安装包格式只读**：`ISO`、`DMG` 等镜像格式支持浏览与解压，但不支持创建或包内写入（需要挂载镜像请使用系统工具）。
- **不提供文件盒（暂存区）功能。**
- **二次压缩 TAR 不可直接包内编辑**：`tgz` / `tar.gz` 等只读解压，仅未压缩的 `.tar` 开放包内写入口，且 TAR 的重命名等部分操作受底层引擎限制，以菜单实际启用状态为准。
- **不做 App Store 发布与 Apple 公证流程；自动更新通过 GitHub Releases 提供。**
- **仅支持 arm64**，未打包 Intel / Universal 通用二进制。
- **多语言仅提供简体中文与英文**，不含繁体中文或更多语种界面。
- 并发预览数上限为 3，超大压缩包首次预览需要等待缓存构建。
- Release 分发的 ad-hoc 安装包不带开发者证书，访达与 QuickLook 扩展需自行按 Team ID 重签后使用。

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

| 组件 | 用途 | 许可与随附声明文件 |
| --- | --- | --- |
| `7zz`（7-Zip ZS，26.06 ZS v1.6.0 R1，基于 `mcmilk/7-Zip-zstd` 本地编译） | 主要压缩 / 解压引擎，支持 Zstandard 等扩展格式 | 主要为 GNU LGPL-2.1+（部分含 unRAR 限制条款与 BSD 3-Clause），见 `Resources/7zz-COPYING.txt`、`Resources/7zz-PATCHED-NOTICE.txt` 与 `Resources/7zip-License.txt` |
| `libdeflate`（源码集成于 `Sources/CLibdeflate`） | DEFLATE / zlib / gzip 压缩解压与 CRC32 底层加速 | MIT 宽松许可证，见 `Resources/libdeflate-COPYING.txt` |
| `unar` / `lsar`（The Unarchiver / XADMaster 内核） | RAR5 等格式的后备读取与解压 | GNU LGPL，见 `Resources/XADMaster-License.txt` 与 `Resources/XADMaster-PATCHED-NOTICE.txt` |
| macOS SwiftUI / AppKit / QuickLook / UniformTypeIdentifiers | 界面与系统集成 | 系统框架 |

本项目自身代码为个人自用项目，未声明开源许可证；仓库公开仅为备份与查阅，不构成商业分发。上述第三方组件的版权归各自作者所有，请在使用与再分发时遵守对应的许可证文本。

---

## 免责声明

这是一个个人使用的工具，按「现状」提供，不保证适用于任何特定用途。解压未知来源的压缩包始终存在风险（路径穿越、超大文件、恶意构造的归档头），请自行判断来源。作者不对数据丢失或任何间接损失负责。
