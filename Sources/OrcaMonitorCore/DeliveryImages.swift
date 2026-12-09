import Foundation

/// 从机器人回复正文中识别本机交付截图路径（纯函数，不触碰文件系统）。
/// 支持三种常见写法：
/// 1. Markdown 图片或链接：`![图](/a/b.png)`、`[图](file:///a/b%20c.png)`、`![图](</a/b c.png>)`
/// 2. 反引号行内代码：`` `/a/b.png` ``、`` `~/Desktop/a b.png` ``
/// 3. 裸绝对路径（含 `~/` 开头、`file://` 开头及带空格路径）：`截图在 /tmp/my shot/a.png，请看`
/// 按首次出现顺序去重；只认常见图片扩展名（png / jpg / jpeg / gif / webp / heic），不误认网络 URL。
public enum DeliveryImages {
    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    private static let markdownLinkRegex = try! NSRegularExpression(
        pattern: #"!?\[[^\]]*\]\(([^()\n]*(?:\([^()\n]*\)[^()\n]*)*)\)"#
    )
    private static let backtickRegex = try! NSRegularExpression(
        pattern: #"(?<!`)`([^`\n]+)`(?!`)"#
    )
    private static let nonFileURLRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?!file://)[a-z][a-z0-9+.-]*://[^\s)\]>'"`<>，。；;！!？?]+"#
    )
    private static let barePathRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|(?<=[\s(\[{"'：:，,、\[<（【]))((?:file://|~/|/)(?:(?!\s+(?:/|~/|file://))(?:[^\n\r`<>()\[\]"',，。；;！!？?：:]|\([^()\n\r]*\)))*?\.(?:png|jpe?g|gif|webp|heic))(?=$|[\s,，。；;！!？?\)\]>'"`、：:）】])"#
    )
    private static let urlSchemeRegex = try! NSRegularExpression(
        pattern: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#
    )

    public static func extract(from text: String, homeDirectory: String = NSHomeDirectory()) -> [String] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var consumed: [NSRange] = []
        var hits: [(location: Int, path: String)] = []

        // 1. Markdown 图片 / 链接
        for m in markdownLinkRegex.matches(in: text, range: fullRange) {
            consumed.append(m.range)
            let rawTarget = ns.substring(with: m.range(at: 1))
            let cleaned = stripMarkdownTarget(rawTarget)
            if let path = normalizeImagePath(cleaned, homeDirectory: homeDirectory, decodePercent: true) {
                hits.append((m.range.location, path))
            }
        }

        // 2. 反引号行内代码：只有整体就是图片路径才收下并标为已处理；否则放行给后面的网址屏蔽与裸路径扫描（如 `open /tmp/a.png`）
        for m in backtickRegex.matches(in: text, range: fullRange) {
            guard !overlaps(m.range, with: consumed) else { continue }
            let inner = ns.substring(with: m.range(at: 1))
            if let path = normalizeImagePath(inner, homeDirectory: homeDirectory, decodePercent: false) {
                consumed.append(m.range)
                hits.append((m.range.location, path))
            }
        }

        // 3. 屏蔽非 file:// 网络 / 应用链接，避免误把 https://host/a/b.png 中的 /a/b.png 当成本机路径
        for m in nonFileURLRegex.matches(in: text, range: fullRange) {
            if !overlaps(m.range, with: consumed) {
                consumed.append(m.range)
            }
        }

        // 4. 裸路径（支持空格、~/、file://）
        for m in barePathRegex.matches(in: text, range: fullRange) {
            let capRange = m.range(at: 1)
            guard capRange.location != NSNotFound, !overlaps(capRange, with: consumed) else { continue }
            let raw = ns.substring(with: capRange)
            if let path = normalizeImagePath(raw, homeDirectory: homeDirectory, decodePercent: false) {
                hits.append((capRange.location, path))
            }
        }

        hits.sort { $0.location < $1.location }
        var seen = Set<String>()
        var result: [String] = []
        for item in hits where seen.insert(item.path).inserted {
            result.append(item.path)
        }
        return result
    }

    private static func overlaps(_ range: NSRange, with ranges: [NSRange]) -> Bool {
        ranges.contains { NSIntersectionRange($0, range).length > 0 }
    }

    private static func stripMarkdownTarget(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("<"), let end = s.firstIndex(of: ">") {
            return String(s[s.index(after: s.startIndex)..<end])
        }
        // 去掉 Markdown 链接末尾可选的 `"title"` / `'title'`
        for quote in ["\"", "'"] {
            if s.hasSuffix(quote),
               let open = s.dropLast().lastIndex(of: Character(quote)),
               open > s.startIndex,
               s[s.index(before: open)].isWhitespace {
                return String(s[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return s
    }

    private static func normalizeImagePath(_ raw: String, homeDirectory: String, decodePercent: Bool) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let lower = s.lowercased()
        let isFileURL = lower.hasPrefix("file://")
        if isFileURL {
            var afterScheme = String(s.dropFirst("file://".count))
            if afterScheme.lowercased().hasPrefix("localhost/") {
                afterScheme = String(afterScheme.dropFirst("localhost".count))
            }
            guard afterScheme.hasPrefix("/") else { return nil }
            s = afterScheme.removingPercentEncoding ?? afterScheme
        } else {
            let range = NSRange(location: 0, length: (s as NSString).length)
            if urlSchemeRegex.firstMatch(in: s, range: range) != nil {
                return nil
            }
            if decodePercent, let decoded = s.removingPercentEncoding {
                s = decoded
            }
        }

        if s.hasPrefix("~/") {
            let trimmedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
            guard !trimmedHome.isEmpty else { return nil }
            s = trimmedHome + "/" + s.dropFirst(2)
        }

        guard s.hasPrefix("/") else { return nil }
        let standardized = URL(fileURLWithPath: s).standardized.path
        let ext = URL(fileURLWithPath: standardized).pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return nil }
        return standardized
    }
}
