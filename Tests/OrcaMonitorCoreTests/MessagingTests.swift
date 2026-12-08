import Foundation
import Testing
@testable import OrcaMonitorCore

/// 代主人发消息：问题结构、发给谁、怎么发、防重复。全部用假执行器，不碰真实 Orca。
@Suite("发消息")
struct MessagingTests {
    let items = try! OrcaParser.parseNeedsYou(Fixture.data("items_needs_you"), host: .local)

    @Test("等你拍板：读出问题、选项和推荐项，以及回复该发去的聊天")
    func decisionsFromFixture() {
        let it = items.first { $0.uid == "00000000-0000-4000-8000-000000000025" }!
        #expect(it.decisions.count == 1)
        #expect(it.decisions[0].prompt == "可以推送并合进 main 吗？")
        #expect(it.decisions[0].options.map(\.label) == ["可以，推送并合并", "先别推"])
        #expect(it.decisions[0].options.map(\.recommended) == [true, false])
        #expect(it.fullText == "示例问题正文25")
        #expect(it.replyTarget == SendTarget(botName: "媒体助手", host: .local, sessionId: "00000000-0000-4000-8000-000000000035"))
    }

    @Test("事项动态里的提问写法（questions + 推荐下标）也认；一个事项可以有多个问题")
    func askFormat() {
        let q: [String: Any] = ["questions": [
            ["prompt": "原型手感可以吗？", "options": [["label": "可以"], ["label": "要改"]]],
            ["prompt": "保留撤销吗？", "options": [["label": "保留"], ["label": "不要"]], "recommended": 0],
        ]]
        let d = OrcaParser.decisions(q)
        #expect(d.map(\.prompt) == ["原型手感可以吗？", "保留撤销吗？"])
        #expect(d[0].options.map(\.recommended) == [false, false])
        #expect(d[1].options.map(\.recommended) == [true, false])
    }

