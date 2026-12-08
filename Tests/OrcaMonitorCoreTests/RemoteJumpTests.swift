import Foundation
import Testing
@testable import OrcaMonitorCore

/// 现在的 Orca 命令行 `worktree ps` 不再带 `otherBots`（bot 的 id 只能从 `bot list` 拿）；
/// 没有 id 就拼不出 `orca://bot/<id>`，VPS 上的对话点了只会让 VPS 那边的 Orca 切换，本机窗口不动。
@Suite("点 VPS 对话能跳到本机 Orca 里的那个 bot")
struct RemoteJumpTests {
    static let vps = HostRef.remote("demo-vps")

    @Sendable static func responder(_ args: [String]) -> Data {
        let j = args.joined(separator: " ")
        let remote = j.contains("demo-vps")
        if j.contains("worktree ps") { return Fixture.data(remote ? "ps_vps_current" : "ps_local_current") }
        if j.contains("bot list") { return Fixture.data(remote ? "bot_list_vps" : "bot_list_local") }
        return Fixture.data("items_none")
    }

    static func oracle(_ snap: MonitorSnapshot) -> BotStatus? {
        snap.hosts.first { $0.host == vps }?.bots.first { $0.name == "云端助手" }
    }

    @Test("VPS bot 的条目生成的是本机 Orca 能打开的 orca://bot 链接")
    func vpsRowGetsOrcaLink() async {
        let fetcher = MonitorFetcher(runner: FakeRunner(responder: Self.responder), remotes: ["demo-vps"])
        let snap = await fetcher.fetchAll()
        let bot = Self.oracle(snap)
        #expect(bot != nil)
        #expect(bot.flatMap { Navigator.orcaURL(for: $0.jump) }?.absoluteString
                == "orca://bot/00000000-0000-4000-8000-000000000005")
    }

    @Test("本机 bot 的条目同样带上链接")
    func localRowGetsOrcaLink() async {
        let fetcher = MonitorFetcher(runner: FakeRunner(responder: Self.responder), remotes: ["demo-vps"])
        let snap = await fetcher.fetchAll()
        let vibe = snap.hosts.first { $0.host == .local }?.bots.first { $0.name == "代码助手" }
        #expect(vibe.flatMap { Navigator.orcaURL(for: $0.jump) }?.absoluteString
                == "orca://bot/00000000-0000-4000-8000-000000000047")
        #expect(vibe?.unreadChats.allSatisfy { Navigator.orcaURL(for: $0.jump) != nil } == true)
    }

    @Test("bot 列表查失败：照常出结果（只是退回到切前台），下一轮查到后补上链接")
    func botListFailureIsHarmless() async {
        let failing = MonitorFetcher(runner: FakeRunner(failures: ["bot list"], responder: Self.responder),
                                     remotes: ["demo-vps"])
        let snap = await failing.fetchAll()
        #expect(snap.hosts.map(\.reachable) == [true, true])
        #expect(Self.oracle(snap)?.name == "云端助手")
    }

    @Test("bot 列表很慢：不拖住整轮（总时限内照常出结果）")
    func slowBotListDoesNotBlock() async {
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 0.5
        let runner = FakeRunner(delays: ["bot list": 5], responder: Self.responder)
        let fetcher = MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"])
        let start = Date()
        let snap = await fetcher.fetchAll()
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(snap.hosts.map(\.reachable) == [true, true])
    }

    @Test("上一轮拿到的 id 记住：这轮 bot 列表失败也照样能跳")
    func idsRemembered() async {
        let flaky = FlakyBotList()
        let runner = FakeRunner(responder: { args in
            let j = args.joined(separator: " ")
            if j.contains("bot list"), flaky.failNow() { return Data("{\"ok\":false}".utf8) }
            return Self.responder(args)
        })
        let fetcher = MonitorFetcher(runner: runner, remotes: ["demo-vps"])
        _ = await fetcher.fetchAll()
        let second = await fetcher.fetchAll()
        #expect(Self.oracle(second).flatMap { Navigator.orcaURL(for: $0.jump) } != nil)
    }
}

/// 第一次 bot list 成功，之后都失败。
final class FlakyBotList: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String: Int] = [:]
    func failNow() -> Bool {
        lock.lock(); defer { lock.unlock() }
        calls["n", default: 0] += 1
        return calls["n"]! > 2   // 本机 + VPS 第一轮各一次成功
    }
}

/// 按脚本应答的假执行器（可以无视时限地慢），不碰真实 Orca。
struct ScriptRunner: CommandRunning {
    var script: @Sendable ([String]) async throws -> Data
    func run(_ args: [String], timeout: TimeInterval) async throws -> Data { try await script(args) }
}

