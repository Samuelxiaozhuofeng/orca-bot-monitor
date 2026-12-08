import Foundation

/// 一轮刷新：本机和各远程环境并行查询；远程有总时限，超时只把它标成连不上，不拖慢本机。
/// 只调用只读命令（worktree ps、bot item list、bot list）。
/// 省电：等你拍板和 bot 列表只在调度说要读（或上次没读全 / 新出现 bot）时才读。
public actor MonitorFetcher {
    /// 这一轮这台机器要读什么（ps 每轮都读）。
    public struct Want: Sendable, Equatable {
        /// 重读每个机器人的等你拍板；false 时沿用上次读全的（新出现的、上次没读到的机器人照样读）。
        public var items: Bool
        /// 重查 bot 列表拿 id；false 时用记住的（有机器人还没 id 照样查）。
        public var botList: Bool
        public init(items: Bool = true, botList: Bool = true) { self.items = items; self.botList = botList }
        public static let full = Want()
    }
    public struct Timeouts: Sendable {
        /// 本机一轮的总时限。
        public var localTotal: TimeInterval = 20
        /// 远程一轮的总时限。
        public var remoteTotal: TimeInterval = 10
        /// 剩余时间少于这个就不再补查事项。
        public var minItemBudget: TimeInterval = 0.5
        public init() {}
    }

    private let runner: CommandRunning
    private let timeouts: Timeouts
    /// 上一轮看到的每台机器的 bot 名，用来让「等你拍板」查询与 ps 并行。
    private var knownBots: [String: [String]] = [:]
    /// 已知的远程环境（从本机 ps 的 hostScope 里发现）。
    private var knownRemotes: [String]
    /// 每台机器、每个 bot 上一次查成功的等你拍板事项；某 bot 这轮没查到就沿用。
    private var lastItems: [String: [String: [NeedsYouItem]]] = [:]
    /// 每台机器上一次完整查成功的结果（远程在途、或这轮没读全时沿用）。
    private var lastGood: [String: HostSnapshot] = [:]
    /// 还没回来的远程查询（同一环境同一时刻只跑一个）。
    private var remoteInFlight: Set<String> = []
    /// 每台机器的 bot 名 → id（`bot list` 最近一次查成功的整份结果，跳转链接要用；查不到就沿用）。
    private var botIds: [String: [String: String]] = [:]
    /// 每台机器 bot list 查询的代次：晚到的旧查询结果不覆盖新的。
    private var botIdGen: [String: Int] = [:]
    /// 每台机器上一轮事项没查到、沿用的 bot（下一轮不管要不要读事项都补读它们）。
    private var lastStale: [String: Set<String>] = [:]
    /// 有 bot 还没 id 时 bot 列表最多多等这么久，等不到就先用记住的 id，结果留给下一轮。
    static let botIdGrace: TimeInterval = 0.8
    /// id 都已记住时只稍等一下（平常 bot list 和 ps 一样快，早就回来了）。
    static let botIdShortGrace: TimeInterval = 0.2

    public init(runner: CommandRunning = OrcaCLI(), timeouts: Timeouts = Timeouts(), remotes: [String] = []) {
        self.runner = runner
        self.timeouts = timeouts
        self.knownRemotes = remotes
    }

    /// 并行查询所有机器。每台机器查完立刻回调 `onHost`（本机不用等远程）；全部结束后返回整轮结果。
    /// local / remote 为 nil 表示这一轮不读本机 / 远程（调度把两边分开定节奏）。
    public func fetchAll(now: Date = Date(), local: Want? = .full, remote: Want? = .full,
                         onHost: @escaping @Sendable (HostSnapshot) async -> Void = { _ in }) async -> MonitorSnapshot {
        let initialRemotes = remote == nil ? [] : knownRemotes
        var results: [HostSnapshot] = []
        await withTaskGroup(of: HostSnapshot.self) { group in
            if let local {
                group.addTask { await self.fetchHost(.local, deadline: Date().addingTimeInterval(self.timeouts.localTotal), want: local) }
            }
            if let remote {
                for env in initialRemotes {
                    group.addTask { await self.fetchRemote(env, want: remote) }
                }
            }
            for await snap in group {
                results.append(snap)
                await onHost(snap)
                if snap.host == .local, let remote {
                    // 本机 ps 可能刚发现新的远程环境：马上补查。
                    for env in knownRemotes where !initialRemotes.contains(env) {
                        group.addTask { await self.fetchRemote(env, want: remote) }
                    }
                }
            }
        }
        let order = [HostRef.local] + knownRemotes.map { HostRef.remote($0) }
        let sorted = order.compactMap { h in results.first { $0.host == h } }
        return MonitorSnapshot(hosts: sorted, takenAt: now)
    }

    /// 已知的远程环境（本机 ps 发现的）。
    public var remotes: [String] { knownRemotes }

    /// 远程：上一次还没回来就不再起新查询，直接沿用上次结果并标「读取中」；
    /// 否则在总时限内查，到点算连不上（在途的查询继续跑完，结果留给下一轮沿用）。
    private func fetchRemote(_ env: String, want: Want) async -> HostSnapshot {
        let host = HostRef.remote(env)
        if remoteInFlight.contains(env) {
            if var last = lastGood[host.key] {
                last.isLoading = true
                last.elapsed = 0
                return last
            }
            return HostSnapshot(host: host, reachable: false, isLoading: true, errorMessage: "读取中")
        }
        remoteInFlight.insert(env)
        let budget = timeouts.remoteTotal
        let start = Date()
        let deadline = start.addingTimeInterval(budget)
        let race = FirstResult<HostSnapshot>()
        let progress = Progress()
        return await withCheckedContinuation { cont in
            race.install(cont)
            let timerTask = Task {
                try? await Task.sleep(for: .seconds(budget), tolerance: .seconds(min(0.2, budget * 0.1)))
                guard !Task.isCancelled else { return }
                race.offer(self.deadlineSnapshot(host, progress: progress, start: start, budget: budget))
            }
            Task {
                let snap = await self.fetchHost(host, deadline: deadline, want: want, progress: progress)
                timerTask.cancel()
                self.finishRemote(env)
                race.offer(snap)
            }
        }
    }

    private func finishRemote(_ env: String) { remoteInFlight.remove(env) }

    /// 后台查 bot 列表拿 id（每轮都查，只读、开销小）：查成功就整份替换这台机器的记录，
    /// 晚到的留给下一轮；比它新的查询已经发出时丢掉。失败不影响这轮其它结果。
    private func startBotIdFetch(_ host: HostRef, env: [String], deadline: Date,
                                 progress: Progress) -> Pending<[String: String]> {
        let gen = (botIdGen[host.key] ?? 0) + 1
        botIdGen[host.key] = gen
        let box = Pending<[String: String]>()
        let runner = self.runner
        Task {
            let ids = try? OrcaParser.parseBotIds(
                try await runner.run(["bot", "list", "--json"] + env, timeout: max(0.1, deadline.timeIntervalSinceNow)))
            if let ids, self.acceptBotIds(host, gen: gen, ids) { progress.setIds(ids) }
            box.set(ids)
        }
        return box
    }

    private func acceptBotIds(_ host: HostRef, gen: Int, _ ids: [String: String]) -> Bool {
        guard botIdGen[host.key] == gen else { return false }
        botIds[host.key] = ids
        return true
    }

    /// 到点时：ps 已读完就用它和已读完的事项出结果（没读完的 bot 沿用上次事项），否则算连不上。
    private func deadlineSnapshot(_ host: HostRef, progress: Progress, start: Date, budget: TimeInterval) -> HostSnapshot {
        let (ps, fetched) = progress.read()
        guard let ps else {
            return .unreachable(host, elapsed: Date().timeIntervalSince(start), error: CLIError.timedOut(budget).description)
        }
        var filled = ps
        filled.fillBotIds(progress.ids())
        return assemble(host, ps: filled, fetched: fetched, start: start)
    }

    private func envArgs(_ host: HostRef) -> [String] {
        host.environmentArg.map { ["--environment", $0] } ?? []
    }

    func fetchHost(_ host: HostRef, deadline: Date, want: Want = .full, progress: Progress = Progress()) async -> HostSnapshot {
        let start = Date()
        let known = knownBots[host.key] ?? []
        let had = lastItems[host.key] ?? [:]
        let stale = lastStale[host.key] ?? []
        // 不重读事项时：上一轮读全的沿用（算新鲜），没读全 / 从没读过的照样读。
        let guessedBots = want.items ? known : known.filter { had[$0] == nil || stale.contains($0) }
        let runner = self.runner
        let env = envArgs(host)
        if !want.items {
            // 沿用的先记进进度：远程到点出部分结果时它们也算这轮的（不标「沿用」）。
            for (name, got) in had where !guessedBots.contains(name) { progress.setItems(name, got) }
        }

        // ps 与「上一轮已知 bot 的等你拍板」并行。
        async let psResult = Self.fetchPS(runner: runner, host: host, env: env, deadline: deadline)
        async let guessedItems = Self.fetchItems(runner: runner, bots: guessedBots, host: host, env: env,
                                                 deadline: deadline, progress: progress)

        // bot id：先用上次记住的，本轮查到的优先；不到时候、id 也都齐全就不查。
        let savedIds = botIds[host.key] ?? [:]
        progress.setIds(savedIds)
        let needIds = want.botList || savedIds.isEmpty || known.contains { savedIds[$0] == nil }
        let idFetch = needIds ? startBotIdFetch(host, env: env, deadline: deadline, progress: progress) : nil

        var ps: OrcaParser.PSResult
        do {
            ps = try await psResult
        } catch PSIncomplete.truncated {
            _ = await guessedItems
            return keptLast(host, elapsed: Date().timeIntervalSince(start))
        } catch {
            _ = await guessedItems
            return .unreachable(host, elapsed: Date().timeIntervalSince(start), error: "\(error)")
        }
        progress.setPS(ps)
        let names = ps.bots.map(\.name)
        knownBots[host.key] = names
        if host == .local {
            for env in ps.remoteEnvironments where !knownRemotes.contains(env) { knownRemotes.append(env) }
        }

        var fetched = await guessedItems
        if !want.items {
            for name in names where !guessedBots.contains(name) { if let got = had[name] { fetched[name] = .some(got) } }
        }
        let missing = names.filter { fetched[$0] == nil && !guessedBots.contains($0) }
        if !missing.isEmpty && deadline.timeIntervalSinceNow >= timeouts.minItemBudget {
            let more = await Self.fetchItems(runner: runner, bots: missing, host: host, env: env,
                                             deadline: deadline, progress: progress)
            fetched.merge(more) { a, _ in a }
        }
        var idFetchNow = idFetch
        if idFetchNow == nil, ps.bots.contains(where: { savedIds[$0.name] == nil }) {
            idFetchNow = startBotIdFetch(host, env: env, deadline: deadline, progress: progress)   // 出现了还没 id 的新 bot
        }
        if let idFetchNow {
            let ids = progress.ids()
            let grace = ps.bots.contains { ids[$0.name] == nil } ? Self.botIdGrace : Self.botIdShortGrace
            _ = await idFetchNow.wait(upTo: min(grace, deadline.timeIntervalSinceNow))
        }
        ps.fillBotIds(progress.ids())
        let snap = assemble(host, ps: ps, fetched: fetched, start: start)
        lastGood[host.key] = snap
        return snap
    }

    /// 这轮没读全：沿用上次完整的结果并标「没读全」（不参与通知比较）；从没读全过就什么都不显示。
    private func keptLast(_ host: HostRef, elapsed: TimeInterval) -> HostSnapshot {
        var snap = lastGood[host.key] ?? HostSnapshot(host: host, reachable: false)
        snap.isStale = true
        snap.isLoading = false
        snap.elapsed = elapsed
        snap.errorMessage = "工作区列表这次没读全，先显示上次的结果"
        return snap
    }

    /// 合并：查成功的 bot 用新结果；没查成功（或还没查完）的沿用上次成功的结果并记下来。
    private func assemble(_ host: HostRef, ps: OrcaParser.PSResult, fetched: [String: [NeedsYouItem]?],
                          start: Date) -> HostSnapshot {
        let names = ps.bots.map(\.name)
        var perBot = lastItems[host.key] ?? [:]
        var stale = Set<String>()
        var items: [NeedsYouItem] = []
        for name in names {
            if let got = fetched[name] ?? nil {
                perBot[name] = got
                items += got
            } else {
                stale.insert(name)
                items += perBot[name] ?? []
            }
        }
        lastItems[host.key] = perBot.filter { names.contains($0.key) }
        lastStale[host.key] = stale
        items.sort { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return HostSnapshot(host: host, reachable: true, bots: ps.bots, looseWorkers: ps.looseWorkers,
                            needsYou: items, staleItemBots: stale, elapsed: Date().timeIntervalSince(start),
                            errorMessage: stale.isEmpty ? nil : "部分 bot 的等你拍板这次没查到，先显示上次的")
    }

    enum PSIncomplete: Error { case truncated }

    /// 全部工作区（不按时间筛，面板自己按时间分区）；被截断就按总数补齐，补不齐就报没读全，不交出残页。
    static func fetchPS(runner: CommandRunning, host: HostRef, env: [String], deadline: Date) async throws -> OrcaParser.PSResult {
        let base = ["worktree", "ps", "--json"]
        let first = try OrcaParser.parsePS(
            try await runner.run(base + env, timeout: max(0.1, deadline.timeIntervalSinceNow)), host: host)
        guard first.truncated else { return first }
        guard first.totalCount > 0, deadline.timeIntervalSinceNow > 0.3 else { throw PSIncomplete.truncated }
        let full = try? OrcaParser.parsePS(
            try await runner.run(base + ["--limit", String(first.totalCount)] + env,
                                 timeout: deadline.timeIntervalSinceNow), host: host)
        guard let full, !full.truncated else { throw PSIncomplete.truncated }
        return full
    }

    /// 每个 bot 的结果：查成功为事项列表（可能为空），没查成功为 nil。会按 nextCursor 翻页，共用截止时间。
    static func fetchItems(runner: CommandRunning, bots: [String], host: HostRef, env: [String],
                           deadline: Date, progress: Progress? = nil) async -> [String: [NeedsYouItem]?] {
        guard !bots.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, [NeedsYouItem]?).self) { group in
            for bot in bots {
                group.addTask { (bot, await fetchBotItems(runner: runner, bot: bot, host: host, env: env, deadline: deadline)) }
            }
            var out: [String: [NeedsYouItem]?] = [:]
            for await (bot, items) in group {
                out[bot] = .some(items)
                progress?.setItems(bot, items)
            }
            return out
        }
    }

    static func fetchBotItems(runner: CommandRunning, bot: String, host: HostRef, env: [String],
                              deadline: Date) async -> [NeedsYouItem]? {
        var all: [NeedsYouItem] = []
        var cursor: String?
        var pages = 0
        repeat {
            let left = deadline.timeIntervalSinceNow
            guard left > 0.1 else { return nil }
            let args = ["bot", "item", "list", "--bot", bot, "--status", "needs_you", "--json"]
                + (cursor.map { ["--cursor", $0] } ?? []) + env
            do {
                let page = try OrcaParser.parseNeedsYouPage(try await runner.run(args, timeout: left), host: host)
                all += page.items
                cursor = page.nextCursor
            } catch CLIError.botNotFound {
                return []           // Orca 明确说 bot 已删除：确实没有事项
            } catch {
                return nil          // 其它失败（含 Orca 返回错误）：算没查到
            }
            pages += 1
        } while cursor != nil && pages < 50
        return all
    }
}