    @Test("发给 bot 的话带上事项标题和问题原文")
    func replyText() {
        #expect(ReplyText.answer(title: "默认提醒样式", prompt: "默认用哪种？", answer: " 色块 ")
                == "关于「默认提醒样式」里的问题「默认用哪种？」，我的回答：色块")
        #expect(ReplyText.answer(title: "录音保留多久", prompt: nil, answer: "7 天") == "关于「录音保留多久」，我的回答：7 天")
    }

    @Test("发到问题所在的聊天：排队发（不打断），正文以 - 开头也不会被当成参数")
    func sendToChat() async throws {
        let r = ScriptedRunner { _ in Fixture.data("send_accepted") }
        let s = MessageSender(runner: r)
        try await s.send("--now 先停一下", to: SendTarget(botName: "日常管家", host: .local, sessionId: "abc"))
        #expect(r.calls == [["agent", "send", "--id=orca_session_id:abc", "--text=--now 先停一下", "--json"]])
        #expect(!r.calls[0].contains("--now"))
    }

    @Test("VPS 上的 bot：查主聊天和发消息都带 --environment")
    func remote() async throws {
        let r = ScriptedRunner { args in Fixture.data(args.starts(with: ["bot", "chats"]) ? "chats_home" : "send_accepted") }
        let s = MessageSender(runner: r)
        try await s.send("看看备份", to: SendTarget(botName: "云端助手", host: .remote("demo-vps"), sessionId: nil))
        #expect(r.calls[0] == ["bot", "chats", "--bot", "云端助手", "--json", "--environment", "demo-vps"])
        #expect(r.calls[1].suffix(2) == ["--environment", "demo-vps"])
    }

    @Test("第 2 条：没指定聊天时发到 bot 的主聊天（跳过已关闭的旧主聊天）；每次现查，主对话换了就发到新的")
    func homeChat() async throws {
        let box = Box("chats_home")
        let r = ScriptedRunner { args in args.starts(with: ["bot", "chats"]) ? box.data() : Fixture.data("send_accepted") }
        let s = MessageSender(runner: r)
        let t = SendTarget(botName: "日常管家", host: .local, sessionId: nil)
        try await s.send("一", to: t)
        box.json = #"{"ok":true,"result":{"chats":[{"id":"new-home","home":true,"homeOf":"owner"}]}}"#
        try await s.send("二", to: t)
        let sends = r.calls.filter { $0.first == "agent" }
        #expect(sends[0].contains("--id=orca_session_id:00000000-0000-4000-8000-000000000028"))
        #expect(sends[1].contains("--id=orca_session_id:new-home"))
    }

    /// 可换内容的假应答（模拟主对话换了）。
    final class Box: @unchecked Sendable {
        var fixture: String?, json: String?
        init(_ fixture: String) { self.fixture = fixture }
        func data() -> Data { json.map { Data($0.utf8) } ?? Fixture.data(fixture!) }
    }

    @Test("第 5 条：明确没发写「没发」；写命令已调用但结果不明写「结果不明，可能已发出」；查询超时不说可能已发出")
    func sendFails() async {
        let r = ScriptedRunner { args in Fixture.data(args.starts(with: ["bot", "chats"]) ? "chats_home" : "send_unknown_agent") }
        let s = MessageSender(runner: r)
        let t = SendTarget(botName: "日常管家", host: .local, sessionId: nil)
        do { try await s.send("hi", to: t); Issue.record("应该失败") } catch {
            #expect(SendErrorText.describe(error) == "没发：Orca 里找不到这段聊天了（可能已关闭）")
            #expect(SendErrorText.headline(bot: "日常管家", uncertain: SendErrorText.isUncertain(error)) == "没发给「日常管家」")
        }
        // 查主对话超时：还没发。
        let q = ScriptedRunner { args in if args.starts(with: ["bot", "chats"]) { throw CLIError.timedOut(20) }; return Fixture.data("send_accepted") }
        do { try await MessageSender(runner: q).send("hi", to: t); Issue.record("应该失败") } catch {
            #expect(!SendErrorText.isUncertain(error))
            #expect(SendErrorText.describe(error).hasPrefix("没发") && !SendErrorText.describe(error).contains("可能已"))
        }
        #expect(q.calls.allSatisfy { $0.first != "agent" })
        // 发送本身超时：结果不明。
        let w = ScriptedRunner { args in if args.first == "agent" { throw CLIError.timedOut(20) }; return Fixture.data("chats_home") }
        do { try await MessageSender(runner: w).send("hi", to: t); Issue.record("应该失败") } catch {
            #expect(SendErrorText.isUncertain(error))
            #expect(SendErrorText.describe(error).contains("结果不明，可能已发出，先去 Orca 看一眼"))
            #expect(SendErrorText.headline(bot: "日常管家", uncertain: true) == "发给「日常管家」的结果不明")
        }
    }

    // MARK: 待发队列

    let t0 = Date(timeIntervalSince1970: 1_000)
    let target = SendTarget(botName: "b", host: .local, sessionId: "c")

    @Test("倒数期间连点只算一次；到点只交出去一次")
    func outboxNoDoubles() {
        var o = Outbox()
        let r1 = o.schedule(key: "k", answer: "A", message: "m", target: target, now: t0, delay: 3)
        #expect(r1)
        let r2 = o.schedule(key: "k", answer: "B", message: "m", target: target, now: t0, delay: 3)
        #expect(!r2)
        let r3 = o.takeDue(now: t0.addingTimeInterval(2.9))
        #expect(r3.isEmpty)
        let r4 = o.takeDue(now: t0.addingTimeInterval(3))
        #expect(r4.map(\.answer) == ["A"])
        let r5 = o.takeDue(now: t0.addingTimeInterval(9))
        #expect(r5.isEmpty)
        let r6 = o.schedule(key: "k", answer: "C", message: "m", target: target, now: t0, delay: 3)
        #expect(!r6)
        o.finish("k", error: nil, now: t0.addingTimeInterval(4))
        let r7 = o.schedule(key: "k", answer: "C", message: "m", target: target, now: t0, delay: 3)
        #expect(!r7)
    }

    @Test("撤销只在倒数期间有效；撤销后什么都不发，可以重新选")
    func outboxUndo() {
        var o = Outbox()
        o.schedule(key: "k", answer: "A", message: "m", target: target, now: t0, delay: 3)
        let r8 = o.undo("k")
        #expect(r8)
        let r9 = o.takeDue(now: t0.addingTimeInterval(5))
        #expect(r9.isEmpty)
        o.schedule(key: "k", answer: "B", message: "m", target: target, now: t0, delay: 3)
        _ = o.takeDue(now: t0.addingTimeInterval(3))
        let r10 = o.undo("k")
        #expect(!r10)
    }

    @Test("发失败留在原处可重试；发出后过一会儿才算答完")
    func outboxFailRetry() {
        var o = Outbox()
        o.schedule(key: "k", answer: "A", message: "m", target: target, now: t0, delay: 0)
        _ = o.takeDue(now: t0)
        o.finish("k", error: "连不上", now: t0)
        #expect(o.entry("k")?.phase == .failed("连不上"))
        let r11 = o.retry("k")
        #expect(r11?.phase == .sending)
        let r12 = o.retry("k")
        #expect(r12 == nil)
        o.finish("k", error: nil, now: t0.addingTimeInterval(1))
        #expect(o.answered(now: t0.addingTimeInterval(1.5), linger: 1.3).isEmpty)
        #expect(o.answered(now: t0.addingTimeInterval(2.4), linger: 1.3) == ["k"])
    }

    @Test("面板：一件事的问题都答完才收起卡片；重新提问会再出现")
    func panelHidesAnswered() {
        var it = needs("i", bot: "b")
        it.decisions = [Decision(prompt: "一", options: []), Decision(prompt: "二", options: [])]
        let snap = MonitorSnapshot(hosts: [hostSnap(needs: [it])], takenAt: fixtureNow)
        #expect(PanelModel.build(snap, answered: [it.answerKey(0)]).attention.count == 1)
        #expect(PanelModel.build(snap, answered: [it.answerKey(0), it.answerKey(1)]).attention.isEmpty)
        var asked = it
        asked.questionKey = "i#e2"
        let again = MonitorSnapshot(hosts: [hostSnap(needs: [asked])], takenAt: fixtureNow)
        #expect(PanelModel.build(again, answered: [it.answerKey(0), it.answerKey(1)]).attention.count == 1)
    }

    // MARK: 通知按钮

    @Test("等你拍板的通知：选项（推荐加标记、长的截断）+ 自己写回复 + 稍后提醒；放不下先砍选项")
    func notificationButtons() {
        var it = needs("i", bot: "b")
        it.decisions = [Decision(prompt: "选哪个", options: [
            .init(label: "默认保持色块，横线放在设置里可选，老用户不受影响", recommended: true),
            .init(label: "B"), .init(label: "C"), .init(label: "D"), .init(label: "E")])]
        let b = NotificationPlan.needsYou(it)
        #expect(b.count <= NotificationPlan.maxButtons)
        #expect(b.suffix(2) == [.reply(title: "自己写回复…"), .snooze])
        guard case .option(0, let first) = b[0] else { Issue.record("第一个应是选项"); return }
        #expect(first.hasSuffix("…（推荐）"))
        #expect(first.count <= NotificationPlan.maxLabel)
        it.decisions.append(Decision(prompt: "第二问", options: [.init(label: "X")]))
        #expect(NotificationPlan.needsYou(it) == [.reply(title: "自己写回复…"), .snooze])
        #expect(NotificationPlan.chat == [.reply(title: "回复…"), .open, .snooze])
    }

    @Test("通知里带的回复信息存取一致；选项发出去的话和面板里一样")
    func notificationReplyRoundTrip() {
        let it = items[0]
        let r = NotificationReply.forItem(it)
        let back = NotificationReply.decode(r.encode())
        #expect(back == r)
        #expect(back?.answerKey == it.answerKey(0))
        #expect(back?.message(for: "可以，推送并合并")
                == ReplyText.answer(title: it.title, prompt: "可以推送并合进 main 吗？", answer: "可以，推送并合并"))
        let chat = NotificationReply(target: SendTarget(botName: "b", host: .remote("demo-vps"), sessionId: "s"))
        #expect(NotificationReply.decode(chat.encode()) == chat)
        #expect(chat.message(for: " 好的 ") == "好的")
    }

    @Test("新出现的等你拍板通知带上按钮，回复发到问题所在聊天；刚忙完的通知能回复那段聊天")
    func eventsCarryReply() {
        var d = ChangeDetector()
        _ = d.process(host: hostSnap(bots: [bot("b", working: true)], needs: []))
        var it = needs("i", bot: "b")
        it.chatId = "chat-q"
        it.decisions = [Decision(prompt: "推吗", options: [.init(label: "推", recommended: true)])]
        let ev = d.process(host: hostSnap(bots: [bot("b")], needs: [it]))
        let n = ev.first { $0.kind == .needsYou }!
        #expect(n.reply?.target.sessionId == "chat-q")
        #expect(n.buttons.first == .option(index: 0, title: "推（推荐）"))
        let done = ev.first { $0.kind == .botFinished }!
        #expect(done.reply?.target == SendTarget(botName: "b", host: .local, sessionId: "chat-b"))
        #expect(done.buttons == NotificationPlan.chat)
    }
}

