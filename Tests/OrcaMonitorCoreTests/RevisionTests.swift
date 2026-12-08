import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("子进程输出读取")
struct ProcessRunnerTests {
    static let env = ["PATH": "/usr/bin:/bin"]

    @Test("大量分块输出一字不丢、顺序不乱（重复多次）")
    func largeOutputComplete() async throws {
        let script = "i=1; while [ $i -le 4000 ]; do echo line$i; i=$((i+1)); done; echo tail >&2"
        for _ in 0..<15 {
            let data = try await ProcessRunner.run(executable: "/bin/sh", args: ["-c", script], env: Self.env, timeout: 10)
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            #expect(lines.count == 4000)
            #expect(lines.first == "line1")
            #expect(lines.last == "line4000")
        }
    }

    @Test("子进程报错：带出错误输出和退出码")
    func failureCarriesStderr() async {
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sh", args: ["-c", "echo oops >&2; exit 3"], env: Self.env, timeout: 5)
            Issue.record("应该报错")
        } catch CLIError.failed(let code, let err) {
            #expect(code == 3)
            #expect(err.contains("oops"))
        } catch { Issue.record("错误类型不对：\(error)") }
    }

    @Test("超时：按时杀掉并报超时")
    func timeoutKills() async {
        let start = Date()
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sh", args: ["-c", "sleep 5"], env: Self.env, timeout: 0.5)
            Issue.record("应该超时")
        } catch CLIError.timedOut {
            #expect(Date().timeIntervalSince(start) < 3)
        } catch { Issue.record("错误类型不对：\(error)") }
    }

    @Test("程序起不来：报错而不是卡住")
    func launchFailure() async {
        await #expect(throws: CLIError.self) {
            _ = try await ProcessRunner.run(executable: "/no/such/orca", args: [], env: Self.env, timeout: 2)
        }
    }
}

@Suite("单个 bot 的等你拍板查询失败")
struct ItemFailureTests {
    @Test("某 bot 查询失败：沿用上次的事项，标记为沿用；恢复后不误弹")
    func keepsLastItemsAndNoFalseAlarm() async {
        let runner = ScriptedRunner(fixtureResponder)
        let fetcher = MonitorFetcher(runner: runner)
        var detector = ChangeDetector()

        let r1 = await fetcher.fetchAll().hosts[0]
        #expect(r1.needsYou.count == 2)
        #expect(detector.process(host: r1).isEmpty)

        runner.setHandler { args in
            if args.joined(separator: " ").contains("--bot 媒体助手") { throw CLIError.timedOut(1) }
            return fixtureResponder(args)
        }
        let r2 = await fetcher.fetchAll().hosts[0]
        #expect(r2.needsYou.count == 2)
        #expect(r2.staleItemBots == ["媒体助手"])
        #expect(detector.process(host: r2).isEmpty)

        runner.setHandler(fixtureResponder)
        let r3 = await fetcher.fetchAll().hosts[0]
        #expect(r3.staleItemBots.isEmpty)
        #expect(detector.process(host: r3).isEmpty)
    }

    @Test("Orca 返回错误信封：算查询失败，不当成「没有事项」")
    func errorEnvelopeIsFailure() async {
        let runner = ScriptedRunner(fixtureResponder)
        let fetcher = MonitorFetcher(runner: runner)
        _ = await fetcher.fetchAll()
        runner.setHandler { args in
            if args.joined(separator: " ").contains("--bot 媒体助手") { return orcaErrorData("Runtime busy") }
            return fixtureResponder(args)
        }
        let r = await fetcher.fetchAll().hosts[0]
        #expect(r.needsYou.count == 2)
        #expect(r.staleItemBots == ["媒体助手"])
    }

    @Test("确认 bot 已不存在：才当成没有事项")
    func deletedBotIsEmpty() async {
        let runner = ScriptedRunner { args in
            if args.joined(separator: " ").contains("--bot 媒体助手") { return orcaErrorData("No bot named 媒体助手") }
            return fixtureResponder(args)
        }
        let r = await MonitorFetcher(runner: runner).fetchAll().hosts[0]
        #expect(r.needsYou.isEmpty)
        #expect(r.staleItemBots.isEmpty)
    }

    @Test("远程某 bot 查询失败：VPS 仍算连得上，只标沿用")
    func remotePartialFailure() async {
        let runner = ScriptedRunner { args in
            if args.joined(separator: " ").contains("--bot 云端助手") { throw CLIError.timedOut(1) }
            return fixtureResponder(args)
        }
        let snap = await MonitorFetcher(runner: runner, remotes: ["demo-vps"]).fetchAll()
        #expect(snap.hosts[1].reachable)
        #expect(snap.hosts[1].staleItemBots == ["云端助手"])
        #expect(snap.hosts[1].bots.map(\.name) == ["云端助手"])
    }