/// 一次查询进行到哪了（ps 结果、已查完的 bot 事项），到点时用来出部分结果。
final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var ps: OrcaParser.PSResult?
    private var items: [String: [NeedsYouItem]?] = [:]
    private var botIds: [String: String] = [:]

    func setIds(_ value: [String: String]) { lock.lock(); botIds = value; lock.unlock() }
    func ids() -> [String: String] { lock.lock(); defer { lock.unlock() }; return botIds }
    func setPS(_ value: OrcaParser.PSResult) { lock.lock(); ps = value; lock.unlock() }
    func setItems(_ bot: String, _ value: [NeedsYouItem]?) { lock.lock(); items[bot] = .some(value); lock.unlock() }
    func read() -> (OrcaParser.PSResult?, [String: [NeedsYouItem]?]) {
        lock.lock(); defer { lock.unlock() }
        return (ps, items)
    }
}

/// 两个来源谁先到用谁，后到的丢掉。
final class FirstResult<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    private var pending: T?
    private var done = false

    func install(_ c: CheckedContinuation<T, Never>) {
        lock.lock(); defer { lock.unlock() }
        if let p = pending { done = true; pending = nil; c.resume(returning: p) } else { cont = c }
    }

    func offer(_ value: T) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        if let c = cont { done = true; cont = nil; c.resume(returning: value) }
        else if pending == nil { pending = value }
    }
}

/// 一个可能晚到的结果：最多等一会儿，等不到返回 nil（不取消，晚到的由生产方自己记下）。
final class Pending<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var value: T?
    func set(_ v: T?) { lock.lock(); value = v; done = true; lock.unlock() }
    private func peek() -> (Bool, T?) { lock.lock(); defer { lock.unlock() }; return (done, value) }
    func wait(upTo seconds: TimeInterval) async -> T? {
        let end = Date().addingTimeInterval(max(0, seconds))
        while true {
            let (finished, v) = peek()
            if finished || Date() >= end || Task.isCancelled { return v }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
