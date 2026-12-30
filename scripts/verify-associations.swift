#!/usr/bin/env swift
// K5：只读文件关联验证。仅调用 LaunchServices 查询接口，绝不修改系统默认打开方式。
import AppKit
import CoreServices
import UniformTypeIdentifiers

let extensions = [
    "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
    "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
    "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi", "pkg",
    "001", "002", "z01", "z02", "z03", "z04", "z05", "r00", "r01",
    "dmg", "iso", "war", "itz", "wim", "swm", "esd", "lz4", "zst", "tzst",
    "cbz", "cbt", "cb7", "ear", "epub", "xpi", "nupkg", "whl", "ipa", "vsix", "appx"
]
let targetBundleID = "local.liu.onezip"
let targetName = "OneZip"

func appInfo(_ url: URL?) -> (name: String, bundleID: String, path: String) {
    guard let url else { return ("未关联", "", "") }
    let bundle = Bundle(url: url)
    return (
        url.deletingPathExtension().lastPathComponent,
        bundle?.bundleIdentifier ?? "",
        url.standardizedFileURL.path
    )
}

var oneZipCount = 0
var otherCount = 0
var unknownCount = 0
print("扩展名\tUTI\tLaunchServices 默认程序\tBundleID\tOneZip?")
for ext in extensions {
    guard let type = UTType(filenameExtension: ext) else {
        unknownCount += 1
        print(".\(ext)\t-\t无 UTI\t\t-")
        continue
    }
    var info = appInfo(NSWorkspace.shared.urlForApplication(toOpen: type))
    if let cfURL = LSCopyDefaultApplicationURLForContentType(type.identifier as CFString, .all, nil)?.takeRetainedValue() {
        info = appInfo(cfURL as URL)
    }
    let matched = info.bundleID == targetBundleID || info.name.caseInsensitiveCompare(targetName) == .orderedSame
    if matched { oneZipCount += 1 } else if info.name == "未关联" { unknownCount += 1 } else { otherCount += 1 }
    print(".\(ext)\t\(type.identifier)\t\(info.name)\t\(info.bundleID)\t\(matched ? "是" : "否")")
}
print("\n结论：OneZip 当前默认 \(oneZipCount) 项，其他程序 \(otherCount) 项，未关联/无 UTI \(unknownCount) 项；共 \(extensions.count) 项。本脚本为只读查询，未修改任何系统默认设置。")
