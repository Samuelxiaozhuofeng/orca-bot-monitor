import Foundation
import AppKit
import Testing
@testable import OrcaBotMonitor
import OrcaMonitorCore

/// 快速派活面板（收起式）：键位、选项重置、对话一览晚到、失败后不跑偏、不重发、自动收起、焦点、忙碌提示、位置。发送一律用假的。
@MainActor
@Suite("快速派活键位与目的地", .serialized)
struct QuickDispatchTests {
    static func localBot(_ name: String, ago: TimeInterval = 0, working: Set<String> = []) -> BotStatus {
        var b = BotStatus(name: name, host: .local, isWorking: !working.isEmpty, workingTitles: working.isEmpty ? [] : ["别的事"],
                          lastActivity: Date().addingTimeInterval(-ago))
        b.homeWorktreeId = "folder:\(name)"
        b.workingChatIds = working
        return b
    }
    let bots = [localBot("甲"), localBot("乙", ago: 10), localBot("丙", ago: 20)]

    private func model(chats: [String: ChatList] = [:], delay: [String: TimeInterval] = [:]) -> QuickDispatchModel {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.\(UUID())")!)
        m.chatLoader = { bot in
            if let d = delay[bot.name] { try? await Task.sleep(nanoseconds: UInt64(d * 1e9)) }
            return chats[bot.name]
        }
        return m
    }

    private func list(_ titles: String...) -> ChatList {
        ChatList(homeId: "home", homeAsked: "整理文件", recent: titles.map { ChatSummary(id: "id-\($0)", title: $0, lastActivity: nil) })
    }

    /// 记录每次派活请求的假发送；results 依次给出结果（用完后都算成功）。
    final class Spy {
        var calls: [DispatchRequest] = []
        var results: [Result<DispatchReceipt, DispatchFailure>] = []
        func send(_ r: DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> {
            calls.append(r)
            return results.isEmpty ? .success(DispatchReceipt(chatId: "new-1")) : results.removeFirst()
        }
    }

