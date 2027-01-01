# 桌面软件应用内自动更新实现说明（以 OneZip 1.0.1 / 1.0.2 为参考）

适用场景：把 macOS 桌面应用（OneZip）这套“检查更新 → 下载 → 校验 → 自动替换并重启”的实现逻辑，移植到其他软件项目中。  
参考实现位置：

- `Sources/OneZip/UpdateChecker.swift`：检查更新、下载、校验、安装、回滚的核心逻辑
- `Sources/OneZip/SettingsView.swift`：「设置 → 关于 → 软件更新」卡片与状态展示
- `Sources/OneZip/OneZipApp.swift`：应用菜单「检查更新…」
- `Sources/OneZip/SystemFeatures.swift`：启动时接入自动检查
- `Resources/Localization/strings.json`、`Resources/Localization/en.lproj/Localizable.strings`：新增文案（仅简体中文 + 英文）

---

## 一、目标行为（用户视角）

1. **启动自动检查**：软件启动后检查一次；如果上次检查不足 7 天则跳过；之后每 7 天检查一次。
2. **只提示，不强制**：发现新版本时弹一次提示，按钮为「查看更新 / 稍后」；同一版本只自动提示一次。
3. **手动检查入口**：
   - 应用菜单：`OneZip → 检查更新…`
   - 设置页：`设置 → 关于 → 软件更新`
4. **关于页更新卡片**：
   - 当前版本徽标（如 `当前版本 V1.0.2`）
   - 「检查更新」按钮
   - 上次检查日期、连接状态（已连接 / 连接失败 / 检查中 / 未检查）
   - 结果卡片，覆盖：检查中、没有更新、发现新版本、正在下载、正在准备更新、下载完成、正在更新、更新失败
5. **发现新版本**：显示版本号、更新说明（清理 Markdown 符号后展示，最多 8 行）、「立即下载更新」按钮。
6. **下载阶段**：显示真实字节进度条、百分比和已下载/总大小（例如 `9.9 MB / 10 MB`）；下载完成后显示 `100%` 和实际文件大小（不能显示 `0 KB`）。
7. **准备阶段**：下载完成后解压、校验版本/签名，校验通过才进入「下载完成 / 可以更新到 Vx.y.z」，按钮变为「更新并重启」。
8. **安装阶段**：点击「更新并重启」后，由独立脚本替换当前 `.app` 并重新打开；成功则清理更新缓存，失败则回滚旧版。
9. **更新失败兜底**：失败卡片提供「重新下载」「选择已下载的安装包…」「打开 GitHub 发布页」。本地安装包同样经过版本、Bundle ID、签名校验。
10. **连接失败提示（原文固定）**：连接不上 GitHub 时提示  
    `请检查联网状态环境，目前网络不支持GitHub连接`
11. **保留用户设置**：更新只替换应用包，偏好设置、钥匙串密码、预设等数据全部保留。

---

## 二、核心设计原则

1. **先下载、先校验，用户确认后才替换**：下载 100% 不自动覆盖当前应用，必须点「更新并重启」。
2. **替换由独立进程执行**：当前应用退出后再替换，避免替换正在运行的 `.app` 导致失败。
3. **替换前备份旧版，失败回滚**：替换失败或新版启动失败，恢复旧版并重新打开。
4. **不轻信下载内容**：校验版本号、Bundle ID、可选 SHA-256、代码签名。
5. **不覆盖用户数据**：只操作应用包本身和更新临时目录。
6. **状态机驱动 UI**：所有界面由 `UpdatePhase` 状态决定，避免多个布尔值互相打架。
7. **固定签名证书**：后续版本尽量使用同一张签名证书，减少系统权限重复询问。
8. **只做简中 + 英文**：新增文本只补简体中文与英文，不做繁体。

---

## 三、状态机

参考实现中的状态：

```swift
enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available(UpdateRelease)
    case downloading(UpdateRelease, Double) // progress 0...1
    case preparing(UpdateRelease?)
    case ready(UpdateRelease)
    case installing(UpdateRelease)
    case failed(String)
}
```

流转关系：

