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

/// 这一轮（最近一条 user 消息之后）主机器人有没有说出正经话。
public enum TurnReplyStatus: Equatable, Sendable {
    /// 本轮静默：没有 assistant 消息，或最新一条 assistant 消息去空白后为空 / 正好是 `NO_REPLY`。
    case silent
    /// 本轮说了正经话（附最新一条正文，保留原始 Markdown 与换行）。
    case spoken(String)
    /// 20 条里既找不到本轮起点 user 消息，也没看到任何 assistant 消息（如连续工具调用超 20 条）：拿不准，照常算未读。
    case indeterminate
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

    /// 解析 `orca agent read <id> --limit 20 --json`：判断本轮（最后一条 user 消息之后）主机器人是否静默。
    /// - 存在 user 消息：只看其后最新一条 assistant 消息；没有，或去空白后为空 / 正好是 `NO_REPLY` → `.silent`，否则 `.spoken`。
    /// - 20 条里没有 user 消息：若存在 assistant 消息（一定属于本轮），按最新一条判 `.silent` / `.spoken`；
    ///   一条 assistant 也没有（如全是工具调用）→ `.indeterminate`（宁可多提醒，不丢消息）。
    public static func parseLatestTurnReply(_ data: Data) throws -> TurnReplyStatus {
        let result = try unwrap(data)
        guard let entries = result["entries"] as? [JSON] else {
            throw CLIError.badOutput("agent read 缺少 entries")
        }
        let lastUserIdx = entries.lastIndex {
            text($0["kind"]) == "message" && text($0["role"]) == "user"
        }
        let slice: ArraySlice<JSON> = lastUserIdx.map { entries[($0 + 1)...] } ?? entries[...]
        let lastAssistant = slice.last {
            text($0["kind"]) == "message" && text($0["role"]) == "assistant"
        }
        guard let entry = lastAssistant else {
            return lastUserIdx != nil ? .silent : .indeterminate
        }
        let trimmed = (entry["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "NO_REPLY" {
            return .silent
        }
        return .spoken(trimmed)
    }
}

/// 按需读取助手回复与本轮静默判定（只读，不进入定时刷新）。
/// - 按「机器 + marker（对话@时间）」内存缓存，同一条只跑一次 `orca agent read`；
/// - 同一台机器同一时刻最多飞一个 `agent read` 子进程（本机与 VPS 各自独立，VPS 慢或超时不拖住本机）：
///   相同 marker 复用在途请求，不同 marker 排队等上一个结束，等待期间若调用方取消直接放弃，不白起子进程；
/// - 读取失败不缓存（由调用方决定是否重试）。
public actor FullMessageReader {
    private struct InFlight {
        let id: UUID
        let key: String
        let task: Task<Data, Error>
    }

    private let runner: CommandRunning
    private let timeout: TimeInterval
    private let limit: Int
    private let maxCacheEntries: Int

    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private var turnCache: [String: TurnReplyStatus] = [:]
    private var turnCacheOrder: [String] = []
    private var inFlightByHost: [String: InFlight] = [:]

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

    /// 如果已经缓存了本轮静默判定结果，立即返回（不起任何子进程）。
    public func cachedTurnReply(host: HostRef, marker: String) -> TurnReplyStatus? {
        turnCache[Self.cacheKey(host: host, marker: marker)]
    }

    /// 供测试或调试预填缓存。
    public func storeCached(_ text: String, host: HostRef, marker: String) {
        rememberText(text, for: Self.cacheKey(host: host, marker: marker))
    }

    /// 读取最后一条助手回复全文。失败抛错（不缓存失败，方便恢复后重试）。
    public func readLastReply(sessionId: String, marker: String, host: HostRef) async throws -> String {
        let key = Self.cacheKey(host: host, marker: marker)
        if let hit = cache[key] { return hit }

        guard let data = try await fetchData(sessionId: sessionId, marker: marker, host: host,
                                             cachedHit: { self.cache[key] != nil }) else {
            return cache[key]!
        }
        do {
            if let text = try OrcaParser.parseLastAssistantMessage(data) {
                rememberText(text, for: key)
                return text
            }
            throw MessageReadError.empty
        } catch let e as MessageReadError {
            throw e
        } catch {
            throw MessageReadError.cli("\(error)")
        }
    }

    /// 判断本轮主机器人是否静默（仅在系统类消息唤醒且出现新 marker 时按需调用）。
    /// - 同一个 `(host, marker)` 内存缓存，只读一次；若本轮说了正经话，同时写入全文缓存供悬停 / 岛复用；
    /// - 读取或解析失败抛错且不缓存。
    public func checkTurnReply(sessionId: String, marker: String, host: HostRef) async throws -> TurnReplyStatus {
        let key = Self.cacheKey(host: host, marker: marker)
        if let hit = turnCache[key] { return hit }

        guard let data = try await fetchData(sessionId: sessionId, marker: marker, host: host,
                                             cachedHit: { self.turnCache[key] != nil }) else {
            return turnCache[key]!
        }
        do {
            let status = try OrcaParser.parseLatestTurnReply(data)
            rememberTurn(status, for: key)
            if case .spoken(let text) = status {
                rememberText(text, for: key)
            }
            return status
        } catch {
            throw MessageReadError.cli("\(error)")
        }
    }

    /// 同一台机器同一时刻只飞一个 `agent read`；同 marker 合并请求，不同 marker 排队且取消时不白跑；
    /// 不同机器（本机 vs VPS）各自独立，互不阻塞。
    private func fetchData(sessionId: String, marker: String, host: HostRef,
                           cachedHit: () -> Bool) async throws -> Data? {
        let hostKey = host.key
        let key = Self.cacheKey(host: host, marker: marker)

        while let current = inFlightByHost[hostKey] {
            if current.key == key {
                return try await current.task.value
            }
            _ = try? await current.task.value
            try Task.checkCancellation()
            if cachedHit() { return nil }
        }

        if cachedHit() { return nil }
        try Task.checkCancellation()

        let fullId = sessionId.hasPrefix("orca_session_id:") ? sessionId : "orca_session_id:\(sessionId)"
        var args = ["agent", "read", "--id=\(fullId)", "--limit", String(limit), "--json"]
        if let env = host.environmentArg { args += ["--environment", env] }
        let runner = self.runner
        let timeout = self.timeout

        let runId = UUID()
        let task = Task<Data, Error> {
            let outcome: Result<Data, Error>
            do {
                outcome = .success(try await runner.run(args, timeout: timeout))
            } catch let e as MessageReadError {
                outcome = .failure(e)
            } catch {
                outcome = .failure(MessageReadError.cli("\(error)"))
            }
            // 在唤醒任何等待者之前先清空在途状态，避免 actor 重入时等待者重新拿到已完成的旧任务。
            self.finishInFlight(hostKey: hostKey, runId: runId)
            return try outcome.get()
        }

        inFlightByHost[hostKey] = InFlight(id: runId, key: key, task: task)
        return try await task.value
    }

    private func finishInFlight(hostKey: String, runId: UUID) {
        if inFlightByHost[hostKey]?.id == runId {
            inFlightByHost.removeValue(forKey: hostKey)
        }
    }

    private func rememberText(_ text: String, for key: String) {
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = text
        while cacheOrder.count > maxCacheEntries {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func rememberTurn(_ status: TurnReplyStatus, for key: String) {
        if turnCache[key] == nil {
            turnCacheOrder.append(key)
        }
        turnCache[key] = status
        while turnCacheOrder.count > maxCacheEntries {
            let oldest = turnCacheOrder.removeFirst()
            turnCache.removeValue(forKey: oldest)
        }
    }
}