    private func wait(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    @Test("←→：输入框空着换机器人，有字留给光标；Tab / ⇧Tab 任何时候都换")
    func arrowsAndTab() {
        let m = model()
        m.load(bots)
        #expect(m.handle(.right) == .handled); #expect(m.current?.name == "乙")
        #expect(m.handle(.left) == .handled); #expect(m.current?.name == "甲")
        #expect(m.handle(.left) == .handled); #expect(m.current?.name == "丙")
        m.text = "有字了"
        #expect(m.handle(.right) == .passThrough); #expect(m.current?.name == "丙")
        #expect(m.handle(.tab(back: false)) == .handled); #expect(m.current?.name == "甲")
        #expect(m.handle(.tab(back: true)) == .handled); #expect(m.current?.name == "丙")
        #expect(m.text == "有字了")   // 换机器人不清已写的字
    }

    @Test("↑↓ 换对话：列表关着 ↓ 展开并移到下一项、↑ 只展开；开着时选到哪就是哪；一打字列表收起")
    func upDownDestinations() async {
        let m = model(chats: ["甲": list("老话题")])
        m.load(bots)
        await wait(0.05)
        #expect(m.menu == nil && m.destination == .home)
        _ = m.handle(.up); #expect(m.menu == .destination && m.destination == .home)
        _ = m.handle(.escape); #expect(m.menu == nil)
        _ = m.handle(.down); #expect(m.menu == .destination && m.destination == .newChat)
        _ = m.handle(.down); #expect(m.destination == .chat(id: "id-老话题", title: "老话题"))
        _ = m.handle(.down); #expect(m.destination == .home)   // 首尾相接
        _ = m.handle(.up); #expect(m.destination == .chat(id: "id-老话题", title: "老话题"))
        m.text = "写"; m.edited()
        #expect(m.menu == nil && m.destination == .chat(id: "id-老话题", title: "老话题"))
    }

    @Test("选中「＋新对话」且列表开着：←→ 挑模型（有字也一样）；离开新对话模型回到它自己")
    func modelOnlyOnNewChat() {
        let m = model()
        m.load(bots)
        _ = m.handle(.down)                                    // 展开并选到「＋新对话」
        m.text = "有字"
        #expect(m.handle(.right) == .handled); #expect(m.helper == .opus && m.current?.name == "甲")
        _ = m.handle(.left); _ = m.handle(.left); #expect(m.helper == .astra)
        #expect(m.hint == "这段新对话直接由 GPT-6.2 Astra 来当「甲」，照旧读它的身份和规矩。")
        _ = m.handle(.up); #expect(m.destination == .home && m.helper == .itself)
        #expect(m.handle(.right) == .passThrough)              // 主对话上 ←→ 不出模型选项，有字留给光标
        m.cycleModel(1); #expect(m.helper == .itself)          // 不是新对话时换不了模型
    }

    @Test("机器人列表开着时 ↑↓ 在里面移动；⌥数字直达；超出范围不动")
    func botMenuAndOption() {
        let m = model()
        m.load(bots)
        m.toggleMenu(.bot)
        _ = m.handle(.down); #expect(m.current?.name == "乙" && m.menu == .bot)
        _ = m.handle(.up); _ = m.handle(.up); #expect(m.current?.name == "丙" && m.menu == .bot)
        #expect(m.handle(.option(2)) == .handled); #expect(m.current?.name == "乙" && m.menu == nil)
        _ = m.handle(.option(9)); #expect(m.current?.name == "乙")
    }

    @Test("↵：列表开着只收起列表不发送；关着才发。⌘↵ 任何时候直接开新对话。Esc 先收列表再关面板")
    func enterAndEscape() {
        let m = model()
        m.load(bots)
        m.text = "x"
        _ = m.handle(.down)
        #expect(m.handle(.enter) == .handled); #expect(m.menu == nil)
        #expect(m.handle(.enter) == .submit(forceNew: false))
        _ = m.handle(.up)
        #expect(m.handle(.commandEnter) == .submit(forceNew: true)); #expect(m.menu == nil)
        _ = m.handle(.up)
        #expect(m.handle(.escape) == .handled); #expect(m.menu == nil)
        #expect(m.handle(.escape) == .close)
    }

    @Test("换机器人：目的地回到主对话、模型回到它自己、列表收起，已写的字保留")
    func resetOnBotChange() {
        let m = model()
        m.load(bots)
        _ = m.handle(.down); _ = m.handle(.right)
        #expect(m.destination == .newChat && m.helper == .opus)
        m.text = "留着"
        _ = m.handle(.tab(back: false))
        #expect(m.current?.name == "乙" && m.destination == .home && m.helper == .itself && m.menu == nil && m.text == "留着")
    }

    @Test("对话一览到了才有「接着聊」；切走后旧 bot 的晚到结果被丢弃；读失败只是没有「接着聊」")
    func staleChatsDropped() async {
        let m = model(chats: ["甲": list("甲的旧话题"), "乙": list("乙的旧话题")], delay: ["甲": 0.3, "乙": 0.05])
        m.load(bots)
        #expect(m.destinations == [.home, .newChat])
        _ = m.handle(.right)   // 甲 的还没回来就切到乙
        await wait(0.5)
        #expect(m.current?.name == "乙")
        #expect(m.destinations == [.home, .newChat, .chat(id: "id-乙的旧话题", title: "乙的旧话题")])
        _ = m.handle(.right)   // 丙：读不到
        await wait(0.05)
        #expect(m.destinations == [.home, .newChat])
    }

    @Test("验收路径：→→ 选丙，↓ 到「＋新对话」，→→ 挑 Haiku，回车：发给丙的新对话；发完回到默认；其它目的地原话原样")
    func sendDestinations() async {
        let m = model(chats: ["丙": list("老话题")])
        m.load(bots)
        _ = m.handle(.right); _ = m.handle(.right)
        await wait(0.05)
        _ = m.handle(.down); _ = m.handle(.right); _ = m.handle(.right)
        m.text = "1+1 等于几"; m.edited()
        #expect(m.handle(.enter) == .submit(forceNew: false))
        let spy = Spy()
        #expect(await m.send(using: spy.send))
        #expect(spy.calls[0].bot.name == "丙" && spy.calls[0].destination == .newChat && spy.calls[0].helper == .haiku)
        #expect(spy.calls[0].message == "1+1 等于几")
        guard case .sent(let s) = m.phase else { Issue.record("应显示已发出"); return }
        #expect(s.summary == "已发给 丙 › 新对话（由 Claude Haiku 5.5 来当）")
        #expect(s.open == m.current!.dispatchedChatTarget(chatId: "new-1"))
        #expect(m.text.isEmpty && m.destination == .home && m.helper == .itself && m.menu == nil && m.current?.name == "丙")

        await wait(0.05)
        _ = m.handle(.up); _ = m.handle(.up)                   // 展开，↑ 到「老话题」
        m.text = "接着上次"; m.edited()
        #expect(await m.send(using: spy.send))
        #expect(spy.calls[1].destination == .chat(id: "id-老话题", title: "老话题"))
        #expect(spy.calls[1].message == "接着上次" && spy.calls[1].helper == .itself)
        guard case .sent(let s2) = m.phase else { Issue.record("应显示已发出"); return }
        #expect(s2.summary == "已发给 丙 › 老话题")

        m.text = "默认主对话"
        #expect(await m.send(using: spy.send))
        #expect(spy.calls[2].destination == .home && spy.calls[2].message == "默认主对话")

        m.text = "强制新对话"
        #expect(await m.send(forceNew: true, using: spy.send))
        #expect(spy.calls[3].destination == .newChat && spy.calls[3].helper == .itself)
    }

    @Test("B1：⌘↵ 开新对话失败后按回车重试，仍然是新对话（不改发到原先选的对话）")
    func forceNewRetryStaysNew() async {
        let m = model()
        m.load(bots)
        m.text = "要新开"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "Orca 没有回应"))]
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(m.destination == .newChat)
        #expect(m.phase == .failed(bot: "甲", why: "Orca 没有回应", canRetry: true))
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.map(\.destination) == [.newChat, .newChat])
    }

    @Test("B1：超时类失败（可能已发出）不提示按回车重试；原样再按回车不发，改了字才发")
    func uncertainNoBlindRetry() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经发出去了", uncertain: true))]
        #expect(!(await m.send(using: spy.send)))
        guard case .failed(_, _, let canRetry, _) = m.phase else { Issue.record("应显示失败"); return }
        #expect(!canRetry)
        #expect(!(await m.send(using: spy.send)))
        #expect(spy.calls.count == 1)
        m.text = "整理桌面，再说一次"
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2)
    }

    @Test("A 不重发：开新对话回执丢了带 operationId，同一请求再按回车只重放那一次，不当新的再开")
    func launchReplayOnly() async {
        let m = model()
        m.load(bots)
        _ = m.handle(.down)                      // 选到「＋新对话」
        m.text = "开一段"
        let replay = DispatchReplay.launch(spec: LaunchSpec(agent: "claude", model: nil, worktree: "folder:甲", prompt: "开一段"), operationId: "op-9")
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经开出来了", uncertain: true, replay: replay))]
        #expect(!(await m.send(using: spy.send)))
        guard case .failed(_, let why, let canRetry, _) = m.phase else { Issue.record("应显示失败"); return }
        #expect(!canRetry && why == "可能已经开出来了")   // 原因里自己说明怎么办，不另外引导「按回车重试」
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2)
        #expect(spy.calls[0].replay == nil && spy.calls[1].replay == replay && spy.calls[1].destination == .newChat)
        #expect(m.unconfirmed == nil)
    }

    @Test("A 不重发：开新对话超时且没有 operationId，原样再按回车一条都不发")
    func launchUncertainNoOp() async {
        let m = model()
        m.load(bots)
        m.text = "开一段"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经开出来了，先去 Orca 看一眼", uncertain: true))]
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(!(await m.send(using: spy.send)))
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(spy.calls.count == 1)
    }

    @Test("应用里默认选中「＋新对话」：打开、换机器人、发完都回到新对话；VPS 上的 bot 没有新对话就默认主对话")
    func defaultsToNewChat() async {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.\(UUID())")!, preferNewChat: true)
        m.load(bots + [BotStatus(name: "工头", host: .remote("demo-vps"))])
        #expect(m.destination == .newChat)
        m.text = "开个新话题"
        let spy = Spy()
        #expect(await m.send(forceNew: false, using: spy.send))
        #expect(spy.calls.first?.destination == .newChat)
        #expect(m.destination == .newChat)
        m.text = ""
        _ = m.handle(.right)
        #expect(m.destination == .newChat)
        while m.current?.name != "工头" { _ = m.handle(.right) }
        #expect(m.destination == .home)
    }

    @Test("VPS 上的 bot：没有「＋新对话」；⌘↵ 明说不发，不改发到别处")
    func vpsNoNewChat() async {
        let m = model()
        m.load([BotStatus(name: "工头", host: .remote("demo-vps"))])
        #expect(m.destinations == [.home])
        m.text = "看看备份"
        let spy = Spy()
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(spy.calls.isEmpty)
        #expect(m.phase == .failed(bot: "工头", why: QuickDispatchModel.vpsNoNewChat(.home), canRetry: false))
        #expect(m.hint?.contains("VPS") == true)
    }

    @Test("B3：发送结束（成功或失败）焦点都回到输入框")
    func focusAfterSend() async {
        let m = model()
        m.load(bots)
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "x")), .success(DispatchReceipt(chatId: nil))]
        m.text = "一"
        var before = m.focusRequest
        _ = await m.send(using: spy.send)
        #expect(m.focusRequest > before)
        before = m.focusRequest
        _ = await m.send(using: spy.send)
        #expect(m.focusRequest > before)
    }

    @Test("B4：同一次面板里连发两条，第一条的计时不会提前收起第二条的提示")
    func autoCloseOnlyOwn() async {
        let m = model()
        m.load(bots)
        m.autoCloseDelay = 0.3
        var closes = 0
        m.onAutoClose = { closes += 1 }
        let spy = Spy()
        m.text = "第一条"
        _ = await m.send(using: spy.send)
        await wait(0.15)
        m.text = "第二条"
        _ = await m.send(using: spy.send)
        await wait(0.2)            // 第一条的 0.3 秒到了
        #expect(closes == 0)
        await wait(0.2)            // 第二条的到了
        #expect(closes == 1)
    }

    @Test("B5：对话一览没到 / 读失败时，不拿「整个 bot 在忙」来提示主对话会排队；确认主对话在忙才提示")
    func busyHintOnlyWhenHomeBusy() async {
        let busy = Self.localBot("甲", working: ["home"])
        let m = model(chats: ["甲": list()], delay: ["甲": 0.2])
        m.load([busy, Self.localBot("乙", ago: 10, working: ["side"])])
        #expect(m.busyHint == nil)            // 还没到
        await wait(0.3)
        #expect(m.busyHint?.contains("整理文件") == true && m.busyHint?.contains("⌘↵") == true)
        _ = m.handle(.down)
        #expect(m.busyHint == nil)            // 改成新对话
        _ = m.handle(.tab(back: false))
        await wait(0.05)
        #expect(m.current?.name == "乙" && m.busyHint == nil)   // 读不到 + 只是别的对话在忙
    }

    @Test("B7：再按快捷键只在面板在屏上且拿着焦点时才收起，否则重新呼出")
    func hotKeyDecision() {
        #expect(QuickDispatchController.hotKeyCloses(visible: true, isKey: true))
        #expect(!QuickDispatchController.hotKeyCloses(visible: true, isKey: false))
        #expect(!QuickDispatchController.hotKeyCloses(visible: false, isKey: false))
    }

    @Test("B2：面板按顶边定位，变高、小屏、副屏都整块在可见区域内")
    func placement() {
        let mac = NSRect(x: 0, y: 0, width: 1512, height: 944)       // MacBook 去掉菜单栏后的可见区
        let top = QuickPanelPlacement.anchorTop(in: mac)
        for h in [300.0, 600, 900, 1400] {
            let f = QuickPanelPlacement.frame(size: NSSize(width: 600, height: h), visible: mac, top: top)
            #expect(mac.contains(f))
            if h <= 600 { #expect(f.maxY == top) }               // 不太高时顶边不动，往下长
        }
        let side = NSRect(x: -1920, y: 200, width: 1920, height: 1050) // 左边的副屏
        let f = QuickPanelPlacement.frame(size: NSSize(width: 600, height: 700), visible: side,
                                          top: QuickPanelPlacement.anchorTop(in: side))
        #expect(side.contains(f))
        let tiny = NSRect(x: 0, y: 0, width: 500, height: 400)
        #expect(tiny.contains(QuickPanelPlacement.frame(size: NSSize(width: 600, height: 700), visible: tiny, top: 380)))
    }

    @Test("发失败：话还在，看得到原因，不重发")
    func sendFails() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "Orca 没有回应"))]
        #expect(!(await m.send(using: spy.send)))
        #expect(spy.calls.count == 1 && m.text == "整理桌面")
        #expect(m.phase == .failed(bot: "甲", why: "Orca 没有回应", canRetry: true))
    }
}
