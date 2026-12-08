import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("未读标为已读：模型过滤与自动清理")
struct ReadUnreadTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let vps = HostRef.remote("demo-vps")

    func chat(_ sid: String, stamp: Int64, summary: String, bot name: String = "甲", host: HostRef = .local, minutesAgo: Double = 1) -> UnreadChat {
        UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)", summary: summary,
                   updatedAt: t0.addingTimeInterval(-minutesAgo * 60),
                   jump: .botChat(bot: name, chatId: sid, host: host))
    }

    func unreadBot(_ name: String, host: HostRef = .local, working: Bool = false, chats: [UnreadChat]) -> BotStatus {
        BotStatus(name: name, host: host, isWorking: working, workingTitles: working ? ["干活中"] : [],
                  workingSince: working ? t0.addingTimeInterval(-300) : nil,
                  lastActivity: t0.addingTimeInterval(-60),
                  hasUnread: !chats.isEmpty, unreadSummary: chats.first?.summary,
                  jump: chats.first?.jump ?? .appOnly, unreadChats: chats)
    }

    func snap(_ hosts: [HostSnapshot]) -> MonitorSnapshot {
        MonitorSnapshot(hosts: hosts, takenAt: t0)
    }

    @Test("翻车点 1：标已读后同一对话来了新回复（marker 变）→ 卡片重新出现，通知照常弹")
    func newReplyAfterMarkReadReappearsAndNotifies() {
        var book = ReadUnreadBook()
        var detector = ChangeDetector()

        let b1 = unreadBot("甲", chats: [chat("c1", stamp: 100, summary: "已派工人在做")])
        let h1 = HostSnapshot(host: .local, reachable: true, bots: [b1])
        // 首轮只建基线
        #expect(detector.process(host: h1).isEmpty)

        let p1 = PanelModel.build(snap([h1]), now: t0, readUnread: book.markers)
        #expect(p1.attention.count == 1)
        #expect(p1.attention[0].unreadMarkers == ["c1@100"])

        // 标为已读 → 卡片收起，counts 也不算它
        book.markRead(host: .local, markers: p1.attention[0].unreadMarkers)
        let pAfter = PanelModel.build(snap([h1]), now: t0, readUnread: book.markers)
        let cAfter = PanelModel.counts(snap([h1]), readUnread: book.markers)
        #expect(pAfter.attention.isEmpty)
        #expect(cAfter.waiting == 0)

        // 同一对话 c1 来了新回复（stamp 从 100 变成 200）
        let b2 = unreadBot("甲", chats: [chat("c1", stamp: 200, summary: "做完了，请验收")])
        let h2 = HostSnapshot(host: .local, reachable: true, bots: [b2])
        book.prune(host: h2)
        // 旧 marker 已自动清理
        #expect(book.isEmpty)

        let p2 = PanelModel.build(snap([h2]), now: t0, readUnread: book.markers)
        let c2 = PanelModel.counts(snap([h2]), readUnread: book.markers)
        #expect(p2.attention.count == 1)
        #expect(p2.attention[0].summary == "做完了，请验收")
        #expect(p2.attention[0].unreadMarkers == ["c1@200"])
        #expect(c2.waiting == 1)

        // 通知照常弹新未读
        let events = detector.process(host: h2)
        #expect(events.count == 1)
        #expect(events[0].kind == .unread)
        #expect(events[0].title == "「甲」有新回复")
        #expect(events[0].body == "做完了，请验收")
    }

    @Test("翻车点 2：一个 bot 两段未读，一次全标掉；其中一段又有新回复 → 卡片回来且只算新的那段")
    func twoUnreadChatsMarkAllThenOneGetsNewReply() {
        var book = ReadUnreadBook()
        var detector = ChangeDetector()

        let c1Old = chat("c1", stamp: 100, summary: "第一段旧回复", minutesAgo: 2)
        let c2Old = chat("c2", stamp: 200, summary: "第二段旧回复", minutesAgo: 1)
        let h1 = HostSnapshot(host: .local, reachable: true, bots: [unreadBot("甲", chats: [c2Old, c1Old])])
        _ = detector.process(host: h1)

        let p1 = PanelModel.build(snap([h1]), now: t0, readUnread: book.markers)
        #expect(p1.attention.count == 1)
        #expect(p1.attention[0].headline == "有 2 段新回复没看")
        #expect(Set(p1.attention[0].unreadMarkers) == ["c1@100", "c2@200"])

        // 按一次把当前列出的两段一起标掉
        book.markRead(host: .local, markers: p1.attention[0].unreadMarkers)
        #expect(PanelModel.build(snap([h1]), now: t0, readUnread: book.markers).attention.isEmpty)
        #expect(PanelModel.counts(snap([h1]), readUnread: book.markers).waiting == 0)

        // 之后只有 c1 来了新回复，c2 还是旧的未读
        let c1New = chat("c1", stamp: 300, summary: "第一段新回复", minutesAgo: 0.5)
        let h2 = HostSnapshot(host: .local, reachable: true, bots: [unreadBot("甲", chats: [c1New, c2Old])])
        book.prune(host: h2)
        // c1@100 失效被清，c2@200 仍在未读里所以保留
        #expect(book.markers == ["c2@200"])

        let p2 = PanelModel.build(snap([h2]), now: t0, readUnread: book.markers)
        #expect(p2.attention.count == 1)
        #expect(p2.attention[0].headline == "有新回复没看")
        #expect(p2.attention[0].summary == "第一段新回复")
        #expect(p2.attention[0].unreadMarkers == ["c1@300"])
        if case .botChat(_, let chatId, _, _, _) = p2.attention[0].jump {
            #expect(chatId == "c1")
        } else {
            Issue.record("点击应跳到有新回复的 c1")
        }
        #expect(PanelModel.counts(snap([h2]), readUnread: book.markers).waiting == 1)

        // 通知只报新回复的那段
        let events = detector.process(host: h2)
        #expect(events.count == 1)
        #expect(events[0].body == "第一段新回复")
        #expect(events[0].reply?.target.sessionId == "c1")
    }

    @Test("翻车点 3（核心层）：counts 与 build 口径一致，编码解码往返无损")
    func countsMatchesBuildAndPersistsRoundTrip() {
        let localBot = unreadBot("甲", working: true, chats: [chat("c1", stamp: 100, summary: "在干活")])
        let item = NeedsYouItem(uid: "i1", questionKey: "q1", botName: "乙", host: .local,
                                title: "确认方案", summary: "请选一个", updatedAt: t0, jump: .appOnly, chatId: "c-item")
        let s = snap([HostSnapshot(host: .local, reachable: true, bots: [localBot], needsYou: [item])])

        // 标已读前：1 忙 · 2 等你（1 拍板 + 1 未读）
        let p0 = PanelModel.build(s, now: t0)
        let c0 = PanelModel.counts(s)
        #expect(c0.busy == 1 && c0.waiting == 2)
        #expect(p0.attention.count == c0.waiting)

        // 标已读后并经过编码/解码（模拟写入并读出 UserDefaults）
        var book = ReadUnreadBook()
        book.markRead(host: .local, markers: ["c1@100"])
        let reloaded = ReadUnreadBook(encoded: book.encoded)
        #expect(reloaded == book)

        let p1 = PanelModel.build(s, now: t0, readUnread: reloaded.markers)
        let c1 = PanelModel.counts(s, readUnread: reloaded.markers)
        #expect(c1.busy == 1 && c1.waiting == 1)
        #expect(p1.attention.count == 1)
        #expect(p1.attention[0].kind == .needsYou)
    }

    @Test("自动清理：Orca 里读掉后删除记录；清理本机不误伤 VPS，连不上/读取中/没读全的机器不清理")
    func pruneRespectsHostBoundariesAndHealth() {
        var book = ReadUnreadBook()
        book.markRead(host: .local, markers: ["l1@10", "l2@20"])
        book.markRead(host: vps, markers: ["v1@30"])

        // 本机读到 l1 还在、l2 已在 Orca 里读掉 → 只删 l2，不动 VPS 的 v1
        let localSnap = HostSnapshot(host: .local, reachable: true,
                                     bots: [unreadBot("甲", chats: [chat("l1", stamp: 10, summary: "还在")])])
        book.prune(host: localSnap)
        #expect(book.byHost[HostRef.local.key] == ["l1@10"])
        #expect(book.byHost[vps.key] == ["v1@30"])

        // VPS 连不上 / 读取中 / 没读全（truncated）→ 都不清理 v1
        book.prune(host: .unreachable(vps, elapsed: 1, error: "超时"))
        #expect(book.byHost[vps.key] == ["v1@30"])

        book.prune(host: HostSnapshot(host: vps, reachable: true, bots: [], isLoading: true))
        #expect(book.byHost[vps.key] == ["v1@30"])

        var staleVPS = HostSnapshot(host: vps, reachable: true, bots: [])
        staleVPS.isStale = true
        book.prune(host: staleVPS)
        #expect(book.byHost[vps.key] == ["v1@30"])

        // VPS 正常读完且 v1 已不在未读里 → 清掉 v1
        book.prune(host: HostSnapshot(host: vps, reachable: true, bots: []))
        #expect(book.byHost[vps.key] == nil)
        #expect(book.markers == ["l1@10"])
    }
}