    @Test("通知基线按 bot：沿用的 bot 不弹不改基线；bot 首次查成功只建基线")
    func perBotBaseline() {
        var d = ChangeDetector()
        var s = hostSnap(bots: [bot("A"), bot("B")], needs: [needs("a1", bot: "A")])
        s.staleItemBots = ["B"]                       // B 第一轮就没查到
        #expect(d.process(host: s).isEmpty)
        // A 失败、沿用旧结果；B 首次查成功，已有一条 → 只建基线
        var s2 = hostSnap(bots: [bot("A"), bot("B")], needs: [needs("a1", bot: "A"), needs("b1", bot: "B")])
        s2.staleItemBots = ["A"]
        #expect(d.process(host: s2).isEmpty)
        // 之后 A、B 都正常：A 的新事项弹，B 的旧事项不弹
        let s3 = hostSnap(bots: [bot("A"), bot("B")],
                          needs: [needs("a1", bot: "A"), needs("a2", bot: "A"), needs("b1", bot: "B")])
        #expect(d.process(host: s3).map(\.title) == ["「A」等你拍板"])
    }
}

@Suite("按聊天判断新未读")
struct UnreadPerChatTests {
    @Test("同一 bot 已有旧未读，又有另一段聊天变未读：弹，并跳到新的那段")
    func secondChatUnread() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c1", "1")])]))
        let ev = d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c2", "1"), ("c1", "1")])]))
        #expect(ev.map(\.title) == ["「A」有新回复"])
        if case .botChat(_, let chat, _, _, _) = ev.first?.jump { #expect(chat == "c2") }
    }

    @Test("已未读的聊天又来新回复：再弹一次")
    func sameChatNewReply() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c1", "1")])]))
        #expect(d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c1", "1")])])).isEmpty)
        let ev = d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c1", "2")])]))
        #expect(ev.count == 1)
    }

    @Test("同一轮这个 bot 还有等你拍板：合并成一条")
    func mergedWithNeedsYou() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A")]))
        let ev = d.process(host: hostSnap(bots: [bot("A", unreadChats: [("c1", "1")])], needs: [needs("n", bot: "A")]))
        #expect(ev.map(\.title) == ["「A」等你拍板"])
    }

    @Test("解析：每段未读聊天带自己的标识和跳转")
    func parseUnreadChats() throws {
        let ps = try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
        let video = ps.bots.first { $0.name == "媒体助手" }!
        #expect(video.unreadChats.map(\.sessionId) == ["00000000-0000-4000-8000-000000000035"])
        #expect(video.unreadChats[0].marker == "00000000-0000-4000-8000-000000000035@1796569525353")
    }
}

@Suite("点「正在干活」和点「有新回复」各去各的聊天")
struct SeparateJumpTests {
    static func homePS(_ agents: [[String: Any]]) -> Data {
        let wt: [String: Any] = ["worktreeId": "folder:x", "workspaceKind": "folder-workspace", "bot": "A",
                                 "botHome": true, "lastActivityAt": 1796569000000, "agents": agents]
        return try! JSONSerialization.data(withJSONObject: ["ok": true, "result": [
            "worktrees": [wt], "otherBots": [["id": "bot-a", "name": "A"]], "totalCount": 1, "truncated": false]])
    }
    static func agent(_ sid: String, state: String, unread: Bool, updated: Double) -> [String: Any] {
        ["orcaSessionId": sid, "state": state, "updatedAt": updated, "stateStartedAt": updated,
         "lastAssistantMessage": "说了\(sid)", "activity": ["unread": unread, "title": "聊天\(sid)"]]
    }

    @Test("同一 bot 一段在干活、一段有未读：两个入口分别指向各自的聊天")
    func separateTargets() throws {
        let data = Self.homePS([Self.agent("w1", state: "working", unread: false, updated: 1796569100000),
                                Self.agent("u1", state: "done", unread: true, updated: 1796569000000)])
        let a = try OrcaParser.parsePS(data, host: .local).bots[0]
        if case .botChat(_, let c, _, _, _) = a.workingJump { #expect(c == "w1") } else { Issue.record("缺少干活入口") }
        if case .botChat(_, let c, _, _, _) = a.unreadJump { #expect(c == "u1") } else { Issue.record("缺少未读入口") }
        let panel = PanelModel.build(MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: [a])],
                                                     takenAt: fixtureNow), now: fixtureNow)
        if case .botChat(_, let c, _, _, _) = panel.attention.first?.jump { #expect(c == "u1") }
        else { Issue.record("未读行应跳到未读聊天") }
    }
}

