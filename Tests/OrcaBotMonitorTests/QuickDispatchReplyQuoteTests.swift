import Foundation
import AppKit
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 快速派活「它刚才说」引用区：入口复用浮卡全文、降级不增读、生命周期清理、误关草稿保留、折叠展开与离屏布局防翻车。
@MainActor
@Suite("快速派活回复引用区", .serialized)
struct QuickDispatchReplyQuoteTests {
    private static func localBot(_ name: String, ago: TimeInterval = 0, unreadSummary: String? = nil, lastSaid: String? = nil) -> BotStatus {
        var b = BotStatus(name: name, host: .local, lastActivity: Date().addingTimeInterval(-ago),
                          lastSaid: lastSaid, hasUnread: unreadSummary != nil, unreadSummary: unreadSummary)
        b.homeWorktreeId = "folder:\(name)"
        return b
    }

    private func makeModel(chats: [String: ChatList] = [:], delay: [String: TimeInterval] = [:]) -> QuickDispatchModel {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.quote.\(UUID())")!, preferNewChat: true)
        m.chatLoader = { bot in
            if let d = delay[bot.name] { try? await Task.sleep(nanoseconds: UInt64(d * 1e9)) }
            return chats[bot.name]
        }
        return m
    }

    private final class MockRunner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [[String]] = []
        private let handler: @Sendable ([String]) async throws -> Data
        init(_ handler: @escaping @Sendable ([String]) async throws -> Data) { self.handler = handler }
        var calls: [[String]] { lock.withLock { _calls } }
        func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
            lock.withLock { _calls.append(args) }
            return try await handler(args)
        }
    }

    private func waitUntil(timeout: TimeInterval = 3.0, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test("悬停浮卡点回复：直接复用浮卡已读到的全文、零新增读取；未加载完或失败时降级用已有摘要")
    func reusesLoadedPreviewTextWithoutExtraReads() async {
        _ = NSApplication.shared
        let fullMarkdown = "## 发布检查完成\n\n第一行结论\n\n- 单元测试全部通过\n- 安装包已生成"
        let runner = MockRunner { _ in
            Data(###"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"## 发布检查完成\n\n第一行结论\n\n- 单元测试全部通过\n- 安装包已生成"}]}}"###.utf8)
        }
        let suite = UserDefaults(suiteName: "test.qd.quote.store.\(UUID())")!
        let store = MonitorStore(autoStart: false, defaults: suite)
        let preview = AttentionPreviewController(reader: FullMessageReader(runner: runner))
        preview.offscreenOnly = true
        preview.setPanelVisible(true)

        let unreadChat = UnreadChat(sessionId: "chat-u1", marker: "chat-u1@1", summary: "截断摘要：已通过检查",
                                    updatedAt: Date(), jump: .botChat(bot: "代码助手", chatId: "chat-u1", host: .local))
        var bot = Self.localBot("代码助手", unreadSummary: "截断摘要：已通过检查")
        bot.unreadChats = [unreadChat]
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot]))
        store.setPanelVisible(true)
        let card = store.panel.attention[0]

        // 1. 浮卡读到全文后点回复 → 直接把全文传给快速派活，不增加任何 agent read 调用
        var forwarded: (PanelModel.Attention, String?)?
        preview.onReply = { a, text in
            forwarded = (a, text)
            store.openQuickDispatchForReply(a, replyText: text, offscreen: true)
        }
        preview.showNow(card, cardRect: NSRect(x: 900, y: 600, width: 380, height: 100), window: nil, offscreen: true)
        await waitUntil { preview.model.content == .loaded(fullMarkdown) }
        let readCallsAfterHover = runner.calls.count
        #expect(readCallsAfterHover == 1)

        preview.triggerReply()
        #expect(runner.calls.count == readCallsAfterHover)
        #expect(forwarded?.1 == fullMarkdown)
        #expect(store.quick.model.replyQuote == QuickDispatchModel.ReplyQuote(botName: "代码助手", text: fullMarkdown))
        #expect(!store.quick.model.quoteCollapsed)
        #expect(store.quick.model.current?.name == "代码助手")
        #expect(store.quick.model.destination == .chat(id: "chat-u1", title: "未读对话"))

        // 2. 浮卡读取失败时点回复 → 降级用已有摘要，不新增读取
        let failRunner = MockRunner { _ in throw CLIError.timedOut(10) }
        let failPreview = AttentionPreviewController(reader: FullMessageReader(runner: failRunner))
        failPreview.offscreenOnly = true
        failPreview.setPanelVisible(true)
        failPreview.onReply = { a, text in
            store.openQuickDispatchForReply(a, replyText: text, offscreen: true)
        }
        failPreview.showNow(card, cardRect: NSRect(x: 900, y: 600, width: 380, height: 100), window: nil, offscreen: true)
        await waitUntil { if case .failed = failPreview.model.content { return true }; return false }
        let callsBeforeReply = failRunner.calls.count
        failPreview.triggerReply()
        #expect(failRunner.calls.count == callsBeforeReply)
        #expect(store.quick.model.replyQuote == QuickDispatchModel.ReplyQuote(botName: "代码助手", text: "截断摘要：已通过检查"))
        store.quick.close(reason: "单测结束")
    }

    @Test("普通呼出不显示引用；从回复进入显示引用；换机器人、换对话、发送成功后消失，发送失败保留")
    func quoteLifecycleTransitions() async {
        let bots = [
            Self.localBot("甲", ago: 0, lastSaid: "甲的最后一句"),
            Self.localBot("乙", ago: 10, unreadSummary: "乙的摘要"),
            Self.localBot("丙", ago: 20),
        ]
        let chats: [String: ChatList] = [
            "乙": ChatList(
                home: ChatSummary(id: "home-b", title: "主对话", lastActivity: Date(),
                                  lastAsked: "上次问", lastSaid: "主对话简短预览"),
                recent: [
                    ChatSummary(id: "chat-reply", title: "发布讨论", lastActivity: Date(),
                                lastAsked: "检查好了吗", lastSaid: "简短预览"),
                    ChatSummary(id: "chat-other", title: "另一个话题", lastActivity: Date().addingTimeInterval(-60)),
                ]
            ),
        ]
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.quote.\(UUID())")!, preferNewChat: true)
        let gate = AsyncStream<Void>.makeStream()
        m.chatLoader = { bot in
            if bot.name == "乙" {
                for await _ in gate.stream { break }
            }
            return chats[bot.name]
        }

        // 1. 普通呼出：不显示引用
        m.load(bots)
        #expect(m.replyQuote == nil)

        // 2. 从回复进入：显示引用，且底栏不重复出现「它上次回：…」
        let pre = QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "chat-reply",
                                         fallbackTitle: "未读对话", replyQuote: "这是完整的 AI 回复正文。\n第二段详细说明。")
        m.load(bots, preselect: pre)
        #expect(m.replyQuote == QuickDispatchModel.ReplyQuote(botName: "乙", text: "这是完整的 AI 回复正文。\n第二段详细说明。"))
        #expect(!m.quoteCollapsed)

        // 异步对话一览到达并把占位对话对位到最近对话（同一对话）：引用必须保留，底栏不重复「它上次回」
        gate.continuation.yield(())
        gate.continuation.finish()
        await waitUntil { m.chats != nil }
        #expect(m.destination == .chat(id: "chat-reply", title: "发布讨论"))
        #expect(m.replyQuote?.botName == "乙")
        #expect(m.hint == nil)

        // 仅按 ↑ 展开对话列表看一眼（没有切换对话）：引用保留
        _ = m.handle(.up)
        #expect(m.menu == .destination && m.replyQuote != nil)
        _ = m.handle(.escape)
        #expect(m.menu == nil && m.replyQuote != nil)

        // 3. 换对话（↓ 切到下一项）：引用立刻消失
        _ = m.handle(.down)
        #expect(m.destination != .chat(id: "chat-reply", title: "发布讨论"))
        #expect(m.replyQuote == nil)

        // 4. 再次从回复进入 → 换机器人（Tab）：引用立刻消失
        m.load(bots, preselect: pre)
        #expect(m.replyQuote != nil)
        _ = m.handle(.tab(back: false))
        #expect(m.current?.name != "乙")
        #expect(m.replyQuote == nil)

        // 5. 再次从回复进入 → 发送失败保留引用，发送成功后引用消失
        m.load(bots, preselect: pre)
        #expect(m.replyQuote != nil)
        m.text = "收到，先这样发版"
        let failed = await m.send { _ in .failure(DispatchFailure(why: "网络抖动")) }
        #expect(!failed)
        #expect(m.replyQuote != nil)

        let ok = await m.send { _ in .success(DispatchReceipt(chatId: "chat-reply")) }
        #expect(ok)
        #expect(m.replyQuote == nil)
        #expect(m.text.isEmpty)
    }

    @Test("误关重开：带草稿重开保留引用区与折叠态；无草稿重开清除；原机器人消失则清除避免串台")
    func draftReopenPreservesQuoteAndPreventsCrossBotLeak() {
        let bots = [
            Self.localBot("甲", ago: 0),
            Self.localBot("乙", ago: 10),
        ]
        let m = makeModel()
        let pre = QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "chat-9",
                                         fallbackTitle: "未读对话", replyQuote: "**方案 A** 已准备好，请确认是否合并。")

        // 1. 从回复进入，写一半草稿并收起引用，误关后用普通快捷键重开 → 机器人、对话、草稿、引用区与收起态均保留
        m.load(bots, preselect: pre)
        m.toggleQuoteCollapsed()
        #expect(m.quoteCollapsed)
        #expect(m.replyQuote?.oneLineSummary == "方案 A 已准备好，请确认是否合并。")
        m.text = "我再核对一下细节"

        m.load(bots) // 普通重开（preselect == nil）
        #expect(m.current?.name == "乙")
        #expect(m.destination == .chat(id: "chat-9", title: "未读对话"))
        #expect(m.text == "我再核对一下细节")
        #expect(m.replyQuote == QuickDispatchModel.ReplyQuote(botName: "乙", text: "**方案 A** 已准备好，请确认是否合并。"))
        #expect(m.quoteCollapsed)

        // 2. 误关期间原机器人「乙」不在列表里了 → 退回「甲」的同时必须清掉「乙」的引用，绝不看着乙的回复发给甲
        m.load([Self.localBot("甲", ago: 0)])
        #expect(m.current?.name == "甲")
        #expect(m.text == "我再核对一下细节")
        #expect(m.replyQuote == nil)
        #expect(!m.quoteCollapsed)

        // 3. 无草稿误关再普通重开 → 引用区不保留
        m.text = ""
        m.load(bots, preselect: pre)
        #expect(m.replyQuote != nil)
        m.load(bots)
        #expect(m.replyQuote == nil)
    }

    @Test("离屏真实布局：长 Markdown + 超长无空格串不撑破宽度，引用区 6～8 行限高可滚动，收起/展开与多行输入均不出屏")
    func offscreenLayoutWrapScrollCollapseAndScreenBounds() async {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()))
        let quick = QuickDispatchController(replies: replies, defaults: UserDefaults(suiteName: "test.qd.quote.layout.\(UUID())")!)
        quick.model.chatLoader = { _ in nil }
        let bots = [Self.localBot("代码助手"), Self.localBot("日常管家", ago: 60)]
        defer { quick.close(reason: "单测结束") }

        let longUnbrokenToken = "https://example.com/release/" + String(repeating: "abcdef0123456789", count: 14)
        let longMarkdown = """
        ## 回归验收与发布摘要

        本次改动已全部跑通，完整产物地址：\(longUnbrokenToken)

        - **快速派活引用区**：默认展示约 6～8 行，更长在区内滚动
        - **宽度安全**：遇到超长无空格串、代码块、表格都不会把面板撑宽
        - **生命周期**：换机器人、换对话或发送成功后自动清除

        > 提示：如果不方便看全文，可以点右上角「收起」缩成一行摘要。

        ```swift
        let extremelyLongCodeLineWithoutBreaks = "0123456789_0123456789_0123456789_0123456789_0123456789_0123456789"
        ```

        | 检查项 | 结果 | 备注说明 |
        | --- | :---: | --- |
        | 单元测试 | 通过 | 含离线布局与边界用例 |
        | 深浅色对比度 | 通过 | 弱于主输入框且清晰可读 |
        | 屏幕边界 | 通过 | 与多行输入框叠加仍不出屏 |
        """

        // 1. 普通打开基线高度
        quick.show(bots: bots, offscreen: true)
        await quick.settleOffscreenLayoutAsync()
        let basePanel = quick.panelFrame
        #expect(basePanel.width == 600)
        #expect(quick.quoteFrame == .zero)

        // 2. 从回复进入（长 Markdown + 超长无空格串）：宽度严格 600，引用区受限高且内容超出可视高度（可滚动）
        let pre = QuickDispatchPreselect(host: .local, botName: "代码助手", sessionId: "chat-1",
                                         fallbackTitle: "发布讨论", replyQuote: longMarkdown)
        quick.show(bots: bots, preselect: pre, offscreen: true)
        await quick.settleOffscreenLayoutAsync()

        let expandedPanel = quick.panelFrame
        let expandedQuote = quick.quoteFrame
        #expect(expandedPanel.width == 600, "超长无空格文本与 Markdown 不得撑破 600pt 宽度")
        #expect(expandedPanel.height > basePanel.height + 120)
        #expect(expandedQuote.height >= 120)
        #expect(quick.quoteVisibleBodyHeight <= quick.model.quoteMaxBodyHeight + 1)
        #expect(quick.quoteContentHeight > quick.quoteVisibleBodyHeight + 30, "长回复内容应超过默认 6～8 行可视高度以启用区内滚动")
        if let screen = quick.visibleScreenFrame {
            #expect(screen.contains(expandedPanel))
        }

        // 3. 叠加 6 行多行输入：面板继续长高但完整落在屏幕可见区域内，且文字区与发送按钮不重叠
        quick.model.text = (1...6).map { "回复第 \($0) 点：按建议执行，顺便帮我确认深色模式效果。" }.joined(separator: "\n")
        await quick.settleOffscreenLayoutAsync()
        let combinedPanel = quick.panelFrame
        #expect(combinedPanel.width == 600)
        #expect(combinedPanel.height > expandedPanel.height + 40)
        #expect(!quick.inputTextFrame.intersects(quick.sendButtonFrame))
        #expect(quick.inputTextFrame.maxX <= quick.sendButtonFrame.minX)
        if let screen = quick.visibleScreenFrame {
            #expect(screen.contains(combinedPanel))
        }

        // 4. 收起成一行摘要：引用区和面板高度明显回落；再展开恢复
        quick.model.text = ""
        await quick.settleOffscreenLayoutAsync()
        quick.model.toggleQuoteCollapsed()
        await quick.settleOffscreenLayoutAsync()
        let collapsedPanel = quick.panelFrame
        let collapsedQuote = quick.quoteFrame
        #expect(collapsedPanel.width == 600)
        #expect(collapsedQuote.height > 20 && collapsedQuote.height < 55)
        #expect(collapsedPanel.height < expandedPanel.height - 80)

        quick.model.toggleQuoteCollapsed()
        await quick.settleOffscreenLayoutAsync()
        #expect(abs(quick.panelFrame.height - expandedPanel.height) <= 2)
    }
}