```text
idle
 ├─ 自动/手动检查 → checking
 │     ├─ 有新版本 → available(release)
 │     ├─ 无新版本 → upToDate
 │     └─ 失败 → failed(message)
 │
available(release)
 ├─ 立即下载更新 → downloading(release, 0...1)
 │     ├─ 下载完成 → preparing(release) → 校验通过 → ready(release)
 │     └─ 下载失败 → failed(message)
 │
ready(release)
 └─ 更新并重启
       ├─ 有任务运行/无权限 → 弹窗提示，保持 ready
       └─ 启动安装脚本 → installing(release) → 当前应用退出
```

辅助状态：

- `isBusy`：`checking / downloading / preparing / installing` 为 true
- `isReadyToInstall`：`ready` 为 true
- 忙或已 ready 时，检查按钮和手动检查入口禁用

---

## 四、检查更新逻辑

### 4.1 GitHub API

- 地址：`https://api.github.com/repos/<OWNER>/<REPO>/releases/latest`
- 方法：GET
- 请求头：
  - `Accept: application/vnd.github+json`
  - `User-Agent: OneZip/<currentVersion>`
- 未使用 Token
- 超时：请求 10 秒，资源 15 秒
- 缓存策略：不使用本地缓存（`reloadIgnoringLocalCacheData`）

OneZip 实际配置：

- OWNER/REPO：`zn9j8hf8ws-hash/onezip`
- Bundle ID：`local.liu.onezip`
- 版本来源：`Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")`
- 发布页：`https://github.com/zn9j8hf8ws-hash/onezip/releases`

### 4.2 响应解析

读取字段：

- `tag_name`：用于版本比较，例如 `v1.0.2`
- `name`：显示名称
- `body`：更新说明
- `html_url`：发布页
- `assets[]`：下载资源（`name`、`browser_download_url`、可选 `digest`）

规则：

- 跳过 `draft == true`
- 跳过 `prerelease == true`
- 版本字符串处理：
  - 去掉开头 `v` 或 `V`
  - 去掉第一个 `-` 之后的内容（预发布后缀）
  - 例如 `v1.0.2-beta.1` → `1.0.2`
- 版本比较按数字段比较，不按字符串：
  - `1.0.10 > 1.0.9`
  - 缺失段按 0 处理，如 `1.0` 等价 `1.0.0`
- 无新版本或版本相等 → `upToDate`

### 4.3 选择安装包资源

从 `assets` 里选 ZIP（排除名字包含 `source` 的源码包）：

1. 优先精确匹配：`OneZip-<version>.zip`（忽略大小写）
2. 其次匹配以 `onezip` 开头的 `.zip`
3. 最后取第一个非源码 `.zip`

> 其他软件移植时：发布资源命名要固定规则，例如 `<AppName>-<Version>.zip`，并与更新器的匹配规则保持一致。

### 4.4 自动检查节流

`UserDefaults` 键：

- `updateLastCheckAt`：上次检查的 epoch 时间（Double）
- `updateLastNotifiedVersion`：上次自动弹窗提醒过的版本号（String）

规则：

- 启动后延迟约 1.2 秒调用 `startAutomaticChecks()`
- `checkIfDue()`：
  - 若当前时间距 `updateLastCheckAt` 不足 7 天 → 只安排下一次定时器，不发请求
  - 否则执行自动检查
- 无论检查成功或失败，都会更新 `updateLastCheckAt`
- 下一次自动检查定时器：
  - 已检查过：`max(60 秒, 7天 - 已过去时间)`
  - 未检查过：7 天
- 自动检查发现新版本：
  - 只有 `updateLastNotifiedVersion != version` 才弹提示，避免每次启动重复弹
  - 弹窗前写入 `updateLastNotifiedVersion`
- 手动检查不受 7 天节流限制，也不受自动提醒去重限制

### 4.5 弹窗

发现新版本（自动检查）：

- 标题：`发现新版本 V<version>`
- 正文：更新说明（去掉 Markdown 符号，超过 600 字截断并加 `…`）+ 引导  
  `可在 设置 → 关于 → 软件更新 中下载并更新。`
- 按钮：`查看更新` / `稍后`
- 点「查看更新」：自动打开设置 → 关于页并定位到软件更新卡片

检查失败：

- 标题：`检查更新失败`
- 正文：
  - 网络类错误统一显示：`请检查联网状态环境，目前网络不支持GitHub连接`
  - 其他错误：`检查更新失败：<错误描述>` 或中文可读原因
  - HTTP 非 200：`检查更新失败：GitHub 返回错误（HTTP xxx）。`
  - 数据不可解析：`检查更新失败：无法读取 GitHub 返回的数据。`
