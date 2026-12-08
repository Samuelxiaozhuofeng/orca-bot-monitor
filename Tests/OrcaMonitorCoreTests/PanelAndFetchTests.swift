import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("面板分区与菜单栏文字")
struct PanelTests {
    func realSnapshot(vpsReachable: Bool = true) throws -> MonitorSnapshot {
        let ps = try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
        let items = try OrcaParser.parseNeedsYou(Fixture.data("items_needs_you"), host: .local)
        let local = HostSnapshot(host: .local, reachable: true, bots: ps.bots, looseWorkers: ps.looseWorkers, needsYou: items)
        let vpsHost = HostRef.remote("demo-vps")
        let remote: HostSnapshot
        if vpsReachable {
            let v = try OrcaParser.parsePS(Fixture.data("ps_vps"), host: vpsHost)
            remote = HostSnapshot(host: vpsHost, reachable: true, bots: v.bots, looseWorkers: v.looseWorkers)
        } else {
            remote = .unreachable(vpsHost, elapsed: 10, error: "超时")
        }
        return MonitorSnapshot(hosts: [local, remote], takenAt: fixtureNow)
    }

    @Test("三区：等你拍板置顶、正在干活、最近刚忙完（含 VPS）")
    func sections() throws {
        let p = PanelModel.build(try realSnapshot(), now: fixtureNow)
        #expect(p.attention.first?.headline.hasPrefix("等你拍板：") == true)
        #expect(p.attention.contains { $0.botName == "媒体助手" && $0.headline == "有新回复没看" })
        #expect(Set(p.working.map(\.name)) == ["项目总管", "代码助手", "日常管家"])
        let recentNames = p.recent.map(\.name)
        #expect(recentNames.contains("云端助手"))
        #expect(p.recent.first { $0.name == "云端助手" }?.host.badge == "VPS")
        #expect(recentNames.contains("媒体助手"))
        #expect(!recentNames.contains("项目总管"))
        #expect(p.unreachableNotes.isEmpty)
        #expect(p.menuTitle == "🤖 3忙 · 3等你")
    }

    @Test("超过 24 小时没动的 bot 收进「更早」")
    func olderCollapsed() throws {
        let later = fixtureNow.addingTimeInterval(2 * 24 * 3600)
        let p = PanelModel.build(try realSnapshot(), now: later)
        #expect(p.recent.isEmpty)
        #expect(p.older.contains { $0.name == "系统巡检" })
    }

    @Test("VPS 连不上：只多一行提示，本机照常显示")
    func vpsDown() throws {
        let p = PanelModel.build(try realSnapshot(vpsReachable: false), now: fixtureNow)
        #expect(p.unreachableNotes == ["VPS 暂时连不上"])
        #expect(p.working.count == 3)
        #expect(!p.recent.contains { $0.host.isRemote })
    }

    @Test("菜单栏文字：全空闲时只有图标")
    func menuTitle() {
        #expect(PanelModel.menuTitle(busy: 0, waiting: 0) == "🤖")
        #expect(PanelModel.menuTitle(busy: 3, waiting: 1) == "🤖 3忙 · 1等你")
        #expect(PanelModel.menuTitle(busy: 0, waiting: 2) == "🤖 2等你")
    }

    @Test("摘要压成一行纯文字")
    func summaryPlain() {
        #expect(Summary.oneLine("点这里：[报告.html](file:///x/报告.html)\n**完成**", max: 50) == "点这里：报告.html 完成")
        #expect(Summary.oneLine("一二三四五六", max: 3) == "一二三…")
    }

    @Test("中文时长")
    func timeText() {
        #expect(TimeText.duration(30) == "不到 1 分钟")
        #expect(TimeText.duration(12 * 60) == "12 分钟")
        #expect(TimeText.duration(3600 + 5 * 60) == "1 小时 5 分")
        #expect(TimeText.ago(fixtureNow.addingTimeInterval(-3 * 86400), now: fixtureNow) == "3 天前")
    }

    @Test("PanelModel 可比较：内容相同则相等（忽略查询耗时和采样时间），内容变化则不等")
    func panelModelEquatable() throws {
        var s1 = try realSnapshot()
        var s2 = try realSnapshot()
        s1.hosts[0].elapsed = 0.31
        s2.hosts[0].elapsed = 1.47
        s2.takenAt = fixtureNow.addingTimeInterval(30)
        let p1 = PanelModel.build(s1, now: fixtureNow)
        let p2 = PanelModel.build(s2, now: fixtureNow)
        #expect(p1 == p2)

        s2.hosts[0].bots[0].lastSaid = "新说的一句话"
        let p3 = PanelModel.build(s2, now: fixtureNow)
        #expect(p1 != p3)
    }

