#!/usr/bin/env python3
"""静态检查 OneZip 中文文案的英文覆盖（专有名词除外；已收口为简体中文 + 英文）。"""
import glob
import json
import re
import sys

ROOT = "Resources/Localization/strings.json"
tables = json.load(open(ROOT))
en = tables.get("en", {})
ALLOW_SAME = {"简体中文", "繁體中文", "繁體中文（香港/台灣）", "English", "OneZip", "ArcZip", "7Z", "TAR", "ZIP", "RAR", "GZ", "BZ2", "XZ", "LZ4", "Zstd", "Quick Look", "Finder"}

def has_cjk(s):
    return any("\u4e00" <= c <= "\u9fff" for c in s)

def unescape_swift(s):
    return (s.replace('\\"', '"').replace("\\'", "'").replace("\\\\", "\\")
             .replace("\\n", "\n").replace("\\r", "\r").replace("\\t", "\t"))

def split_interpolations(raw):
    """把 \\(...) 按括号配平切开，返回字面片段列表。"""
    parts, buf, i = [], [], 0
    while i < len(raw):
        if raw[i:i+2] == "\\(":
            parts.append("".join(buf)); buf = []
            depth, i = 1, i + 2
            while i < len(raw) and depth:
                ch = raw[i]
                if ch == "(": depth += 1
                elif ch == ")": depth -= 1
                elif ch == "\\" and i + 1 < len(raw) and raw[i+1] == "(":
                    depth += 1; i += 1
                i += 1
        else:
            buf.append(raw[i]); i += 1
    parts.append("".join(buf))
    return parts

def escape_pattern(text):
    # Python 3.7+ re.escape 会给空格加反斜杠，在正则里可能不按字面空格处理，这里还原。
    return re.escape(text).replace("\\ ", " ")

# 读取动态翻译规则
loc_src = open("Sources/OneZipCore/OneZipLocalization.swift", encoding="utf-8").read()
rules = []
def unescape_rule(s):
    return s.replace('\\\\', '\\').replace('\\"', '"')
for m in re.finditer(r'\("((?:[^"\\]|\\.)*)",\s*"((?:[^"\\]|\\.)*)"\)', loc_src):
    rules.append((unescape_rule(m.group(1)), unescape_rule(m.group(2))))

def extract_swift_strings(src):
    """提取 Swift 字符串字面量内容（能正确跳过插值里的引号和括号）。"""
    out, i, n = [], 0, len(src)
    while i < n:
        # 跳过行注释
        if src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j + 1
            continue
        # 跳过块注释
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if src.startswith('"""', i):
            j = i + 3
            while j < n and not src.startswith('"""', j):
                if src[j] == "\\":
                    j += 2
                else:
                    j += 1
            out.append((src[i+3:j], src.count("\n", 0, i) + 1))
            i = j + 3
            continue
        if src[i] == '"':
            start = i
            i += 1
            buf = []
            interp_depth = 0
            while i < n:
                ch = src[i]
                if interp_depth > 0:
                    if ch == "(":
                        interp_depth += 1
                    elif ch == ")":
                        interp_depth -= 1
                    buf.append(ch)
                    i += 1
                    continue
                if ch == "\\" and i + 1 < n:
                    if src[i+1] == "(":
                        interp_depth = 1
                        buf.append("\\(")
                        i += 2
                        continue
                    buf.append(ch); buf.append(src[i+1]); i += 2
                    continue
                if ch == '"':
                    i += 1
                    break
                if ch == "\n":
                    # 普通字符串跨行非法，视为结束当前字面量
                    break
                buf.append(ch); i += 1
            out.append(("".join(buf), src.count("\n", 0, start) + 1))
            continue
        i += 1
    return out

files = (glob.glob("Sources/OneZip/*.swift")
         + glob.glob("Sources/OneZipCore/*.swift")
         + glob.glob("Sources/OneZipQuickLook/*.swift"))
files = [f for f in files if not f.endswith("OneZipLocalization.swift")]

issues = []
checked_static = 0
checked_dynamic = 0
for f in sorted(files):
    src = open(f, encoding="utf-8").read()
    literals = extract_swift_strings(src)
    for raw, line in literals:
        if not has_cjk(raw):
            continue
        where = f"{f}:{line}"
        if "\\(" not in raw:
            val = unescape_swift(raw)
            checked_static += 1
            if val not in en:
                issues.append(f"[EN 缺词条] {where}: {val[:80]!r}")
            elif val not in ALLOW_SAME and en[val] == val:
                issues.append(f"[EN 未翻译] {where}: {val[:80]!r}")
            continue
        checked_dynamic += 1
        parts = [unescape_swift(p) for p in split_interpolations(raw)]
        sample = "1".join(parts)
        # 1) 检查 lproj 格式键（把插值位置替换成 .*? 后匹配）
        key_pat = "^" + ".*?".join(escape_pattern(p) for p in parts) + "$"
        matched_key = None
        for k, v in en.items():
            if re.match(key_pat, k, re.S) and (has_cjk(v) is False or k in ALLOW_SAME):
                matched_key = k
                break
        if matched_key:
            continue
        # 2) 检查 dynamicTranslation 正则规则能否命中运行时样例
        matched_rule = False
        for pat, repl in rules:
            try:
                if re.match(pat, sample, re.S):
                    matched_rule = True
                    break
            except re.error:
                continue
        if not matched_rule:
            issues.append(f"[动态无英文模板] {where}: {sample[:100]!r}")

# 表本身完整性
for k, v in en.items():
    if has_cjk(k) and k not in ALLOW_SAME and has_cjk(v):
        issues.append(f"[EN 译文含中文] {k!r} -> {v!r}")

print(f"check-localization: 静态中文 {checked_static} 条，动态中文 {checked_dynamic} 条，EN 词条 {len(en)}")
if issues:
    print(f"发现 {len(issues)} 个问题：")
    for item in issues[:80]:
        print(" -", item)
    sys.exit(1)
print("通过：English 词条表覆盖全部静态与动态中文文案（专有名词除外）")