- 按钮：`好`

判定为网络连接类错误的 `URLError` 包括：

`timedOut`、`cannotFindHost`、`cannotConnectToHost`、`networkConnectionLost`、`dnsLookupFailed`、`notConnectedToInternet`、`internationalRoamingOff`、`dataNotAllowed`、`secureConnectionFailed`、`serverCertificateUntrusted`

---

## 五、下载与校验

### 5.1 更新目录

根目录：

`~/Library/Application Support/OneZip/Updates/`

每次下载创建独立会话目录：

`session-<UUID>/`

里面存放：

- `OneZip-<version>.zip`：下载的安装包
- `extract/`：解压目录
- `extract/OneZip.app`：解压出的新版本应用
- `previous-OneZip.app`：安装前备份的旧版本（安装脚本创建）
- 安装脚本放在根目录：`install-update-<UUID>.sh`
- 日志：`install.log`（追加写）

### 5.2 下载

- 使用 `URLSessionDownloadDelegate` 的真实下载进度
- 下载前：
  - 创建根目录和 `session-<UUID>`
  - 调用 `cleanupOldSessions(in:)` 清理旧的 `session-*` 和 `install-update-*`
- 下载进度计算：
  - `progress = min(max(written / expected, 0), 0.995)`
  - 下载真正完成时才设为 `1.0` 并进入 `preparing`
- 下载参数：请求超时 30 秒，资源超时 3600 秒
- 下载完成：
  - 把临时下载文件移动到 `session-<UUID>/OneZip-<version>.zip`
  - 记录实际字节数，设置 `downloadReceivedBytes = zipSize`、`downloadTotalBytes = zipSize`
  - 进入 `preparing`
- 下载失败：
  - 网络错误映射为固定提示 `请检查联网状态环境，目前网络不支持GitHub连接`
  - 其他显示 `下载更新失败：<错误描述>`
  - 状态变为 `failed`
- 注意：不要在 `ready` 状态把已下载字节清零，否则完成卡片会显示 `0 KB`。

### 5.3 校验流程（下载包与本地选择包共用）

1. `sessionDir` 内解压 ZIP：`ditto -x -k <zip> <extractDir>`
2. 查找解压结果中的 `OneZip.app`
3. 读取 `Contents/Info.plist`：
   - `CFBundleIdentifier` 必须等于 `local.liu.onezip`
   - `CFBundleShortVersionString` 必须存在
4. 版本校验：
   - 下载更新：解压出的版本必须与 Release 版本相等
   - 本地选择安装包：解压出的版本必须**大于当前版本**
5. 如果 Release 提供了 `digest` 且格式为 `sha256:<hex>`：对 ZIP 计算 SHA-256 并比对
6. 代码签名校验：
   - `codesign --verify --deep --strict <OneZip.app>`
   - 返回码必须为 0
7. 全部通过：
   - 记录 `stagedAppURL = appURL`
   - 记录 `readySessionDir = sessionDir`
   - 设置进度 100%、大小显示为实际文件大小
   - 状态变为 `ready(release)`

本地选择安装包：

- 用 `NSOpenPanel` 选择 `.zip`
- 复制到新的 `session-<UUID>/OneZip-update.zip`
- 走同一套校验流程
- 校验通过后即使没有远端 Release 信息，也构造一个 `UpdateRelease` 用于 UI 展示

失败提示示例：

- `下载的安装包校验失败，请重试。`
- `下载的安装包无法解压或格式不正确。`
- `安装包不是有效的 OneZip 应用。`
- `安装包版本（x）与更新信息（y）不一致。`
- `所选安装包不是比当前版本更新的 OneZip 安装包。`
- `安装包签名校验失败，已取消更新。`

---

## 六、安装、替换与回滚

### 6.1 安装前检查（`installAndRestart()`）

必须满足 `phase == .ready` 且有 `stagedAppURL`、`readySessionDir`，然后：

1. **检查是否有运行中的任务**
   - 任一压缩/解压任务正在运行 → 弹窗：
     - 标题：`暂时无法更新`
     - 正文：`当前有压缩或解压任务正在进行，请等待任务完成后再更新。`
   - 不进入安装
