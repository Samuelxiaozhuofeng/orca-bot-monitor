import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("归档收起与「做了什么」")
struct ArchiveTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func bot(_ name: String, minutesAgo: Double, unread: Bool = false) -> BotStatus {
        BotStatus(name: name, host: .local, lastActivity: t0.addingTimeInterval(-minutesAgo * 60), hasUnread: unread)
    }

    func panel(_ bots: [BotStatus], _ book: ArchiveBook) -> PanelModel {
        PanelModel.build(MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots)], takenAt: t0),
                         now: t0, archive: book)
    }

    @Test("归档的 bot 从「最近刚忙完」里消失，进到「已归档」；别的 bot 不受影响")
    func archivedMovesOut() {
        let a = bot("甲", minutesAgo: 10), b = bot("乙", minutesAgo: 20)
        var book = ArchiveBook()
        book.archive(a)
        let p = panel([a, b], book)
        #expect(p.recent.map(\.name) == ["乙"])
        #expect(p.archived.map(\.name) == ["甲"])
    }

    @Test("归档的 bot 之后又有新动静：自动回到「最近刚忙完」")
    func comesBackOnNewActivity() {
        let old = bot("甲", minutesAgo: 30)
        var book = ArchiveBook()
        book.archive(old)
        let fresh = bot("甲", minutesAgo: 1)
        let p = panel([fresh], book)
        #expect(p.recent.map(\.name) == ["甲"])
        #expect(p.archived.isEmpty)
    }

    @Test("放回：手动从归档里拿出来")
    func restore() {
        let a = bot("甲", minutesAgo: 10)
        var book = ArchiveBook()
        book.archive(a)
        book.restore(a)
        #expect(panel([a], book).recent.map(\.name) == ["甲"])
    }

    @Test("超过一天没动的也能归档，不再算进「更早」")
    func olderCanBeArchived() {
        let a = bot("甲", minutesAgo: 60 * 30)
        var book = ArchiveBook()
        book.archive(a)
        let p = panel([a], book)
        #expect(p.older.isEmpty)
        #expect(p.archived.count == 1)
    }

    @Test("归档只收起「忙完」那一行：它有没看的回复时，「有未读」照样提醒")
    func unreadStillShown() {
        let a = bot("甲", minutesAgo: 10, unread: true)
        var book = ArchiveBook()
        book.archive(a)
        #expect(panel([a], book).attention.contains { $0.botName == "甲" })
    }

    @Test("清理失效记录：有了新动静的删掉；还归档着的、这一轮没读到的都留着")
    func prune() {
        let a = bot("甲", minutesAgo: 30), b = bot("乙", minutesAgo: 30), c = bot("丙", minutesAgo: 30)
        var book = ArchiveBook()
        [a, b, c].forEach { book.archive($0) }
        book.prune(seen: [bot("甲", minutesAgo: 1), b])
        #expect(book.stamps[a.id] == nil)
        #expect(book.stamps[b.id] != nil)
        #expect(book.stamps[c.id] != nil)
    }

    @Test("「做了什么」：带上最后说话那段聊天的名字；主聊天没有名字")
    func topicFromChatTitle() throws {
        #expect(OrcaParser.topic("Home") == nil)
        #expect(OrcaParser.topic(nil) == nil)
        #expect(OrcaParser.topic("修同步报错") == "修同步报错")
        let ps = try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
        let withSaid = ps.bots.filter { $0.lastSaid != nil }
        #expect(!withSaid.isEmpty)
        // 真实样本里：最后一句来自主聊天的没有名字，来自具名聊天的带名字。
        #expect(ps.bots.first { $0.name == "媒体助手" }?.lastTopic == nil)
        #expect(ps.bots.first { $0.name == "代码助手" }?.lastTopic?.isEmpty == false)
    }

    @Test("行里的最后一句压成一段、截到 120 字；没说过话就没有")
    func detailParts() {
        var b = bot("甲", minutesAgo: 1)
        #expect(RecentDetail.parts(b).said == nil)
        b.lastSaid = "**已合并**\n" + String(repeating: "很长", count: 100)
        b.lastTopic = "修同步"
        let d = RecentDetail.parts(b)
        #expect(d.topic == "修同步")
        #expect(d.said?.hasPrefix("已合并 很长") == true)
        #expect(d.said?.count == 121)
    }
}