/// 审查返修第 2 条：「刚忙完」通知的正文取自哪段聊天，回复就发到哪段。
@Suite("刚忙完通知的回复目标")
struct FinishedReplyTargetTests {
    @Test("有未读的旧聊天和刚说完话的新聊天不是同一段：回复和跳转都去说话的那段")
    func replyGoesToSpeakingChat() throws {
        let p = SeparateJumpTests.self
        var d = ChangeDetector()
        let before = p.homePS([p.agent("old", state: "done", unread: false, updated: 1796569000000),
                               p.agent("new", state: "working", unread: false, updated: 1796569100000)])
        _ = d.process(host: HostSnapshot(host: .local, reachable: true, bots: try OrcaParser.parsePS(before, host: .local).bots))
        let after = p.homePS([p.agent("old", state: "done", unread: true, updated: 1796569000000),
                              p.agent("new", state: "done", unread: false, updated: 1796569200000)])
        let ev = d.process(host: HostSnapshot(host: .local, reachable: true, bots: try OrcaParser.parsePS(after, host: .local).bots))
        let done = try #require(ev.first { $0.kind == .botFinished })
        #expect(done.body == "说了new")
        #expect(done.reply?.target.sessionId == "new")
        guard case .botChat(_, let chat, _, _, _) = done.jump else { Issue.record("应跳到聊天"); return }
        #expect(chat == "new")
    }
}