2. **检查当前应用路径**
   - `Bundle.main.bundleURL` 必须以 `.app` 结尾，否则提示移动到“应用程序”文件夹
3. **检查父目录可写**
   - `FileManager.default.isWritableFile(atPath: parent.path)`
   - 不可写 → 提示 `没有权限替换当前 OneZip 应用，请将 OneZip 移到“应用程序”文件夹后再试。`
4. 在 `Updates/` 下写入 `install-update-<UUID>.sh` 并设 `chmod 0755`
5. 用 `/bin/sh` 启动脚本，参数按顺序传入：
   - `1` 当前进程 PID
   - `2` 当前应用路径（TARGET_APP）
   - `3` 新版本暂存应用路径（STAGED_APP）
   - `4` 当前会话目录（SESSION_DIR）
   - `5` 脚本路径（SCRIPT_PATH）
   - `6` 日志路径（LOG_PATH）
6. 状态改为 `.installing(release)`
7. 异步调用 `NSApp.terminate(nil)` 退出当前应用

### 6.2 安装脚本逻辑

脚本执行步骤：

1. 日志追加记录 `[时间] install update start`
2. 等待旧进程退出：每 0.2 秒检查 `kill -0 "$PARENT_PID"`，最多 150 次（约 30 秒）；超时则记录日志并退出
3. 删除会话目录内旧的 `previous-OneZip.app`
4. 若 `TARGET_APP` 存在：把它移到 `SESSION_DIR/previous-OneZip.app` 作为备份；移动失败则记录日志并退出
5. 把 `STAGED_APP` 移到 `TARGET_APP`：
   - 成功：
     - 清除隔离属性：`xattr -dr com.apple.quarantine "$TARGET_APP"`
     - 重新注册：`lsregister -f "$TARGET_APP"`
     - 对三个扩展 `.appex` 执行 `pluginkit -a`
     - 打开新应用：`open "$TARGET_APP"`
     - 等待 3 秒
     - `pgrep -f "$TARGET_APP/Contents/MacOS/OneZip"` 检查新进程是否存在
     - 存在：
       - 记录 `update succeeded`
       - 删除整个 `SESSION_DIR`（含 ZIP、解压文件、旧版备份）
       - 删除 `SCRIPT_PATH`
       - 退出 0
     - 不存在：
       - 记录 `new app did not start; rolling back`
       - 删除 `TARGET_APP`
       - 把 `previous-OneZip.app` 移回 `TARGET_APP`
       - `open` 旧版
       - 退出 1
   - 移动失败：
     - 记录 `replace failed; rolling back`
     - 删除 `TARGET_APP`（若存在）
     - 把备份移回 `TARGET_APP`
     - `open` 旧版
     - 退出 1

### 6.3 下载文件和临时文件何时删除

- **更新成功**：安装脚本删除整个 `session-<UUID>`，其中包括：
  - 下载的 `OneZip-<version>.zip`
  - 解压出的 `extract/OneZip.app`
  - 旧版备份 `previous-OneZip.app`
  - 同时删除 `install-update-<UUID>.sh`
  - 仅保留 `Updates/install.log`
- **更新失败/回滚**：会话目录暂不删除，保留现场；下次下载更新或选择本地安装包时，`cleanupOldSessions` 会删除所有旧的 `session-*` 和 `install-update-*`
- **下载后未安装就退出**：会话目录会留在 `Updates/`，同样等下一次下载/本地选择时清理
- 日志 `install.log` 追加保留，用于排查安装成功或回滚原因

> 移植建议：如果希望更干净，可以在应用启动时也清理超过一定时间的旧会话，或在回滚成功后主动保留/清理资源，但必须确保不删除正在安装或正在拖拽/使用的临时目录。

---

## 七、更新说明文本处理

GitHub Release 的 `body` 通常是 Markdown。OneZip 在弹窗和卡片展示前做了轻量清理：

- 去掉行首的 `#` 标题标记
- 去掉 `**` 加粗标记
- 去掉行内 `` ` `` 代码标记
- Markdown 链接 `[文字](url)` 只保留「文字」
- 列表行 `- ` / `* ` 转成 `• `
- 清理多余空行
- 弹窗最多展示 600 字，超出加 `…`
- 卡片最多展示 8 行

这样用户看到的是可读文本，而不是原始的 `##`、反引号等符号。

