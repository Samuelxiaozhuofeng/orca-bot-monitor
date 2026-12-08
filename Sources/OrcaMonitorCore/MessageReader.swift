import Foundation

/// 读取单条助手完整回复出错时的原因。
public enum MessageReadError: Error, Sendable, Equatable, CustomStringConvertible {
    case empty
    case cli(String)

    public var description: String {
        switch self {
        case .empty: return "没找到这条对话的回复正文"
        case .cli(let msg): return msg
        }
    }
}

extension OrcaParser {
    /// 解析 `orca agent read <id> --limit <n> --json`：取最新一条非空的助手回复全文（保留原始 Markdown 与换行）。
    public static func parseLastAssistantMessage(_ data: Data) throws -> String? {
        let result = try unwrap(data)
        guard let entries = result["entries"] as? [JSON] else {
            throw CLIError.badOutput("agent read 缺少 entries")
        }
        for entry in entries.reversed() {
            guard text(entry["kind"]) == "message",
                  text(entry["role"]) == "assistant",
                  let raw = entry["text"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}

/// 悬停未读卡片时按需读取最后一条助手回复全文（只读，不进入定时刷新）。
/// - 按「机器 + marker（对话@时间）」缓存，同一条只跑一次 `orca agent read`；
/// - 同一时刻最多飞一个 `agent read` 子进程：相同 marker 复用在途请求，不同 marker 排队等上一个结束，
///   等待期间若调用方取消（鼠标已移走）直接放弃，不白起子进程。
public actor FullMessageReader {
    private let runner: CommandRunning
    private let timeout: TimeInterval
    private let limit: Int
    private let maxCacheEntries: Int

    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private var inFlightId: UUID?
    private var inFlightKey: String?
    private var inFlightTask: Task<String, Error>?

    public init(runner: CommandRunning = OrcaCLI(), timeout: TimeInterval = 10,
                limit: Int = 20, maxCacheEntries: Int = 64) {
        self.runner = runner
        self.timeout = timeout
        self.limit = limit
        self.maxCacheEntries = max(1, maxCacheEntries)
    }

    public static func cacheKey(host: HostRef, marker: String) -> String {
        "\(host.key)|\(marker)"
    }

    /// 如果已经缓存了全文，立即返回（不起任何子进程）。
    public func cached(host: HostRef, marker: String) -> String? {
        cache[Self.cacheKey(host: host, marker: marker)]
    }

    /// 供测试或调试预填缓存。
    public func storeCached(_ text: String, host: HostRef, marker: String) {
        remember(text, for: Self.cacheKey(host: host, marker: marker))
    }

    /// 读取最后一条助手回复全文。失败抛错（不缓存失败，方便恢复后重试）。
    public func readLastReply(sessionId: String, marker: String, host: HostRef) async throws -> String {
        let key = Self.cacheKey(host: host, marker: marker)
        if let hit = cache[key] { return hit }

        // 保证同一时刻最多只飞一个子进程：
        // - 同一条在途：直接搭便车等结果；
        // - 别条在途：先等它落完，若等待期间已取消（鼠标移走了）就直接退出。
        while let current = inFlightTask {
            if inFlightKey == key {
                return try await current.value
            }
            _ = try? await current.value
            try Task.checkCancellation()
            if let hit = cache[key] { return hit }
        }

        try Task.checkCancellation()
        let fullId = sessionId.hasPrefix("orca_session_id:") ? sessionId : "orca_session_id:\(sessionId)"
        var args = ["agent", "read", "--id=\(fullId)", "--limit", String(limit), "--json"]
        if let env = host.environmentArg { args += ["--environment", env] }
        let runner = self.runner
        let timeout = self.timeout

        let runId = UUID()
        let task = Task<String, Error> {
            let outcome: Result<String, Error>
            do {
                let data = try await runner.run(args, timeout: timeout)
                if let text = try OrcaParser.parseLastAssistantMessage(data) {
                    outcome = .success(text)
                } else {
                    outcome = .failure(MessageReadError.empty)
                }
            } catch let e as MessageReadError {
                outcome = .failure(e)
            } catch {
                outcome = .failure(MessageReadError.cli("\(error)"))
            }
            // 在唤醒任何等待者之前先清空在途状态并写入缓存，避免 actor 重入时等待者重新拿到已完成的旧任务。
            self.complete(runId: runId, key: key, outcome: outcome)
            return try outcome.get()
        }

        inFlightId = runId
        inFlightKey = key
        inFlightTask = task
        return try await task.value
    }

    private func complete(runId: UUID, key: String, outcome: Result<String, Error>) {
        if inFlightId == runId {
            inFlightId = nil
            inFlightKey = nil
            inFlightTask = nil
        }
        if case .success(let text) = outcome {
            remember(text, for: key)
        }
    }

    private func remember(_ text: String, for key: String) {
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = text
        while cacheOrder.count > maxCacheEntries {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }
}
