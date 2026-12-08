import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("通知判定")
struct ChangeDetectorTests {
    let vps = HostRef.remote("demo-vps")

    @Test("首次刷新只记基线，不弹")
    func baselineSilent() {
        var d = ChangeDetector()
        let s = hostSnap(bots: [bot("A", working: true, unread: true)], needs: [needs("1", bot: "A")])
        #expect(d.process(host: s).isEmpty)
    }

    @Test("bot 从干活变空闲：弹一次「刚忙完」，重复刷新不再弹")
    func botFinishedOnce() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", working: true)]))
        let ev = d.process(host: hostSnap(bots: [bot("A")]))
        #expect(ev.count == 1)
        #expect(ev[0].kind == .botFinished)
        #expect(ev[0].title == "「A」刚忙完")
        #expect(ev[0].body == "做完了")
        #expect(d.process(host: hostSnap(bots: [bot("A")])).isEmpty)
    }

    @Test("工人干完：带 bot 名字弹一次")
    func workerFinished() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", workers: [worker("w1", bot: "A", working: true)])]))
        let ev = d.process(host: hostSnap(bots: [bot("A", workers: [worker("w1", bot: "A", working: false)])]))
        #expect(ev.map(\.title) == ["「A」的施工工人干完了"])
        #expect(ev[0].body == "施工完成")
    }

    @Test("新出现等你拍板弹一次；同一事项不重复；重新提问再弹")
    func needsYouOnce() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A")]))
        let ev = d.process(host: hostSnap(bots: [bot("A")], needs: [needs("1", bot: "A")]))
        #expect(ev.map(\.kind) == [.needsYou])
        #expect(ev[0].title == "「A」等你拍板")
        #expect(d.process(host: hostSnap(bots: [bot("A")], needs: [needs("1", bot: "A")])).isEmpty)
        let again = d.process(host: hostSnap(bots: [bot("A")], needs: [needs("1", bot: "A", event: "e2")]))
        #expect(again.count == 1)
    }

    @Test("新的未读回复弹一次；同一轮刚忙完的 bot 只弹一条")
    func unreadMerged() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", working: true), bot("B")]))
        let ev = d.process(host: hostSnap(bots: [bot("A", unread: true), bot("B", unread: true)]))
        #expect(ev.count == 2)
        #expect(Set(ev.map(\.title)) == ["「A」刚忙完", "「B」有新回复"])
    }

    @Test("VPS 短暂失联再恢复：不把差异当变化刷屏")
    func remoteRecoveryNoFlood() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(vps, bots: [bot("工头", host: vps, working: true)]))
        #expect(d.process(host: hostSnap(vps, reachable: false)).isEmpty)
        // 恢复后状态全变了（不忙了、多了等你拍板、有未读），也只重建基线
        let recovered = hostSnap(vps, bots: [bot("工头", host: vps, unread: true)],
                                 needs: [needs("9", bot: "工头", host: vps), needs("10", bot: "工头", host: vps)])
        #expect(d.process(host: recovered).isEmpty)
        // 之后真正的新变化照常弹，且带 VPS 标记
        let next = d.process(host: hostSnap(vps, bots: [bot("工头", host: vps, unread: true)],
                                            needs: [needs("9", bot: "工头", host: vps), needs("10", bot: "工头", host: vps),
                                                    needs("11", bot: "工头", host: vps)]))
        #expect(next.map(\.title) == ["「工头」（VPS）等你拍板"])
    }

    @Test("远程失联不影响本机的通知")
    func hostsIndependent() {
        var d = ChangeDetector()
        _ = d.process(MonitorSnapshot(hosts: [hostSnap(bots: [bot("A", working: true)]),
                                              hostSnap(vps, bots: [bot("工头", host: vps)])], takenAt: fixtureNow))
        let ev = d.process(MonitorSnapshot(hosts: [hostSnap(bots: [bot("A")]), hostSnap(vps, reachable: false)],
                                           takenAt: fixtureNow))
        #expect(ev.map(\.title) == ["「A」刚忙完"])
    }

    @Test("bot 消失（被删除）不算干完")
    func vanishedBotSilent() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("A", working: true)]))
        #expect(d.process(host: hostSnap(bots: [])).isEmpty)
    }

    @Test("用真实样本：基线后同一份数据不弹，任务做完才弹")
    func realFixtures() throws {
        var d = ChangeDetector()
        let ps = try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
        let items = try OrcaParser.parseNeedsYou(Fixture.data("items_needs_you"), host: .local)
        let snap = HostSnapshot(host: .local, reachable: true, bots: ps.bots, looseWorkers: ps.looseWorkers, needsYou: items)
        #expect(d.process(host: snap).isEmpty)
        #expect(d.process(host: snap).isEmpty)
        var done = snap
        let i = done.bots.firstIndex { $0.name == "代码助手" }!
        for j in done.bots[i].workers.indices { done.bots[i].workers[j].isWorking = false }
        let ev = d.process(host: done)
        #expect(ev.map(\.title) == ["「代码助手」的施工工人干完了"])
    }
}