---

## 八、签名与发布要求（重要）

1. **固定签名证书**：1.0.1 起使用同一张 Apple Development 证书签名，Team ID 保持固定（OneZip 为 `U9G2LM27F4`）。
2. **不要用 ad-hoc 签名发新版**：更新器会校验 `codesign --verify --deep --strict`，且系统权限/ designated requirement 在签名变化时可能重新弹窗。
3. **未做 Apple 公证**：首次打开或从旧 ad-hoc 版本升级，系统可能提示“无法验证开发者”，可在「系统设置 → 隐私与安全性」点「仍要打开」或执行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/OneZip.app
   ```
4. **Release 必须是正式发布**：更新器请求的是 `/releases/latest`，只取非 draft、非 prerelease 的最新 Release。
5. **Asset 名称一致**：文件名使用 `<AppName>-<版本>.zip`，OneZip 更新器优先匹配 `OneZip-<version>.zip`。
6. **版本号必须递增**：新 Release 版本必须大于用户当前安装版本，否则显示“当前已是最新版”。
7. **不要在开发构建时覆盖用户安装版**：测试或打包发布包时使用跳过安装的构建方式（OneZip 用 `ONEZIP_SKIP_INSTALL=1 ./scripts/build-app.sh`），只生成 `dist` 包并上传 GitHub Release，保留用户当前 `/Applications/OneZip.app` 用于实测更新。

---

## 九、UI 接入细节

### 9.1 应用菜单

在应用菜单 `.appInfo` 分组后添加：

- 标题：`检查更新…`
- 动作：`UpdateChecker.shared.openAboutAndCheck()`

`openAboutAndCheck()` 做的事：

1. 标记 `pendingAboutRequest = true`
2. 发通知 `.oneZipShowAboutSettings`
3. 调起系统设置窗口（SwiftUI Settings scene 在 macOS 上用 `showSettingsWindow:` selector）
4. 延迟 0.25 秒再发一次通知（处理设置窗口刚创建时尚未开始监听的情况）
5. 调用 `checkManually()`

设置页监听通知：

- `onAppear`：如果 `consumePendingAboutRequest()` 为 true，切到 `.about` 页
- `onReceive(.oneZipShowAboutSettings)`：切到 `.about` 页

> 如果目标项目不是 SwiftUI `Settings` scene，而是自定义设置窗口，直接调用自己的“打开设置窗口 + 切到关于页”方法即可，逻辑不变。

### 9.2 关于页“软件更新”卡片

结构建议：

- 标题行：`软件更新` + 右侧绿色胶囊 `当前版本 Vx.y.z`
- 检查行：`检查更新` / `检查 GitHub 是否有新版本` + 右侧按钮
  - 状态为 `checking` 时按钮显示转圈
  - `isBusy || isReadyToInstall` 时禁用
- 信息行：上次检查日期 + 右侧连接状态（颜色：已连接绿色 / 连接失败红色 / 未检查灰色 / 检查中）
- 结果卡片按状态渲染：
  - `idle`：不显示
  - `checking`：转圈 + `正在检查 GitHub 更新…`
  - `upToDate`：绿色徽标 `没有更新`，`当前已是最新版`，`当前版本 Vx，暂时不需要更新。`
  - `available`：蓝色徽标 `发现新版本`，`发现 Vx`，更新说明，`立即下载更新` 或 `打开发布页`（没有下载地址时）
  - `downloading`：进度徽标，`正在下载更新 Vx`，线性进度条，百分比 + 已下载/总大小
  - `preparing`：绿色徽标 `下载完成`，`正在准备更新…`，进度条 100%，`正在校验并解压安装包…`
  - `ready`：绿色徽标 `下载完成`，`可以更新到 Vx`，进度条 100% + 实际大小，`更新并重启`
  - `installing`：转圈 + `正在安装更新并重启…`
  - `failed`：红色徽标 `更新失败`，失败原因，按钮 `重新下载` / `选择已下载的安装包…` / `打开 GitHub 发布页`

### 9.3 主界面显示版本号（1.0.2 新增）

- 在空白欢迎页格式说明行下方增加一行居中版本号
- 读取 `Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")`
- 字体 11pt、灰色、上边距 8pt
- 只显示版本号，不加“版本”前缀

---