    @Test("PanelModel.counts 与 PanelModel.build 的在忙/等你计数完全一致（含已答事项与未读）")
    func countsMatchBuild() throws {
        let snap = try realSnapshot()
        let p0 = PanelModel.build(snap, now: fixtureNow)
        let c0 = PanelModel.counts(snap)
        #expect(c0.busy == p0.working.count + p0.looseWorking.count)
        #expect(c0.waiting == p0.attention.count)

        let firstItem = try #require(snap.allNeedsYou.first)
        let answered = Set((0..<firstItem.askCount).map(firstItem.answerKey))
        let p1 = PanelModel.build(snap, now: fixtureNow, answered: answered)
        let c1 = PanelModel.counts(snap, answered: answered)
        #expect(c1.busy == p1.working.count + p1.looseWorking.count)
        #expect(c1.waiting == p1.attention.count)
        #expect(c1.waiting == c0.waiting - 1)
    }
}

@Suite("刷新调度（假命令，不碰真实 Orca）")
struct FetchTests {
    @Sendable static func responder(_ args: [String]) -> Data {
        let j = args.joined(separator: " ")
        if j.contains("worktree ps") { return Fixture.data(j.contains("demo-vps") ? "ps_vps" : "ps_local") }
        if j.contains("--bot 媒体助手") { return Fixture.data("items_needs_you") }
        return Fixture.data("items_none")
    }

    @Test("VPS 很慢：本机先出结果，VPS 到时限标成连不上，整轮不超时限太多")
    func slowRemoteDoesNotBlockLocal() async {
        var t = MonitorFetcher.Timeouts()
        t.remoteTotal = 0.5
        let runner = FakeRunner(delays: ["demo-vps": 5], responder: Self.responder)
        let fetcher = MonitorFetcher(runner: runner, timeouts: t, remotes: ["demo-vps"])
        let arrivals = Arrivals()
        let start = Date()
        let snap = await fetcher.fetchAll { h in await arrivals.add(h.host, at: Date().timeIntervalSince(start)) }
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 2)
        let order = await arrivals.list
        #expect(order.first?.0 == .local)
        #expect(order.first!.1 < 0.4)
        #expect(snap.hosts.map(\.reachable) == [true, false])
        #expect(snap.hosts[0].needsYou.count == 2)
    }

    @Test("第一轮从本机结果里发现 VPS 并补查，两边都有数据")
    func discoversRemote() async {
        let fetcher = MonitorFetcher(runner: FakeRunner(responder: Self.responder))
        let snap = await fetcher.fetchAll()
        #expect(snap.hosts.map(\.host) == [.local, .remote("demo-vps")])
        #expect(snap.hosts.map(\.reachable) == [true, true])
        #expect(snap.hosts[1].bots.map(\.name) == ["云端助手"])
    }

    @Test("跳转只用打开/激活类命令")
    func navigatorCommands() {
        let chat = Navigator.commands(for: .botChat(bot: "A", chatId: "c1", host: .remote("demo-vps")))
        #expect(chat == [["bot", "chats", "open", "c1", "--bot", "A", "--focus", "--json", "--environment", "demo-vps"]])
        let bot = JumpTarget.botChat(bot: "A", chatId: "c1", host: .local, botId: "b-1")
        #expect(Navigator.orcaURL(for: bot)?.absoluteString == "orca://bot/b-1")
        let item = JumpTarget.botChat(bot: "A", chatId: "c1", host: .local, botId: "b-1", itemNumber: 20)
        #expect(Navigator.orcaURL(for: item)?.absoluteString == "orca://bot/b-1?botItem=20")
        #expect(Navigator.commands(for: item).isEmpty)
        let wt = Navigator.commands(for: .worktree(id: "r::/p", host: .local))
        #expect(wt == [["worktree", "activate", "--worktree", "id:r::/p", "--json"]])
        #expect(Navigator.commands(for: .appOnly).isEmpty)
    }
}

actor Arrivals {
    var list: [(HostRef, TimeInterval)] = []
    func add(_ h: HostRef, at t: TimeInterval) { list.append((h, t)) }
}
