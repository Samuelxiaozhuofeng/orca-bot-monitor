import Foundation
import AppKit
import SwiftUI
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 卡片悬停全文浮卡：覆盖 3 个核心翻车点、定位、缓存、标已读与回复预选快速派活。
@MainActor
@Suite("卡片悬停全文浮卡", .serialized)
struct AttentionPreviewTests {
    private final class MockRunner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [[String]] = []
        private let handler: @Sendable ([String]) async throws -> Data
        init(_ handler: @escaping @Sendable ([String]) async throws -> Data) { self.handler = handler }
        var calls: [[String]] { lock.withLock { _calls } }
        private func record(_ args: [String]) { lock.withLock { _calls.append(args) } }
        func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
            record(args)
            return try await handler(args)
        }
    }

    private func makeUnread(sid: String = "chat-u1", stamp: Int64 = 100, bot: String = "代码助手",
                            host: HostRef = .local, summary: String = "截断摘要") -> PanelModel.Attention {
        let chat = UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)", summary: summary,
                              updatedAt: Date().addingTimeInterval(-30),
                              jump: .botChat(bot: bot, chatId: sid, host: host))
        let b = BotStatus(name: bot, host: host, lastActivity: Date().addingTimeInterval(-30),
                          hasUnread: true, unreadSummary: summary, unreadChats: [chat])
        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: host, reachable: true, bots: [b])], takenAt: Date())
        return PanelModel.build(snap).attention[0]
    }

    private func makeNeedsYou(uid: String = "i1", chatId: String? = "chat-q1", bot: String = "笔记助手",
                              fullText: String = "## 问题全文\n\n- 选项 A\n- 选项 B") -> PanelModel.Attention {
        let item = NeedsYouItem(uid: uid, questionKey: "q1", botName: bot, host: .local,
                                title: "默认用哪种遮法？", summary: "截断摘要", updatedAt: Date(),
                                jump: .appOnly, chatId: chatId, fullText: fullText)
        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, needsYou: [item])], takenAt: Date())
        return PanelModel.build(snap).attention[0]
    }

    // MARK: 翻车点 1：浮窗不抢焦点、不被误判为主面板、按钮可第一下点中且与面板/快速派活联动

    @Test("翻车点 1：浮窗不拿焦点、类名不含 MenuBarExtraWindow、支持非 key 首击")
    func nonActivatingPanelAndClassName() {
        _ = NSApplication.shared
        let panel = AttentionPreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!String(describing: type(of: panel)).contains("MenuBarExtraWindow"))

        let host = FirstMouseHostingView(rootView: EmptyView())
        #expect(host.acceptsFirstMouse(for: nil))
    }

    @Test("翻车点 1 + 标为已读：从浮卡点「标为已读」收起卡片与浮卡、清红点，不触发关面板重画")
    func markReadFromPreview() {
        _ = NSApplication.shared
        let suite = UserDefaults(suiteName: "test.preview.markread.\(UUID())")!
        let store = MonitorStore(autoStart: false, defaults: suite)
        let chat = UnreadChat(sessionId: "u1", marker: "u1@100", summary: "截断摘要",
                              updatedAt: Date(), jump: .botChat(bot: "甲", chatId: "u1", host: .local))
        let bot = BotStatus(name: "甲", host: .local, lastActivity: Date(), hasUnread: true,
                            unreadSummary: "截断摘要", unreadChats: [chat])
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot]))
        store.setPanelVisible(true)
        #expect(store.panel.attention.count == 1)
        #expect(store.menuBar.icon == .orcaWaiting)

        let card = store.panel.attention[0]
        store.preview.offscreenOnly = true
        store.preview.showNow(card, cardRect: NSRect(x: 900, y: 600, width: 380, height: 100), window: nil, offscreen: true)
        #expect(store.preview.isShown)

        // 模拟点浮卡底部「标为已读」
        store.preview.onMarkRead?(card)
        store.preview.hideImmediately()
        #expect(!store.preview.isShown)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
    }

    @Test("回复入口：点浮卡「回复」打开快速派活并预选机器人和那段对话；未读/拍板直接发到原对话；发完回到默认新对话")
    func replyPreselectsBotAndChat() async {
        let suite = UserDefaults(suiteName: "test.preview.reply.\(UUID())")!
        let m = QuickDispatchModel(defaults: suite, preferNewChat: true)
        var botA = BotStatus(name: "甲", host: .local, lastActivity: Date())
        botA.homeWorktreeId = "folder:a"
        var botB = BotStatus(name: "乙", host: .local, lastActivity: Date().addingTimeInterval(-60))
        botB.homeWorktreeId = "folder:b"

        // 1. 预选「乙」的特定对话 chat-unread-9（对话一览还没回来也能立刻发到它）
        let pre = QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "chat-unread-9", fallbackTitle: "未读对话")
        m.load([botA, botB], preselect: pre)
        #expect(m.current?.name == "乙")
        #expect(m.destination == .chat(id: "chat-unread-9", title: "未读对话"))

        m.text = "收到，先这样"
        var sent: [DispatchRequest] = []
        let ok = await m.send { req in
            sent.append(req)
            return .success(DispatchReceipt(chatId: "chat-unread-9"))
        }
        #expect(ok)
        #expect(sent.count == 1)
        #expect(sent[0].bot.name == "乙")
        #expect(sent[0].destination == .chat(id: "chat-unread-9", title: "未读对话"))
        // 发完回到默认「＋新对话」，不会粘在旧对话上
        #expect(m.destination == .newChat)

        // 2. 预选的对话恰好是主对话：对话一览到达后自动合并成「主对话」（不重复出现）
        m.chatLoader = { _ in
            try? await Task.sleep(nanoseconds: 20_000_000)
            return ChatList(home: ChatSummary(id: "home-b", title: "主对话", lastActivity: Date()), recent: [])
        }
        m.load([botA, botB], preselect: QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "home-b", fallbackTitle: "未读对话"))
        #expect(m.destination == .chat(id: "home-b", title: "未读对话"))
        #expect(await eventually { m.destination == .home })
        #expect(m.destinations.filter { if case .chat(let id, _) = $0 { return id == "home-b" }; return false }.isEmpty)

        // 3. 拍板卡没有 chatId 时预选主对话
        m.chatLoader = nil
        m.load([botA, botB], preselect: QuickDispatchPreselect(host: .local, botName: "甲", sessionId: nil, fallbackTitle: "拍板对话"))
        #expect(m.current?.name == "甲")
        #expect(m.destination == .home)
    }

    @Test("审查返修：预选对话 B 在列表未到时发送失败，随后列表按 A、B 到达，目的地仍对位到 B，重试不会发给 A")
    func preselectRealignsWhenChatListArrivesAfterFailure() async {
        let suite = UserDefaults(suiteName: "test.preview.realign.\(UUID())")!
        let m = QuickDispatchModel(defaults: suite, preferNewChat: true)
        var bot = BotStatus(name: "乙", host: .local, lastActivity: Date())
        bot.homeWorktreeId = "folder:b"

        let gate = AsyncStream<Void>.makeStream()
        m.chatLoader = { _ in
            for await _ in gate.stream { break }
            return ChatList(
                home: ChatSummary(id: "home-b", title: "主对话", lastActivity: Date()),
                recent: [
                    ChatSummary(id: "chat-a", title: "对话 A", lastActivity: Date()),
                    ChatSummary(id: "chat-b", title: "对话 B", lastActivity: Date().addingTimeInterval(-60)),
                ]
            )
        }

        // 1. 从浮卡预选 B，列表未到时先发并失败
        m.load([bot], preselect: QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "chat-b", fallbackTitle: "未读对话"))
        #expect(m.destination == .chat(id: "chat-b", title: "未读对话"))

        m.text = "回给 B 的消息"
        let firstOk = await m.send { _ in .failure(DispatchFailure(why: "网络抖动")) }
        #expect(!firstOk)
        if case .failed = m.phase {} else { Issue.record("第一次发送应处于失败态") }

        // 2. 失败态下对话列表按 [A, B] 到达：目的地必须重新对位到 B，不能漂移到 A
        gate.continuation.yield(())
        gate.continuation.finish()
        await waitUntil { m.chats != nil }
        guard case .chat(let destId, let destTitle) = m.destination else {
            Issue.record("目的地应仍为已有对话 B，实际为 \(m.destination)")
            return
        }
        #expect(destId == "chat-b")
        #expect(destTitle == "对话 B")

        // 3. 按提示重试：必须发给 B，绝不发给 A
        var retriedTo: [DispatchDestination] = []
        let retryOk = await m.send { req in
            retriedTo.append(req.destination)
            return .success(DispatchReceipt(chatId: "chat-b"))
        }
        #expect(retryOk)
        #expect(retriedTo == [.chat(id: "chat-b", title: "对话 B")])
    }

    // MARK: 翻车点 2：悬停延迟、过桥不闪退、移出收起、主面板关闭立刻收起

    @Test("翻车点 2：未满延迟移走不弹不读；卡片移到浮卡不闪退；移开后收起；主面板关掉立刻收起")
    func hoverLifecycleAndPanelClose() async {
        let runner = MockRunner { _ in
            Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"全文内容"}]}}"#.utf8)
        }
        let ctrl = AttentionPreviewController(reader: FullMessageReader(runner: runner))
        let clock = ManualClock()
        ctrl.clock = clock.clock
        ctrl.offscreenOnly = true
        ctrl.showDelay = 0.4
        ctrl.closeDelay = 0.25
        ctrl.setPanelVisible(true)

        let card = makeUnread()
        let rect = NSRect(x: 900, y: 600, width: 380, height: 100)

        // 移入后很快移走（未满 showDelay）：不弹浮卡，也不起 agent read 子进程；旧倒数被取消，时间再走也不误弹
        ctrl.cardHover(card, hovering: true, cardRect: rect, window: nil)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: 0.39)
        await settle()
        #expect(!ctrl.isShown, "未满 showDelay 不能弹")
        ctrl.cardHover(card, hovering: false, cardRect: rect, window: nil)
        #expect(await eventually { clock.sleepers == 0 }, "移走后旧的弹出倒数必须被取消")
        clock.advance(by: 5)
        await settle()
        #expect(!ctrl.isShown)
        #expect(runner.calls.isEmpty)

        // 悬停满 showDelay：浮卡出现并读取全文
        ctrl.cardHover(card, hovering: true, cardRect: rect, window: nil)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: 0.4)
        await waitUntil { ctrl.isShown && ctrl.model.content == .loaded("全文内容") }
        #expect(ctrl.isShown)
        #expect(ctrl.model.content == .loaded("全文内容"))

        // 从卡片移向浮卡：先离开卡片，在 closeDelay 内进入浮卡 → 不闪退（关闭倒数被取消，时间再走也不收）
        ctrl.cardHover(card, hovering: false, cardRect: rect, window: nil)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: 0.1)
        ctrl.previewHover(true)
        #expect(await eventually { clock.sleepers == 0 })
        clock.advance(by: 5)
        await settle()
        #expect(ctrl.isShown)

        // 从浮卡移出到空白处：满 closeDelay 自动收起
        ctrl.previewHover(false)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: 0.25)
        await waitUntil { !ctrl.isShown }
        #expect(!ctrl.isShown)

        // 再次悬停打开，然后主面板关闭：立刻收起（不等 closeDelay），之后时间再走也不误弹
        ctrl.cardHover(card, hovering: true, cardRect: rect, window: nil)
        #expect(await eventually { clock.sleepers == 1 })
        clock.advance(by: 0.4)
        await waitUntil { ctrl.isShown }
        #expect(ctrl.isShown)
        ctrl.setPanelVisible(false)
        #expect(!ctrl.isShown)
        #expect(ctrl.model.attention == nil)
        clock.advance(by: 5)
        await settle()
        #expect(!ctrl.isShown)
    }

    private func waitUntil(timeout: TimeInterval = 10, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: 翻车点 3：反复悬停不重复起子进程；加载中显摘要；失败保摘要；拍板卡零子进程

    @Test("翻车点 3：反复进出同一未读卡只起一次 agent read；加载中显示摘要；失败保留摘要；拍板卡零子进程")
    func deduplicationLoadingErrorAndNeedsYou() async {
        let runner = MockRunner { args in
            try? await Task.sleep(nanoseconds: 50_000_000)
            if args.contains("--id=orca_session_id:fail-chat") {
                throw CLIError.timedOut(10)
            }
            return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"完整 Markdown 回复"}]}}"#.utf8)
        }
        let ctrl = AttentionPreviewController(reader: FullMessageReader(runner: runner))
        ctrl.offscreenOnly = true
        ctrl.showDelay = 0.01
        ctrl.closeDelay = 0.01
        ctrl.setPanelVisible(true)

        let unread = makeUnread(sid: "ok-chat", stamp: 100, summary: "截断摘要 A")
        let rect = NSRect(x: 900, y: 600, width: 380, height: 100)

        // 首次悬停：加载中先看到摘要，随后拿到全文
        ctrl.showNow(unread, cardRect: rect, window: nil, offscreen: true)
        #expect(ctrl.model.content == .loading(fallback: "截断摘要 A"))
        await waitUntil { ctrl.model.content == .loaded("完整 Markdown 回复") }
        #expect(ctrl.model.content == .loaded("完整 Markdown 回复"))
        #expect(runner.calls.count == 1)

        // 收起后再反复悬停 3 次：全部命中缓存，子进程数仍为 1
        for _ in 0..<3 {
            ctrl.hideImmediately()
            ctrl.showNow(unread, cardRect: rect, window: nil, offscreen: true)
            await waitUntil { ctrl.model.content == .loaded("完整 Markdown 回复") }
            #expect(ctrl.model.content == .loaded("完整 Markdown 回复"))
        }
        #expect(runner.calls.count == 1)

        // 失败时明说「读取全文失败」并保留摘要
        let failing = makeUnread(sid: "fail-chat", stamp: 1, bot: "故障助手", summary: "旧摘要还在")
        ctrl.showNow(failing, cardRect: rect, window: nil, offscreen: true)
        await waitUntil { if case .failed = ctrl.model.content { return true }; return false }
        if case .failed(let fallback, let reason) = ctrl.model.content {
            #expect(fallback == "旧摘要还在")
            #expect(reason.contains("读取全文失败"))
        } else {
            Issue.record("失败后应进入 .failed 并保留摘要")
        }

        // 拍板卡直接用 fullText，不起任何新子进程
        let before = runner.calls.count
        let ny = makeNeedsYou()
        ctrl.showNow(ny, cardRect: rect, window: nil, offscreen: true)
        #expect(ctrl.model.content == .loaded("## 问题全文\n\n- 选项 A\n- 选项 B"))
        #expect(runner.calls.count == before)
    }

    // MARK: 定位与过桥走廊

    @Test("定位：优先面板左侧，放不下放右侧，都放不下放下方，始终不出屏；过桥走廊防闪退")
    func placementAndBridge() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 380, height: 320)

        // 1. 面板在右上角 → 浮卡放面板左侧
        let rightPanel = NSRect(x: 1000, y: 260, width: 420, height: 620)
        let cardInRight = NSRect(x: 1018, y: 720, width: 384, height: 110)
        let fLeft = PreviewPlacement.frame(size: size, card: cardInRight, panel: rightPanel, visible: screen)
        #expect(fLeft.maxX <= rightPanel.minX - PreviewPlacement.gap + 0.5)
        #expect(screen.contains(fLeft))
        // 卡片与浮卡之间的间隙点属于安全走廊
        let gapPoint = NSPoint(x: rightPanel.minX - 4, y: cardInRight.midY)
        #expect(PreviewPlacement.isPointerSafe(gapPoint, card: cardInRight, preview: fLeft))
        #expect(!PreviewPlacement.isPointerSafe(NSPoint(x: 50, y: 50), card: cardInRight, preview: fLeft))

        // 2. 面板贴在屏幕最左侧 → 左侧放不下，自动放右侧
        let leftPanel = NSRect(x: 10, y: 260, width: 420, height: 620)
        let cardInLeft = NSRect(x: 28, y: 720, width: 384, height: 110)
        let fRight = PreviewPlacement.frame(size: size, card: cardInLeft, panel: leftPanel, visible: screen)
        #expect(fRight.minX >= leftPanel.maxX + PreviewPlacement.gap - 0.5)
        #expect(screen.contains(fRight))

        // 3. 窄屏两侧都放不下 → 放下方并限制在屏内
        let narrowScreen = NSRect(x: 0, y: 0, width: 700, height: 800)
        let centerPanel = NSRect(x: 140, y: 360, width: 420, height: 420)
        let cardInCenter = NSRect(x: 158, y: 650, width: 384, height: 100)
        let fBelow = PreviewPlacement.frame(size: size, card: cardInCenter, panel: centerPanel, visible: narrowScreen)
        #expect(fBelow.maxY <= centerPanel.minY - PreviewPlacement.gap + 0.5)
        #expect(narrowScreen.contains(fBelow))
    }
}