## 十、移植到其他软件时的改动清单

对其他 AI 的推荐指令：

1. **先找现有版本号来源、发布渠道和更新入口**：
   - 哪里读取当前版本（如 Info.plist、package.json、Windows 资源版本、CMake 配置等）
   - 当前发布在哪里（GitHub Releases / 官网 / OSS）
   - 当前有没有“设置 → 关于”页面、应用菜单、现有更新逻辑
2. **实现更新状态机**：按本文第三节建立状态，UI 只根据状态渲染，不要用零散布尔值。
3. **实现检查更新**：
   - 请求最新 Release API
   - 解析版本、发布说明、发布页、下载资源
   - 版本比较按数字段
   - 实现 7 天节流与同版本只提醒一次
   - 区分手动检查与自动检查
4. **实现下载与真实进度**：
   - 下载到应用私有缓存/支持目录的独立 session 目录
   - 显示真实字节进度与总大小
   - 下载失败保留可重试状态，不要假装成功
5. **实现完整校验链**：
   - 下载包哈希（如发布方提供）
   - 解压到 session 目录
   - 校验应用标识（Bundle ID / 产品名）
   - 校验版本号与目标版本一致
   - 校验代码签名（macOS `codesign --verify --deep --strict`；Windows 用 Authenticode 校验；Linux 用包签名/哈希校验）
6. **实现安全替换**：
   - 先备份当前应用/可执行文件
   - 由独立脚本或 helper 等待主进程退出后替换
   - 替换后启动并检测新进程是否存活
   - 失败恢复备份并重新打开旧版本
   - 替换期间保护用户数据目录不受影响
7. **实现清理策略**：
   - 成功后删除下载包、解压目录、旧版备份和安装脚本
   - 保留安装日志
   - 失败/取消保留现场并在下一次下载或启动时清理旧会话
8. **接入 UI**：
   - 应用菜单「检查更新…」
   - 设置关于页更新卡片
   - 发现新版本的非强制提示
   - 网络失败提示固定文案与本地安装包兜底
9. **平台差异适配**：
   - **macOS**：`Bundle.main.bundleURL` 替换 `.app`，`codesign --verify --deep --strict`，`open` 启动，`pgrep` 检查进程，`pluginkit` 注册扩展，注意清除 `com.apple.quarantine`
   - **Windows**：运行中的 `.exe` 不能直接覆盖，需要独立 updater/批处理在退出后改名替换；用 `WaitForExit`、`MoveFileEx`、进程检测；校验 Authenticode 签名
   - **Linux**：AppImage 可通过替换 AppImage 文件实现；deb/rpm 需调用包管理器或提示手动安装；校验 SHA-256 / GPG 签名
10. **测试要求**：
    - 不能只测核心逻辑或编译通过
    - 必须实际验证：自动检查、手动检查、发现新版本、真实进度、校验失败拦截、点击更新并重启、替换成功、旧版回滚、缓存清理、设置保留
    - 发布包必须实际解压校验版本与签名，并回下载比对哈希
    - 测试不要覆盖用户真实安装目录，使用临时副本或保留原安装版用于点击更新实测

---

## 十一、OneZip 1.0.1 / 1.0.2 实际发布与验证记录

- `v1.0.1 (Build 22)`：新增应用内检查更新、真实下载进度、自动替换重启与回滚、连接失败提示、本地安装包兜底；修复下载完成显示 `0 KB` 和更新说明 Markdown 符号问题。
- `v1.0.2 (Build 23)`：主界面欢迎页显示版本号。
- 验证：
  - `scripts/test-core.sh`：20 项核心检查通过
  - `scripts/test-rounds.sh`：20/20 轮通过
  - `scripts/check-localization.py`：通过（仅简体中文 + 英文）
  - 旧版临时副本实测自动检查 → 真实进度 → 100% 校验 → 更新并重启 → 替换应用 → 签名校验通过 → 临时目录清理
  - `v1.0.2` 安装包解压后版本 `1.0.2 (23)`，内置 3 个扩展齐全，`codesign --verify --deep --strict` 通过
  - GitHub Release 回下载哈希与本地一致
- 已知未真实验证的边界：
  - 真实断网情况下的提示（按错误码映射验证代码路径）
  - 新版本启动失败时的回滚（脚本逻辑存在，但未做破坏性实测）