/// 审查返修第 5、6、7 条：通知上的回答先核对问题还在；多问题事项一次答完；失败提示说得出没发出去的是什么。
@Suite("通知上的回答")
struct NotificationAnswerTests {
    func item(_ decisions: Int, event: String = "e1") -> NeedsYouItem {
        var it = needs("i", bot: "b", event: event)
        it.chatId = "chat-q"
        it.decisions = (0..<decisions).map { Decision(prompt: "问\($0)", options: [.init(label: "好")]) }
        return it
    }

    @Test("问题还在：照常发；问题已不在（答掉了、重启后旧通知）：不发并说明；还没读到数据：也不发")
    func checksStillOpen() {
        let it = item(1)
        let r = NotificationReply.forItem(it)
        if case .send(let key, _, _, _, let retry) = NotificationAnswer.plan(r, text: "好", openItems: [it], freshId: "x") {
            #expect(key == it.answerKey(0)); #expect(retry)
        } else { Issue.record("问题还在应该发") }
        #expect(NotificationAnswer.plan(r, text: "好", openItems: [], freshId: "x")
                == .skip(note: NotificationAnswer.goneNote))
        #expect(NotificationAnswer.plan(r, text: "好", openItems: [item(1, event: "e2")], freshId: "x")
                == .skip(note: NotificationAnswer.goneNote))
        #expect(NotificationAnswer.plan(r, text: "好", openItems: nil, freshId: "x")
                == .skip(note: NotificationAnswer.notLoadedNote))
    }

    @Test("多问题事项在通知上自己写回复：发成功后这件事的所有问题都算答过，面板不能再发一遍")
    func multiQuestionCoversAll() {
        let it = item(2)
        let r = NotificationReply.forItem(it)
        let back = NotificationReply.decode(r.encode())!
        guard case .send(let key, let also, let msg, let target, _) = NotificationAnswer.plan(back, text: "都按推荐", openItems: [it], freshId: "x")
        else { Issue.record("应该发"); return }
        #expect(Set([key] + also) == [it.answerKey(0), it.answerKey(1)])
        var o = Outbox()
        o.schedule(key: key, answer: "都按推荐", message: msg, target: target, now: Date(timeIntervalSince1970: 0), delay: 0,
                   fromNotification: true, alsoAnswers: also, panelRetry: true)
        _ = o.takeDue(now: Date(timeIntervalSince1970: 0))
        o.finish(key, error: nil, now: Date(timeIntervalSince1970: 0))
        let answered = o.answered(now: Date(timeIntervalSince1970: 10), linger: 1)
        #expect(answered.isSuperset(of: [it.answerKey(0), it.answerKey(1)]))
        let again = o.schedule(key: it.answerKey(1), answer: "再答", message: "m", target: target,
                               now: Date(timeIntervalSince1970: 10), delay: 0)
        #expect(!again)
        let snap = MonitorSnapshot(hosts: [hostSnap(needs: [it])], takenAt: fixtureNow)
        #expect(PanelModel.build(snap, answered: answered).attention.isEmpty)
    }

    @Test("失败提示：面板里有卡片可重试才说「可以在面板里重试」，否则带上没发出去的原话")
    func failureNote() {
        let t = SendTarget(botName: "b", host: .local, sessionId: "s")
        var o = Outbox()
        o.schedule(key: "notif:1", answer: String(repeating: "长", count: 100), message: "m", target: t, now: .distantPast, delay: 0,
                   fromNotification: true)
        o.schedule(key: "k", answer: "好", message: "m", target: t, now: .distantPast, delay: 0, fromNotification: true, panelRetry: true)
        let chat = NotificationAnswer.failureNote(o.entry("notif:1")!, error: "连不上")
        #expect(chat.title == "没发给「b」")
        #expect(!chat.body.contains("面板"))
        #expect(chat.body.contains("「" + String(repeating: "长", count: 60) + "…」"))
        #expect(NotificationAnswer.failureNote(o.entry("k")!, error: "连不上").body == "连不上（可以在面板里重试）")
    }

    @Test("问题答掉后：通知中心里它还没弹的「稍后提醒」要撤掉；没读到的机器上的不动")
    func staleReminders() {
        let open = item(1)
        let gone = needs("g", bot: "b")
        let remote = needs("r", bot: "c", host: .remote("demo-vps"))
        let pending: [(id: String, bot: String, keys: [String])] = [
            ("p-open", "b", [open.answerKey(0)]), ("p-gone", "b", [gone.answerKey(0)]),
            ("p-remote", "c", [remote.answerKey(0)]), ("p-chat", "b", [])]
        #expect(NotificationAnswer.staleReminders(pending: pending, openItems: [open], loadedHosts: ["local"],
                                                  staleBots: []) == ["p-gone"])
    }
}

