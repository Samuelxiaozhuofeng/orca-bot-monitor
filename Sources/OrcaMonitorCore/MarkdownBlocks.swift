import Foundation

/// 轻量级 Markdown 块级语法树（零第三方依赖），行内样式交给 `AttributedString(markdown:)` 渲染。
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bulletList([ListItem])
    case orderedList([OrderedItem])
    case codeBlock(language: String?, code: String)
    case quote([MarkdownBlock])
    case table(headers: [String], alignments: [TableAlignment], rows: [[String]])
    case divider

    public struct ListItem: Equatable, Sendable {
        public var text: String
        public var level: Int
        /// 任务列表勾选状态（`- [ ]` / `- [x]`）；普通列表项为 nil。
        public var checked: Bool?

        public init(text: String, level: Int = 0, checked: Bool? = nil) {
            self.text = text; self.level = level; self.checked = checked
        }
    }

    public struct OrderedItem: Equatable, Sendable {
        public var number: Int
        public var text: String
        public var level: Int

        public init(number: Int, text: String, level: Int = 0) {
            self.number = number; self.text = text; self.level = level
        }
    }

    public enum TableAlignment: Equatable, Sendable {
        case leading, center, trailing
    }
}

/// 轻量块级 Markdown 解析器：支持标题、无序/有序列表（含缩进与任务项）、围栏代码块、引用、GFM 表格、分隔线与段落。
public enum MarkdownParser {
    public static func parse(_ input: String) -> [MarkdownBlock] {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            if isBlank(line) {
                i += 1
                continue
            }

            // 1. 围栏代码块（``` 或 ~~~）
            if let fence = parseFenceOpen(line) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if isFenceClose(lines[i], char: fence.char, count: fence.count) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. ATX 标题（# ~ ######）
            if let h = parseHeading(line) {
                blocks.append(.heading(level: h.level, text: h.text))
                i += 1
                continue
            }

            // 3. 分隔线（--- / *** / ___），放在列表前避免把 `---` 当成无序列表
            if isDivider(line) {
                blocks.append(.divider)
                i += 1
                continue
            }

            // 4. GFM 表格（表头行 + 分隔对齐行 + 若干数据行）
            if i + 1 < lines.count, let table = parseTable(lines: lines, start: i) {
                blocks.append(.table(headers: table.headers, alignments: table.alignments, rows: table.rows))
                i = table.nextIndex
                continue
            }

            // 5. 引用块（> ...），递归解析内部块
            if isQuoteLine(line) {
                var inner: [String] = []
                while i < lines.count, isQuoteLine(lines[i]) {
                    inner.append(stripQuotePrefix(lines[i]))
                    i += 1
                }
                let nested = parse(inner.joined(separator: "\n"))
                if !nested.isEmpty {
                    blocks.append(.quote(nested))
                }
                continue
            }

            // 6. 无序列表（- / * / +）
            if parseBulletItem(line) != nil {
                var items: [MarkdownBlock.ListItem] = []
                while i < lines.count {
                    if let item = parseBulletItem(lines[i]) {
                        items.append(item)
                        i += 1
                    } else if !isBlank(lines[i]), !startsOtherBlock(lines, at: i),
                              leadingSpaces(lines[i]) >= 2, !items.isEmpty {
                        let cont = lines[i].trimmingCharacters(in: .whitespaces)
                        items[items.count - 1].text += "\n" + cont
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(items))
                continue
            }

            // 7. 有序列表（1. / 2)）
            if parseOrderedItem(line) != nil {
                var items: [MarkdownBlock.OrderedItem] = []
                while i < lines.count {
                    if let item = parseOrderedItem(lines[i]) {
                        items.append(item)
                        i += 1
                    } else if !isBlank(lines[i]), !startsOtherBlock(lines, at: i),
                              leadingSpaces(lines[i]) >= 2, !items.isEmpty {
                        let cont = lines[i].trimmingCharacters(in: .whitespaces)
                        items[items.count - 1].text += "\n" + cont
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.orderedList(items))
                continue
            }

            // 8. 普通段落：收集到空行或下一个块起始处为止
            var para: [String] = []
            while i < lines.count, !isBlank(lines[i]) {
                if !para.isEmpty && startsOtherBlock(lines, at: i) { break }
                para.append(lines[i].trimmingCharacters(in: .whitespaces))
                i += 1
            }
            if !para.isEmpty {
                blocks.append(.paragraph(para.joined(separator: "\n")))
            }
        }

        return blocks
    }

    // MARK: - 块级识别辅助

    private static func isBlank(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func leadingSpaces(_ s: String) -> Int {
        var count = 0
        for ch in s {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 2 }
            else { break }
        }
        return count
    }

    private static func startsOtherBlock(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if parseFenceOpen(line) != nil { return true }
        if parseHeading(line) != nil { return true }
        if isDivider(line) { return true }
        if isQuoteLine(line) { return true }
        if parseBulletItem(line) != nil { return true }
        if parseOrderedItem(line) != nil { return true }
        if index + 1 < lines.count, parseTable(lines: lines, start: index) != nil { return true }
        return false
    }

    private static func parseFenceOpen(_ line: String) -> (char: Character, count: Int, language: String?)? {
        guard leadingSpaces(line) <= 3 else { return nil }
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        // 反引号围栏的 info string 不能包含反引号（避免把行内代码误判为代码块）
        if first == "`" && rest.contains("`") { return nil }
        let lang = rest.split(separator: " ").first.map(String.init)
        return (first, count, (lang?.isEmpty ?? true) ? nil : lang)
    }

    private static func isFenceClose(_ line: String, char: Character, count: Int) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= count, trimmed.allSatisfy({ $0 == char }) else { return false }
        return true
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        guard leadingSpaces(line) <= 3 else { return nil }
        let s = line.drop(while: { $0 == " " || $0 == "\t" })
        let hashes = s.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let after = s.dropFirst(hashes)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var title = after.trimmingCharacters(in: .whitespaces)
        // 去掉可选的尾部 `#`（如 `## 标题 ##`）
        while title.hasSuffix("#") {
            let stripped = title.dropLast()
            if stripped.isEmpty || stripped.last == " " || stripped.last == "\t" || stripped.last == "#" {
                title = String(stripped)
            } else {
                break
            }
        }
        title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func isDivider(_ line: String) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        let compact = line.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let ch = compact.first, ch == "-" || ch == "*" || ch == "_" else { return false }
        return compact.allSatisfy { $0 == ch }
    }

