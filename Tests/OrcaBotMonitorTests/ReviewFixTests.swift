import Foundation
import Carbon.HIToolbox
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 审查返修：每条一个「修前红、修后绿」的行为测试。
@MainActor
@Suite("审查返修", .serialized)
struct ReviewFixTests {
    // 第 1 条
    @Test("派活发送中关掉再打开：不会重置成可编辑，也发不出第二条")
    func reopenWhileSending() async {
        let fake = FakeSend()
        fake.delay = 0.3
        let c = ReplyCenter(sender: MessageSender(runner: fake))
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.q.\(UUID())")!)
        let bots = [BotStatus(name: "甲", host: .local), BotStatus(name: "乙", host: .local)]
        m.load(bots)
        m.text = "第一件"
        async let first = m.send(using: c)
        await Task.yield()
        m.load(bots)              // Esc 后再按快捷键
        m.text = "第二件"
        let second = await m.send(using: c)
        _ = await first
        #expect(!second)
        #expect(fake.sent == ["第一件"])
        if case .sent(let s) = m.phase { #expect(s.bot == "甲" && s.text == "第一件") } else { Issue.record("应显示已发出") }
    }

    // 第 9 条
    @Test("单问题卡片：正文里没包含题干时，题干要显示出来")
    func promptShownWhenNotInFullText() {
        // 与样本 items_needs_you.json 第一件相同：正文和题干不一样。
        let it = NeedsYouItem(uid: "u", questionKey: "u#e275", botName: "媒体助手", host: .local, title: "示例任务24",
                              summary: "示例摘要", updatedAt: nil, jump: .appOnly, chatId: "c", fullText: "示例问题正文25",
                              decisions: [Decision(prompt: "可以推送并合进 main 吗？",
                                                   options: [.init(label: "可以，推送并合并", recommended: true), .init(label: "先别推")])])
        #expect(QuestionBlock.promptText(it, 0) == "可以推送并合进 main 吗？")
        var same = it
        same.fullText = "合并完成。可以推送并合进 main 吗？"
        #expect(QuestionBlock.promptText(same, 0) == nil)
    }

    // 第 10 条
    @Test("改键时被占用，取消录制后原快捷键注册成功：警告消失")
    func resumeClearsProblem() {
        var takenJ = true
        let s = HotKeySettings(defaults: UserDefaults(suiteName: "test.hk.\(UUID())")!, registrar: { c in
            !(takenJ && c.keyCode == UInt32(kVK_ANSI_J))
        })
        s.pause()
        #expect(!s.change(to: HotKeyCombo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey))))
        #expect(s.problem != nil)
        s.pause()
        takenJ = false
        s.resume()   // 关掉录制窗
        #expect(s.problem == nil)
    }
}

/// 第 3 条：录快捷键只吃录制窗自己的按键，每次打开清掉上次录到的。
@MainActor
@Suite("快捷键录制")
struct HotKeyCaptureTests {
    @Test("别的窗口（面板回复框、派活条）的按键原样放行；录制窗的组合键被录下")
    func onlyRecorderWindow() {
        let c = HotKeyCapture()
        #expect(!c.handle(keyCode: UInt16(kVK_ANSI_A), flags: [], inRecorder: false))
        #expect(!c.handle(keyCode: UInt16(kVK_ANSI_K), flags: [.command, .shift], inRecorder: false))
        #expect(c.captured == nil)
        #expect(c.handle(keyCode: UInt16(kVK_ANSI_K), flags: [.command, .shift], inRecorder: true))
        #expect(c.captured?.display == "⇧⌘ K")
        #expect(!c.handle(keyCode: UInt16(kVK_Return), flags: [], inRecorder: true))
        c.reset()
        #expect(c.captured == nil)
    }
}

/// 第 8 条：通知按钮类别登记保留系统里已有的，超上限先进先出，通用的「回复/打开/稍后」类别永远保留。
@Suite("通知按钮类别")
struct CategoryBookTests {
    @Test("重启后先并入系统里已有的类别；超上限淘汰最旧的自定义类别，保留通用类别")
    func keepsExistingAndChat() {
        var b = CategoryBook<Int>(cap: 3, keep: ["chat"])
        b.merge(existing: [("old1", 1), ("chat", 0)])
        let first = b.add("new1", 2)
        let dup = b.add("new1", 2)
        #expect(first)
        #expect(!dup)
        #expect(Set(b.ids) == ["old1", "chat", "new1"])
        b.add("new2", 3); b.add("new3", 4)
        #expect(b.ids.contains("chat"))
        #expect(!b.ids.contains("old1"))
        #expect(b.ids.filter { $0 != "chat" } == ["new1", "new2", "new3"])
        b.merge(existing: [("new2", 99)])
        #expect(b.values.contains(3))
    }
}

/// 最后一轮返修第 1 处：并入系统里已有的类别之前，不能写（一写就把系统里的旧类别整体覆盖掉）。
@Suite("通知类别：先读后写")
struct CategoryMergeFirstTests {
    @Test("合并前登记的（含通用类别、新通知的）都先攒着不写；合并后一次写入，旧类别和新登记的都在")
    func noWriteBeforeMerge() {
        var b = CategoryBook<Int>(cap: 30, keep: ["chat"])
        let wroteChat = b.add("chat", 0)
        let wroteNew = b.add("new1", 1)
        #expect(!wroteChat)
        #expect(!wroteNew)
        b.merge(existing: [("old1", 2)])
        #expect(Set(b.ids) == ["chat", "new1", "old1"])
        let wroteAfter = b.add("new2", 3)
        #expect(wroteAfter)
    }
}
