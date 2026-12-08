import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("工作区列表读不全：不当成功发布")
struct IncompletePSTests {
    /// 只留第一个工作区、标记被截断的本机 ps。
    static func cutPS() throws -> Data {
        var obj = try JSONSerialization.jsonObject(with: Fixture.data("ps_local")) as! [String: Any]
        var res = obj["result"] as! [String: Any]
        res["worktrees"] = Array((res["worktrees"] as! [Any]).prefix(1))
        res["truncated"] = true
        res["totalCount"] = 15
        obj["result"] = res
        return try JSONSerialization.data(withJSONObject: obj)
    }

    /// 第一轮正常；第二轮列表被截断，补查用 `retry` 应答。
    func secondRound(retry: @escaping @Sendable () throws -> Data) async throws -> (HostSnapshot, HostSnapshot) {
        let cut = try Self.cutPS()
        let runner = ScriptedRunner(fixtureResponder)
        let fetcher = MonitorFetcher(runner: runner)
        let first = await fetcher.fetchAll().hosts[0]
        runner.setHandler { args in
            let j = args.joined(separator: " ")
            if j.contains("worktree ps") && !j.contains("demo-vps") { return j.contains("--limit 15") ? try retry() : cut }
            return fixtureResponder(args)
        }
        return (first, await fetcher.fetchAll().hosts[0])
    }

    func expectKeptLast(_ first: HostSnapshot, _ second: HostSnapshot) {
        #expect(second.isStale)
        #expect(second.reachable)
        #expect(second.bots.map(\.name) == first.bots.map(\.name))
        var d = ChangeDetector()
        _ = d.process(host: first)
        #expect(d.process(host: second).isEmpty)
        // 基线没被清：下一轮正常结果里出现新事项会照常弹。
        var next = first
        next.needsYou.append(needs("new", bot: "媒体助手"))
        #expect(d.process(host: next).map(\.title) == ["「媒体助手」等你拍板"])
    }

    @Test("补查失败：沿用上次结果、标没读全，不弹、不清基线")
    func retryFails() async throws {
        let (first, second) = try await secondRound { throw CLIError.failed(code: 1, stderr: "模拟失败") }
        expectKeptLast(first, second)
        let notes = PanelModel.build(MonitorSnapshot(hosts: [second], takenAt: fixtureNow), now: fixtureNow).unreachableNotes
        #expect(notes == ["本机 Orca 这次没读全，先显示上次的结果"])
    }

    @Test("补查后仍被截断：同样按没读全处理")
    func retryStillTruncated() async throws {
        let cut = try Self.cutPS()
        let (first, second) = try await secondRound { cut }
        expectKeptLast(first, second)
    }

    @Test("时间不够补查：按没读全处理")
    func noTimeToRetry() async throws {
        let cut = try Self.cutPS()
        let runner = ScriptedRunner(fixtureResponder)
        var t = MonitorFetcher.Timeouts()
        t.localTotal = 0.8
        let fetcher = MonitorFetcher(runner: runner, timeouts: t)
        let first = await fetcher.fetchAll().hosts[0]
        runner.setHandler { args in
            let j = args.joined(separator: " ")
            if j.contains("worktree ps") && !j.contains("demo-vps") { await sleep(0.55); return cut }
            return fixtureResponder(args)
        }
        let second = await fetcher.fetchAll().hosts[0]
        expectKeptLast(first, second)
        #expect(runner.calls(containing: "--limit") == 0)
    }

    @Test("从没读全过：不显示残缺结果")
    func noPreviousResult() async throws {
        let cut = try Self.cutPS()
        let runner = ScriptedRunner { args in
            let j = args.joined(separator: " ")
            if j.contains("worktree ps") && !j.contains("demo-vps") { return cut }
            return fixtureResponder(args)
        }
        let snap = await MonitorFetcher(runner: runner).fetchAll().hosts[0]
        #expect(snap.isStale)
        #expect(!snap.reachable)
        #expect(snap.bots.isEmpty)
    }
}

@Suite("VPS 时限到了但 ps 已读完")
struct RemoteDeadlineTests {
    @Test("某 bot 事项卡住：用已读完的部分出结果，卡住的 bot 沿用上次事项，不弹、不清基线")
    func partialSnapshotAtDeadline() async {
        let vps = HostRef.remote("demo-vps")
        let runner = ScriptedRunner { args in
            if args.joined(separator: " ").contains("--bot 云端助手") {
                return itemsPage(bot: "云端助手", items: [("v1", 1)])
            }
            return fixtureResponder(args)
        }
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 1.0
        let fetcher = MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"])
        let first = await fetcher.fetchAll().hosts[1]
        #expect(first.needsYou.map(\.uid) == ["v1"])

        runner.setHandler { args in
            if args.joined(separator: " ").contains("--bot 云端助手") { await sleep(3) }
            return fixtureResponder(args)
        }
        let start = Date()
        let second = await fetcher.fetchAll().hosts[1]
        #expect(Date().timeIntervalSince(start) < 1.8)
        #expect(second.host == vps)
        #expect(second.reachable)
        #expect(!second.isStale && !second.isLoading)
        #expect(second.bots.map(\.name) == ["云端助手"])
        #expect(second.staleItemBots == ["云端助手"])
        #expect(second.needsYou.map(\.uid) == ["v1"])

        var d = ChangeDetector()
        _ = d.process(host: first)
        #expect(d.process(host: second).isEmpty)
        var next = second
        next.staleItemBots = []
        next.needsYou.append(needs("v2", bot: "云端助手", host: vps))
        #expect(d.process(host: next).map(\.title) == ["「云端助手」（VPS）等你拍板"])
    }
}

@Suite("「正在干活」那行的跳转")
struct BusyJumpTests {
    @Test("只有名下工人在忙、主页有旧未读：跳到正在忙的工人")
    func workerBeforeOldUnread() {
        let b = bot("A", unreadChats: [("old", "1")], workers: [worker("w1", bot: "A", working: false),
                                                               worker("w2", bot: "A", working: true)])
        var withUnreadDefault = b
        withUnreadDefault.jump = b.unreadJump
        #expect(withUnreadDefault.busyJump == .worktree(id: "wt-w2", host: .local))
    }

    @Test("bot 自己在忙：跳到它正在干活的聊天；都没有才回退默认")
    func ownChatFirstThenFallback() {
        var b = bot("A", working: true, workers: [worker("w2", bot: "A", working: true)])
        b.workingJump = .botChat(bot: "A", chatId: "busy", host: .local)
        #expect(b.busyJump == .botChat(bot: "A", chatId: "busy", host: .local))
        let idle = bot("A")
        #expect(idle.busyJump == idle.jump)
    }
}