/// 最后一轮返修：第 2、3、4 处。
@Suite("最后一轮返修")
struct FinalFixTests {
    let t = SendTarget(botName: "b", host: .local, sessionId: "s")
    func multi(_ event: String = "e1") -> NeedsYouItem {
        var it = needs("i", bot: "b", event: event)
        it.decisions = [Decision(prompt: "一", options: []), Decision(prompt: "二", options: [])]
        return it
    }

    @Test("第 2 处：这个 bot 的事项这一轮没查到（沿用列表里也没有）：按「还没读到」处理，不说已不在；撤提醒时跳过它")
    func staleBotIsNotGone() {
        let it = needs("i", bot: "b")
        let r = NotificationReply.forItem(it)
        #expect(NotificationAnswer.plan(r, text: "好", openItems: [], staleBots: ["b"], freshId: "x")
                == .skip(note: NotificationAnswer.notLoadedNote))
        #expect(NotificationAnswer.plan(r, text: "好", openItems: [], staleBots: [], freshId: "x")
                == .skip(note: NotificationAnswer.goneNote))
        let pending: [(id: String, bot: String, keys: [String])] = [("p-stale", "b", [it.answerKey(0)]),
                                                                    ("p-gone", "c", [needs("g", bot: "c").answerKey(0)])]
        #expect(NotificationAnswer.staleReminders(pending: pending, openItems: [], loadedHosts: ["local"],
                                                  staleBots: ["local|b"]) == ["p-gone"])
    }

    @Test("第 3 处：多问题事项只答了一题，整件事的稍后提醒不撤；全答完才撤")
    func reminderNeedsAllAnswered() {
        let it = multi()
        let pending: [(id: String, bot: String, keys: [String])] = [("p", "b", [it.answerKey(0), it.answerKey(1)])]
        #expect(NotificationAnswer.remindersToDrop(pending: pending, answered: [it.answerKey(0)]).isEmpty)
        #expect(NotificationAnswer.remindersToDrop(pending: pending, answered: [it.answerKey(0), it.answerKey(1)]) == ["p"])
    }

    @Test("第 4 处：多问题回复失败后，第二题旁的重试能找到这条；改为单独答第二题后，旧失败记录清掉、不会重发")
    func retryAndSupersede() {
        let it = multi()
        let k0 = it.answerKey(0), k1 = it.answerKey(1)
        var o = Outbox()
        o.schedule(key: k0, answer: "都按推荐", message: "m", target: t, now: .distantPast, delay: 0,
                   fromNotification: true, alsoAnswers: [k1], panelRetry: true)
        _ = o.takeDue(now: .distantPast)
        o.finish(k0, error: "连不上", now: .distantPast)
        let retried = o.retry(k1)
        #expect(retried?.key == k0)
        o.finish(k0, error: "又连不上", now: .distantPast)
        let single = o.schedule(key: k1, answer: "只答第二题", message: "m2", target: t, now: .distantPast, delay: 0)
        #expect(single)
        #expect(o.entry(k0) == nil)
        let again = o.retry(k0)
        #expect(again == nil)
        #expect(o.takeDue(now: .distantPast).map(\.answer) == ["只答第二题"])
    }
}