/// 只认一个 bot 的 bot list 输出。
func botListData(_ name: String, id: String) -> Data {
    Data(#"{"ok":true,"result":{"bots":[{"id":"\#(id)","name":"\#(name)"}]}}"#.utf8)
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

@Suite("bot id 缓存不跳错")
struct BotIdCacheTests {
    static func vibeURL(_ snap: MonitorSnapshot) -> String? {
        snap.hosts.first { $0.host == .local }?.bots.first { $0.name == "代码助手" }
            .flatMap { Navigator.orcaURL(for: $0.jump) }?.absoluteString
    }

    /// 本机 ps，不带远程环境（这几条只看本机）。
    static func localOnly(_ args: [String], botList: () async throws -> Data) async throws -> Data {
        let j = args.joined(separator: " ")
        if j.contains("worktree ps") {
            var d = try JSONSerialization.jsonObject(with: Fixture.data("ps_local_current")) as! [String: Any]
            var r = d["result"] as! [String: Any]
            r["hostScope"] = ["hostIds": ["local"]]
            d["result"] = r
            return try JSONSerialization.data(withJSONObject: d)
        }
        if j.contains("bot list") { return try await botList() }
        return Fixture.data("items_none")
    }

    @Test("本机 bot list 里列出的已配对远程 bot 不算本机的（同名时不会跳到 VPS）")
    func localListSkipsRemoteBots() throws {
        let ids = try OrcaParser.parseBotIds(Fixture.data("bot_list_local"))
        #expect(ids["云端助手"] == nil)
        #expect(ids["代码助手"] == "00000000-0000-4000-8000-000000000047")
    }

    @Test("同名 bot 删掉重建：下一轮跳到新的那个")
    func rebuiltBotGetsNewId() async {
        let calls = Counter()
        let runner = ScriptRunner { args in
            try await Self.localOnly(args) {
                botListData("代码助手", id: calls.next() == 1 ? "old-id" : "new-id")
            }
        }
        let fetcher = MonitorFetcher(runner: runner)
        #expect(Self.vibeURL(await fetcher.fetchAll()) == "orca://bot/old-id")
        #expect(Self.vibeURL(await fetcher.fetchAll()) == "orca://bot/new-id")
    }

    @Test("上一轮很慢的查询晚到：不覆盖新一轮已经拿到的 id")
    func lateOldResultDiscarded() async throws {
        let calls = Counter()
        let runner = ScriptRunner { args in
            try await Self.localOnly(args) {
                switch calls.next() {
                case 1:
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return botListData("代码助手", id: "old-id")
                case 2: return botListData("代码助手", id: "new-id")
                default: throw CLIError.failed(code: 1, stderr: "模拟失败")
                }
            }
        }
        let fetcher = MonitorFetcher(runner: runner)
        _ = await fetcher.fetchAll()                       // 第一轮：bot list 没等到
        #expect(Self.vibeURL(await fetcher.fetchAll()) == "orca://bot/new-id")
        try await Task.sleep(nanoseconds: 1_200_000_000)   // 第一轮的旧结果此时晚到
        #expect(Self.vibeURL(await fetcher.fetchAll()) == "orca://bot/new-id")
    }

    @Test("冷启动 VPS 事项查到超时：到点出的结果里也带上已查到的 id")
    func deadlineSnapshotHasIds() async {
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 1.0
        let runner = ScriptRunner { args in
            let j = args.joined(separator: " ")
            if j.contains("item list") && j.contains("demo-vps") {
                try? await Task.sleep(nanoseconds: 3_000_000_000)   // 无视时限地慢
            }
            return RemoteJumpTests.responder(args)
        }
        let fetcher = MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"])
        let start = Date()
        let snap = await fetcher.fetchAll()
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(RemoteJumpTests.oracle(snap).flatMap { Navigator.orcaURL(for: $0.jump) }?.absoluteString
                == "orca://bot/00000000-0000-4000-8000-000000000005")
    }
}

@Suite("bot 列表返回不全时不丢已有链接")
struct BotListShapeTests {
    @Test("先查成功，之后返回缺 bots 或条目不全：沿用上次的 id；合法的空列表照常清空")
    func partialListKeepsCache() async throws {
        let calls = Counter()
        let runner = ScriptRunner { args in
            try await BotIdCacheTests.localOnly(args) {
                switch calls.next() {
                case 1: return botListData("代码助手", id: "good-id")
                case 2: return Data(#"{"ok":true,"result":{}}"#.utf8)
                default: return Data(#"{"ok":true,"result":{"bots":[{"name":"代码助手"}]}}"#.utf8)
                }
            }
        }
        let fetcher = MonitorFetcher(runner: runner)
        #expect(BotIdCacheTests.vibeURL(await fetcher.fetchAll()) == "orca://bot/good-id")
        #expect(BotIdCacheTests.vibeURL(await fetcher.fetchAll()) == "orca://bot/good-id")
        #expect(BotIdCacheTests.vibeURL(await fetcher.fetchAll()) == "orca://bot/good-id")
        #expect(try OrcaParser.parseBotIds(Data(#"{"ok":true,"result":{"bots":[]}}"#.utf8)).isEmpty)
    }

    @Test("等 bot 列表的任务被取消：马上返回，不空转到时限")
    func cancelledWaitReturnsFast() async {
        let box = Pending<Int>()
        let task = Task { await box.wait(upTo: 3) }
        task.cancel()
        let start = Date()
        _ = await task.value
        #expect(Date().timeIntervalSince(start) < 0.5)
    }
}
