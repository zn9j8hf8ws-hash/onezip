# OneZip Extensions

`OneZipExtensions.xcodeproj` 包含：

- `OneZipFinderSync`：Finder 右键菜单。
- `OneZipQuickLook`：Finder 空格 QuickLook 预览。

修改 `project.yml` 后重新生成工程：

```bash
cd Extensions
xcodegen generate --spec project.yml
```

签名和嵌入宿主应用请执行仓库根目录的：

```bash
scripts/build-extensions.sh
```

扩展需要 Apple Development 签名身份和对应的 Personal Team。QuickLook
对 ZIP、JAR、APK 使用原生目录解析，不依赖子进程；其他格式会尝试复用
OneZip 内置归档引擎，如果沙盒阻止外部进程，则显示明确的错误说明。
