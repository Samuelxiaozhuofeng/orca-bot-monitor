import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 未读卡片「标为已读」全链路行为测试：面板、菜单栏红点与数字、通知、重启持久化和关面板不重画。
@MainActor
@Suite("未读标为已读（全链路）", .serialized)
struct ReadUnreadFlowTests {
    private func makeDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        UserDefaults(suiteName: "test.readunread.\(tag)")!
    }

    private func chat(_ sid: String, stamp: Int64, summary: String, bot name: String = "甲", host: HostRef = .local) -> UnreadChat {
        UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)", summary: summary,
                   updatedAt: Date().addingTimeInterval(-30),
                   jump: .botChat(bot: name, chatId: sid, host: host))
    }

    private func unreadBot(_ name: String, host: HostRef = .local, working: Bool = false, chats: [UnreadChat]) -> BotStatus {
        BotStatus(name: name, host: host, isWorking: working, workingTitles: working ? ["在干活"] : [],
                  workingSince: working ? Date().addingTimeInterval(-120) : nil,
                  lastActivity: Date().addingTimeInterval(-30),
                  hasUnread: !chats.isEmpty, unreadSummary: chats.first?.summary,
                  jump: chats.first?.jump ?? .appOnly, unreadChats: chats)
    }

    @Test("翻车点 1：标已读后卡片立刻收起；同一对话来新回复（marker 变）→ 卡片回来并弹新未读通知")
    func markReadThenNewReplyReappearsAndNotifies() {
        _ = NSApplication.shared
        let store = MonitorStore(autoStart: false, defaults: makeDefaults())
        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        let h1 = HostSnapshot(host: .local, reachable: true,
                              bots: [unreadBot("甲", working: true, chats: [chat("c1", stamp: 100, summary: "已派工人在做")])])
        store.receive(h1)
        store.setPanelVisible(true)
        #expect(posted.isEmpty) // 首轮建基线不弹
        #expect(store.panel.attention.count == 1)
        #expect(store.menuBar.icon == .orcaWaiting)

        // 点「标为已读」：卡片立刻收起，菜单栏从红点退成绿点（因为甲还在干活）
        store.markUnreadRead(store.panel.attention[0])
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orcaBusy)

        // 下一轮还是旧的未读 marker：卡片继续隐藏，不弹通知
        store.receive(h1)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orcaBusy)
        #expect(posted.isEmpty)

        // 同一对话 c1 来了新回复（marker 变了）：卡片重新出现、红点亮起、新未读通知照常弹
        let h2 = HostSnapshot(host: .local, reachable: true,
                              bots: [unreadBot("甲", working: true, chats: [chat("c1", stamp: 200, summary: "活干完了，请看")])])
        store.receive(h2)
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].summary == "活干完了，请看")
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(posted.count == 1)
        #expect(posted[0].kind == .unread)
        #expect(posted[0].title == "「甲」有新回复")
        #expect(posted[0].body == "活干完了，请看")
    }

    @Test("翻车点 2：一个 bot 两段未读，标已读后其中一段有新回复 → 卡片回来且只算新的那段")
    func twoUnreadChatsThenOneGetsNewReply() {
        _ = NSApplication.shared
        let store = MonitorStore(autoStart: false, defaults: makeDefaults())
        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        let c1Old = chat("c1", stamp: 100, summary: "第一段旧话")
        let c2Old = chat("c2", stamp: 200, summary: "第二段旧话")
        let h1 = HostSnapshot(host: .local, reachable: true, bots: [unreadBot("甲", chats: [c2Old, c1Old])])
        store.receive(h1)
        store.setPanelVisible(true)
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].headline == "有 2 段新回复没看")

        // 一次标掉卡片里两段
        store.markUnreadRead(store.panel.attention[0])
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)

        // c1 来新回复，c2 维持旧 marker
        let c1New = chat("c1", stamp: 300, summary: "第一段新回复")
        let h2 = HostSnapshot(host: .local, reachable: true, bots: [unreadBot("甲", chats: [c1New, c2Old])])
        store.receive(h2)
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].headline == "有新回复没看")
        #expect(store.panel.attention[0].summary == "第一段新回复")
        #expect(store.panel.attention[0].unreadMarkers == ["c1@300"])
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(posted.count == 1)
        #expect(posted[0].body == "第一段新回复")
    }

    @Test("翻车点 3：菜单栏红点与数字和面板一致；重启应用后已读记录仍有效，且 Orca 里读掉后自动清理")
    func menuBarConsistencyAndRestartPersistence() {
        _ = NSApplication.shared
        let suite = makeDefaults()
        let snap = HostSnapshot(host: .local, reachable: true,
                                bots: [unreadBot("甲", working: true, chats: [chat("c1", stamp: 100, summary: "后台在跑")])])

        // 第一次运行：打开数字、标已读
        let store1 = MonitorStore(autoStart: false, defaults: suite)
        store1.showMenuBarCounts = true
        store1.receive(snap)
        store1.setPanelVisible(true)
        #expect(store1.menuBar.icon == .orcaWaiting)
        #expect(store1.menuBar.text == "1 忙 · 1 等你")

        store1.markUnreadRead(store1.panel.attention[0])
        #expect(store1.panel.attention.isEmpty)
        #expect(store1.menuBar.icon == .orcaBusy)
        #expect(store1.menuBar.text == "1 忙")

        // 模拟重启应用：用同一个 UserDefaults 创建新 store（此时面板还是关着的！）
        let store2 = MonitorStore(autoStart: false, defaults: suite)
        var store2Publishes = 0
        let bag = store2.objectWillChange.sink { store2Publishes += 1 }
        defer { bag.cancel() }

        // 重启后首轮收到同一条未读：菜单栏不亮红点、数字不含「等你」，关面板时不触发面板重画
        store2.receive(snap)
        #expect(store2Publishes == 0)
        #expect(store2.menuBar.icon == .orcaBusy)
        #expect(store2.menuBar.text == "1 忙")

        // 点开面板：依然没有这张未读卡片
        store2.setPanelVisible(true)
        #expect(store2.panel.attention.isEmpty)

        // 在 Orca 里把这条真正读掉后，偏好里的旧记录被自动清理干净
        let cleared = HostSnapshot(host: .local, reachable: true,
                                   bots: [unreadBot("甲", working: true, chats: [])])
        store2.receive(cleared)
        #expect(suite.dictionary(forKey: "readUnreadMarkers") == nil)
    }
}
