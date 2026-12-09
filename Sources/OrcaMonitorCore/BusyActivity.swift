import Foundation

/// 正在干活的会话此刻的实时动作（来自 `worktree ps --json` 的 `toolName` / `toolInput` / `lastAssistantMessage` / `children`）。
public struct LiveActivity: Hashable, Sendable {
    public var toolName: String?
    public var toolInput: String?
    /// 本轮中途说的最新一句（可能为 nil）。
    public var lastSaid: String?
    /// 正在跑的子帮手个数（`children` 中状态为在跑的条目数）。
    public var runningChildren: Int

    public init(toolName: String? = nil, toolInput: String? = nil,
                lastSaid: String? = nil, runningChildren: Int = 0) {
        self.toolName = toolName
        self.toolInput = toolInput
        self.lastSaid = lastSaid
        self.runningChildren = runningChildren
    }
}

/// 把 `worktree ps` 里原始的工具名和参数翻成非程序员一眼能懂的中文动作（纯函数，方便单测）。
/// 绝不暴露原始命令全文、环境变量或目录路径：
/// - 运行命令类 →「运行命令」
/// - 读文件 / 搜索类 →「查看文件 <文件名>」（只取文件名，不要目录）
/// - 改文件类 →「修改文件 <文件名>」
/// - 派帮手类 →「派帮手：<描述>」
/// - 上网类 →「上网查资料」
/// - 其它 →「使用 <工具名>」；无工具 →「思考中」
/// - 有在跑的 children → 追加「· N 个帮手在跑」
public enum BusyActivity {
    private static let commandTools: Set<String> = [
        "bash", "execute", "shell", "run_command", "run_shell_command",
        "exec_command", "terminal", "shell_command", "command", "write_stdin",
    ]
    private static let readTools: Set<String> = [
        "read", "read_file", "view_file", "view_file_outline", "view_code_item",
        "grep", "grep_search", "ripgrep", "rg", "glob", "find_by_name",
        "list_dir", "ls", "search_files", "file_search", "cat",
    ]
    private static let editTools: Set<String> = [
        "edit", "edit_file", "write", "write_file", "write_to_file",
        "multi_edit", "multiedit", "replace_file_content", "multi_replace_file_content",
        "apply_patch", "notebookedit", "notebook_edit", "create_file", "patch",
    ]
    private static let agentTools: Set<String> = [
        "agent", "task", "invoke_subagent", "subagent", "spawn_agent",
    ]
    private static let webTools: Set<String> = [
        "websearch", "web_search", "search_web", "webfetch", "web_fetch",
        "fetch_url", "read_url_content",
    ]

    /// 简短动作（不带「正在：」前缀，供名下工人子行末尾及拼接「正在：…」共用）。
    public static func describe(_ live: LiveActivity?) -> String {
        let base = describeTool(name: live?.toolName, input: live?.toolInput)
        let children = live?.runningChildren ?? 0
        if children > 0 {
            return "\(base) · \(children) 个帮手在跑"
        }
        return base
    }

    /// 机器人主行的「正在：…」一行。
    public static func activityLine(_ live: LiveActivity?) -> String {
        "正在：" + describe(live)
    }

    /// 机器人本轮中途说过话时的「刚说：…」一行；没有则为 nil。
    public static func lastSaidLine(_ live: LiveActivity?) -> String? {
        guard let raw = live?.lastSaid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let line = Summary.oneLine(raw, max: 60)
        return line.isEmpty ? nil : "刚说：\(line)"
    }

    static func describeTool(name rawName: String?, input rawInput: String?) -> String {
        guard let trimmedName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedName.isEmpty else {
            return "思考中"
        }
        let lower = trimmedName.lowercased()
        if commandTools.contains(lower) {
            return "运行命令"
        }
        if readTools.contains(lower) {
            if let file = extractFileName(from: rawInput) {
                return "查看文件 \(file)"
            }
            return "查看文件"
        }
        if editTools.contains(lower) {
            if let file = extractFileName(from: rawInput) {
                return "修改文件 \(file)"
            }
            return "修改文件"
        }
        if agentTools.contains(lower) {
            if let desc = extractAgentDescription(from: rawInput) {
                return "派帮手：\(desc)"
            }
            return "派帮手"
        }
        if webTools.contains(lower) {
            return "上网查资料"
        }
        return "使用 \(Summary.oneLine(trimmedName, max: 30))"
    }

    /// 从文件路径、JSON 入参或 patch 头里只提纯出文件名；拿不准或含敏感赋值/通配符时返回 nil，绝不漏目录和命令。
    static func extractFileName(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }

        // 1) JSON 入参：只读已知路径键，绝不把整段 JSON 或 pattern 露出来。
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let pathKeys = ["file_path", "path", "target_file", "file", "filename", "absolutepath"]
            let lowered = Dictionary(obj.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            for key in pathKeys {
                if let value = lowered[key] as? String, let file = fileNameFromPath(value) {
                    return file
                }
            }
            return nil
        }

        // 2) apply_patch 格式：从 *** Update/Add/Delete File: <path> 里提文件名。
        if trimmed.hasPrefix("*** ") {
            let prefixes = ["*** Update File:", "*** Add File:", "*** Delete File:"]
            for line in trimmed.split(whereSeparator: \.isNewline) {
                let s = line.trimmingCharacters(in: .whitespaces)
                for p in prefixes where s.hasPrefix(p) {
                    let rest = s.dropFirst(p.count).trimmingCharacters(in: .whitespaces)
                    if let file = fileNameFromPath(rest) { return file }
                }
            }
            return nil
        }

        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return fileNameFromPath(firstLine)
    }

    private static func fileNameFromPath(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        // 含赋值（如 API_KEY=xxx）一律不提，避免误把环境变量或检索表达式当文件名。
        if s.contains("=") { return nil }

        // 去掉外层成对引号。
        let quotes: Set<Character> = ["\"", "'", "`"]
        while s.count >= 2, let first = s.first, let last = s.last, first == last, quotes.contains(first) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !s.isEmpty else { return nil }

        // 去掉末尾的「 (lines 1-50)」或「:101-111」。
        if let range = s.range(of: #"\s+\([^)]*\)$"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        if let range = s.range(of: #":\d+(?:-\d+)?$"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        // 目录路径（斜杠结尾）不作为文件名。
        if s.hasSuffix("/") || s.hasSuffix("\\") { return nil }

        let hasSep = s.contains("/") || s.contains("\\")
        let candidate: String
        if hasSep {
            candidate = s.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        } else {
            // 无路径分隔符时，必须像单个文件名（不含空白、不以 - 开头、带扩展名）。
            guard !s.contains(where: \.isWhitespace), !s.hasPrefix("-"), s.contains(".") else { return nil }
            candidate = s
        }

        let cleaned = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,;"))
        guard !cleaned.isEmpty, cleaned != ".", cleaned != "..", cleaned != "…" else { return nil }
        let forbidden = CharacterSet(charactersIn: "*?[]{}=|&$;<>`\t\r\n")
        if cleaned.rangeOfCharacter(from: forbidden) != nil { return nil }
        if cleaned.contains(" --") || cleaned.contains(" -") { return nil }
        return Summary.oneLine(cleaned, max: 36)
    }

    private static func extractAgentDescription(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        let candidate: String
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let lowered = Dictionary(obj.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            guard let found = ["description", "role", "title"].compactMap({ lowered[$0] as? String })
                .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            candidate = found
        } else {
            candidate = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        }
        guard !isSuspiciousAgentDescription(candidate) else { return nil }
        let line = Summary.oneLine(candidate, max: 36)
        return line.isEmpty ? nil : line
    }

    /// 派帮手描述里若出现路径样子、变量赋值、环境变量、管道/重定向或反引号，视为可疑原始入参，不原样显示。
    private static func isSuspiciousAgentDescription(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return true }
        if s.contains("\\") || s.contains("$") || s.contains("|")
            || s.contains(">") || s.contains("<") || s.contains("`") {
            return true
        }
        // 含 `/` 或 `~` 开头的片段（如 `/Users/...`、`~/...`、`读取 /etc/hosts`、`./run.sh`）。
        if s.range(of: #"(?:^|[\s"'(:：\[])(?:~(?:/|\b)|/[^\s]+|\.\.?/[^\s]+)"#, options: .regularExpression) != nil {
            return true
        }
        // 变量赋值（如 `API_KEY=demo-token`、`TOKEN = abc`）。
        if s.range(of: #"[A-Za-z_][A-Za-z0-9_]*\s*=\s*\S"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }
}

extension OrcaParser {
    /// 解析 `worktree ps` 中单个在忙 agent 的实时动作字段。
    static func parseLiveActivity(_ a: [String: Any], lastSaid: String?) -> LiveActivity {
        let toolName = text(a["toolName"])
        let toolInput = text(a["toolInput"])
        let runningChildren = (a["children"] as? [[String: Any]] ?? []).reduce(0) { count, child in
            let st = (text(child["state"]) ?? "").lowercased()
            let active = st == "working" || st == "running" || st == "in_progress" || st == "active"
            return count + (active ? 1 : 0)
        }
        return LiveActivity(toolName: toolName, toolInput: toolInput, lastSaid: lastSaid, runningChildren: runningChildren)
    }
}
