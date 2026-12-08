import Foundation
import Testing
@testable import OrcaMonitorCore

/// 选旧对话时的短预览：文字整理成能读的一行；系统 / 工人消息不当作「你」显示；两样都没有就没有预览。
@Suite("旧对话短预览")
struct ChatPreviewTests {
    @Test("去掉 Markdown 记号、链接图片语法，换行并成空格，截断")
    func clean() {
        #expect(ChatPreview.clean("## 已完成\n- 左边原文、**右边**题目\n> 引用一句") == "已完成 左边原文、右边题目 引用一句")
        #expect(ChatPreview.clean("看 [这份表](file:///x.md) 和 ![图](a.png) `代码` *斜体*") == "看 这份表 和 代码 斜体")
        #expect(ChatPreview.clean(String(repeating: "长", count: 100))!.count == 61)
        #expect(ChatPreview.clean("  \n ") == nil && ChatPreview.clean(nil) == nil)
    }

    @Test("系统 / 工人发来的消息不显示成「你」，只显示它的回复；两样都没有就没有预览")
    func systemMessages() {
        let sys = ChatSummary(id: "a", title: "t", lastActivity: nil,
                              lastAsked: "──── From: ORCA:ITEMS (orca:items) (status) ────\nSubject: x", lastSaid: "**好的**")
        #expect(sys.preview == ChatPreview(you: nil, it: "好的", at: nil))
        #expect(ChatSummary(id: "b", title: "t", lastActivity: nil, lastAsked: "", lastSaid: nil).preview == nil)
        let both = ChatSummary(id: "c", title: "t", lastActivity: nil, lastAsked: "整理桌面", lastSaid: "好\n了")
        #expect(both.preview == ChatPreview(you: "整理桌面", it: "好 了", at: nil))
    }

    @Test("对话一览带上每段对话的上次交代和最后一句；主对话忙时的「在忙什么」不拿系统消息")
    func parsed() throws {
        let data = Data(#"{"ok":true,"result":{"chats":[{"id":"h","home":true,"lastAsked":"──── From: X","lastSaid":"收到"},{"id":"c","title":"旧","lastActivityAt":1000,"lastAsked":"问","lastSaid":"答"}]}}"#.utf8)
        let l = try OrcaParser.parseChatList(data)
        #expect(l.homeAsked == nil && l.home?.preview?.it == "收到")
        #expect(l.chat(for: .chat(id: "c", title: "旧"))?.preview == ChatPreview(you: "问", it: "答", at: Date(timeIntervalSince1970: 1)))
        #expect(l.chat(for: .newChat) == nil)
    }
}