    private static func isQuoteLine(_ line: String) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        return line.drop(while: { $0 == " " || $0 == "\t" }).first == ">"
    }

    private static func stripQuotePrefix(_ line: String) -> String {
        let after = line.drop(while: { $0 == " " || $0 == "\t" }).dropFirst()
        if after.first == " " { return String(after.dropFirst()) }
        return String(after)
    }

    private static func parseBulletItem(_ line: String) -> MarkdownBlock.ListItem? {
        let indent = leadingSpaces(line)
        let s = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = s.first, first == "-" || first == "*" || first == "+" else { return nil }
        let after = s.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        var checked: Bool? = nil
        if text.hasPrefix("[ ] ") {
            checked = false
            text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
            checked = true
            text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        }
        return MarkdownBlock.ListItem(text: text, level: min(3, indent / 2), checked: checked)
    }

    private static func parseOrderedItem(_ line: String) -> MarkdownBlock.OrderedItem? {
        let indent = leadingSpaces(line)
        let s = line.drop(while: { $0 == " " || $0 == "\t" })
        let digits = s.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 6, let num = Int(digits) else { return nil }
        let afterDigits = s.dropFirst(digits.count)
        guard let delim = afterDigits.first, delim == "." || delim == ")" else { return nil }
        let after = afterDigits.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        let text = after.trimmingCharacters(in: .whitespaces)
        return MarkdownBlock.OrderedItem(number: num, text: text, level: min(3, indent / 2))
    }

    // MARK: - GFM 表格

    private static func parseTable(lines: [String], start: Int) -> (headers: [String], alignments: [MarkdownBlock.TableAlignment], rows: [[String]], nextIndex: Int)? {
        let headerLine = lines[start]
        let sepLine = lines[start + 1]
        guard headerLine.contains("|"), sepLine.contains("|") else { return nil }
        let headers = splitTableRow(headerLine)
        guard headers.count >= 2 else { return nil }
        guard let alignments = parseTableSeparator(sepLine, expectedColumns: headers.count) else { return nil }

        var rows: [[String]] = []
        var i = start + 2
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) || !line.contains("|") { break }
            if parseFenceOpen(line) != nil || parseHeading(line) != nil || isQuoteLine(line) { break }
            var cells = splitTableRow(line)
            if cells.count < headers.count {
                cells += Array(repeating: "", count: headers.count - cells.count)
            } else if cells.count > headers.count {
                cells = Array(cells.prefix(headers.count))
            }
            rows.append(cells)
            i += 1
        }
        return (headers, alignments, rows, i)
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }

        var cells: [String] = []
        var cur = ""
        var inCode = false
        var escaped = false
        for ch in s {
            if escaped {
                cur.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "`" {
                inCode.toggle()
                cur.append(ch)
                continue
            }
            if ch == "|" && !inCode {
                cells.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if escaped { cur.append("\\") }
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableSeparator(_ line: String, expectedColumns: Int) -> [MarkdownBlock.TableAlignment]? {
        let cells = splitTableRow(line)
        guard cells.count == expectedColumns else { return nil }
        var alignments: [MarkdownBlock.TableAlignment] = []
        for raw in cells {
            let c = raw.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let left = c.hasPrefix(":")
            let right = c.hasSuffix(":")
            let core = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            if left && right { alignments.append(.center) }
            else if right { alignments.append(.trailing) }
            else { alignments.append(.leading) }
        }
        return alignments
    }
}