@Suite("等你拍板翻页、工作区不截断")
struct PagingTests {
    @Test("事项有下一页：按 nextCursor 读完")
    func followsCursor() async {
        let runner = ScriptedRunner { args in
            let j = args.joined(separator: " ")
            if j.contains("worktree ps") { return Fixture.data("ps_local") }
            if j.contains("--bot 日常管家") {
                return j.contains("--cursor p2") ? itemsPage(bot: "日常管家", items: [("x2", 2)])
                    : itemsPage(bot: "日常管家", items: [("x1", 1)], next: "p2")
            }
            return Fixture.data("items_none")
        }
        let r = await MonitorFetcher(runner: runner).fetchAll().hosts[0]
        #expect(Set(r.needsYou.map(\.uid)) == ["x1", "x2"])
        #expect(r.staleItemBots.isEmpty)
    }

    @Test("不再只看 7 天；返回被截断时按总数补齐")
    func noSinceAndUntruncate() async throws {
        let full = Fixture.data("ps_local")
        var obj = try JSONSerialization.jsonObject(with: full) as! [String: Any]
        var res = obj["result"] as! [String: Any]
        res["worktrees"] = Array((res["worktrees"] as! [Any]).prefix(1))
        res["truncated"] = true
        res["totalCount"] = 15
        obj["result"] = res
        let cut = try JSONSerialization.data(withJSONObject: obj)
        let runner = ScriptedRunner { args in
            let j = args.joined(separator: " ")
            if j.contains("demo-vps") { return fixtureResponder(args) }
            if j.contains("worktree ps") { return j.contains("--limit 15") ? full : cut }
            return Fixture.data("items_none")
        }
        let r = await MonitorFetcher(runner: runner).fetchAll().hosts[0]
        #expect(r.bots.first { $0.name == "项目总管" }?.isWorking == true)
        #expect(runner.calls.allSatisfy { !$0.contains("--since") })
        #expect(runner.calls(containing: "--limit 15") == 1)
    }
}

@Suite("VPS 慢的时候不叠查询")
struct RemoteInFlightTests {
    @Test("VPS 上一轮还没回来：新一轮只刷本机，VPS 沿用上次结果并标读取中")
    func noOverlap() async {
        let runner = ScriptedRunner(fixtureResponder)
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 0.4
        let fetcher = MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"])
        let first = await fetcher.fetchAll()
        #expect(first.hosts[1].reachable)

        // VPS 卡住（子进程不按时退出）
        runner.setHandler { args in
            if args.contains("demo-vps") { await sleep(1.5) }
            return fixtureResponder(args)
        }
        let second = await fetcher.fetchAll()
        #expect(!second.hosts[1].reachable)
        let psBefore = runner.calls(containing: "worktree ps --json --environment demo-vps")

        let start = Date()
        let third = await fetcher.fetchAll()
        #expect(Date().timeIntervalSince(start) < 0.35)
        #expect(runner.calls(containing: "worktree ps --json --environment demo-vps") == psBefore)
        #expect(third.hosts[1].isLoading)
        #expect(third.hosts[1].reachable)
        #expect(third.hosts[1].bots.map(\.name) == ["云端助手"])
        #expect(third.hosts[0].reachable && !third.hosts[0].isLoading)

        var d = ChangeDetector()
        #expect(d.process(host: third.hosts[1]).isEmpty)

        await sleep(1.5)
        let fourth = await fetcher.fetchAll()
        #expect(!fourth.hosts[1].isLoading)
    }

    @Test("ps 用掉了时间预算：不再补查事项，标为沿用")
    func noItemQueriesWhenBudgetSpent() async {
        let runner = ScriptedRunner { args in
            if args.contains("demo-vps") && args.contains("ps") { await sleep(0.3) }
            return fixtureResponder(args)
        }
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 0.6
        let snap = await MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"]).fetchAll()
        #expect(snap.hosts[1].reachable)
        #expect(snap.hosts[1].staleItemBots == ["云端助手"])
        #expect(runner.calls(containing: "--bot 云端助手") == 0)
    }

    @Test("读取中的旧结果不参与通知比较")
    func loadingSnapshotIgnored() {
        var d = ChangeDetector()
        let vps = HostRef.remote("demo-vps")
        _ = d.process(host: hostSnap(vps, bots: [bot("工头", host: vps, working: true)]))
        var loading = hostSnap(vps, bots: [bot("工头", host: vps)])
        loading.isLoading = true
        #expect(d.process(host: loading).isEmpty)
        #expect(d.process(host: hostSnap(vps, bots: [bot("工头", host: vps)])).map(\.title) == ["「工头」（VPS）刚忙完"])
    }
}
