import Foundation
import Carbon.HIToolbox
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 假发送：记下每次 `agent send`，可设成失败或变慢。不碰真实 Orca。
final class FakeSend: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [String] = []
    var fail = false
    var delay: TimeInterval = 0
    var sent: [String] { lock.lock(); defer { lock.unlock() }; return _sent }

    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
        if args.starts(with: ["bot", "chats"]) {
            return Data(#"{"ok":true,"result":{"chats":[{"id":"home-1","home":true,"homeOf":"owner"}]}}"#.utf8)
        }
        lock.lock()
        let failing = fail
        if !failing { _sent.append(args.first { $0.hasPrefix("--text=") }.map { String($0.dropFirst(7)) } ?? "") }
        lock.unlock()
        if failing { return Data(#"{"ok":false,"error":{"message":"No agent here"}}"#.utf8) }
        return Data(#"{"ok":true,"result":{"status":"accepted"}}"#.utf8)
    }
}

private func wait(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

@MainActor
@Suite("面板拍板与快速派活", .serialized)
struct ReplyFlowTests {
    let target = SendTarget(botName: "日常管家", host: .local, sessionId: "chat-1")

    @Test("点了选项先倒数，期间连点只发一条；到点发出，过一会儿问题收起")
    func countdownThenSendOnce() async {
        let fake = FakeSend()
        let c = ReplyCenter(sender: MessageSender(runner: fake), undoDelay: 0.3, linger: 0.1)
        #expect(c.answer(key: "k", answer: "色块", message: "关于…色块", target: target))
        #expect(!c.answer(key: "k", answer: "横线", message: "关于…横线", target: target))
        if case .counting = c.entry("k")?.phase {} else { Issue.record("应在倒数") }
        #expect(fake.sent.isEmpty)
        await wait(0.6)
        #expect(fake.sent == ["关于…色块"])
        await wait(0.3)
        #expect(c.answeredKeys == ["k"])
        #expect(!c.answer(key: "k", answer: "横线", message: "x", target: target))
        #expect(fake.sent.count == 1)
    }

    @Test("倒数期间撤销：什么都不发；再选一次只发新选的")
    func undo() async {
        let fake = FakeSend()
        let c = ReplyCenter(sender: MessageSender(runner: fake), undoDelay: 0.3, linger: 0.1)
        c.answer(key: "k", answer: "A", message: "A", target: target)
        c.undo("k")
        #expect(c.entry("k") == nil)
        c.answer(key: "k", answer: "B", message: "B", target: target)
        await wait(0.7)
        #expect(fake.sent == ["B"])
    }

    @Test("发送失败：原处显示原因，可重试，重试成功只多发一条")
    func failureThenRetry() async {
        let fake = FakeSend()
        fake.fail = true
        let c = ReplyCenter(sender: MessageSender(runner: fake), undoDelay: 0, linger: 0.1)
        c.answer(key: "k", answer: "A", message: "A", target: target, immediately: true)
        await wait(0.2)
        #expect(c.entry("k")?.phase == .failed("没发：Orca 里找不到这段聊天了（可能已关闭）"))
        fake.fail = false
        c.retry("k")
        c.retry("k")
        await wait(0.2)
        #expect(fake.sent == ["A"])
        if case .sent = c.entry("k")?.phase {} else { Issue.record("应已发出") }
    }

    @Test("快速派活：Tab 首尾相接地换 bot")
    func quickPick() {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.quick.\(UUID())")!)
        m.load([BotStatus(name: "甲", host: .local, isWorking: true, lastActivity: Date()),
                BotStatus(name: "乙", host: .remote("demo-vps"), lastActivity: Date()),
                BotStatus(name: "丙", host: .local, lastActivity: Date().addingTimeInterval(-60))])
        #expect(m.bots.map(\.name) == ["甲", "丙", "乙"])
        #expect(m.busyHint == nil)   // 没读到对话一览时不按「整个 bot 在忙」误报（见 QuickDispatchTests）
        m.cycleBot(1); #expect(m.current?.name == "丙"); #expect(m.busyHint == nil)
        m.cycleBot(1); m.cycleBot(1); #expect(m.current?.name == "甲")
        m.cycleBot(-1); #expect(m.current?.name == "乙")
    }

    @Test("快速派活：回车连按只发一条，发到 bot 的主聊天；失败时话还在、能看到原因")
    func quickSend() async {
        let fake = FakeSend()
        fake.delay = 0.2
        let c = ReplyCenter(sender: MessageSender(runner: fake))
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.quick.\(UUID())")!)
        m.load([BotStatus(name: "日常管家", host: .local)])
        m.text = "整理桌面"
        async let first = m.send(using: c)
        async let second = m.send(using: c)
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(fake.sent == ["整理桌面"])
        fake.fail = true
        m.load([BotStatus(name: "日常管家", host: .local)])
        m.text = "再来一件"
        #expect(await m.send(using: c) == false)
        #expect(m.text == "再来一件")
        if case .failed = m.phase {} else { Issue.record("应显示没发出去") }
    }

    @Test("快捷键：默认 ⌥ 空格；改了立即换上并记住，重启后还在；被占用时保留旧的并提示")
    func hotKeySettings() {
        let d = UserDefaults(suiteName: "test.hotkey.\(UUID())")!
        var registered: [HotKeyCombo] = []
        var taken: Set<UInt32> = []
        let reg: (HotKeyCombo) -> Bool = { c in
            if taken.contains(c.keyCode) { return false }
            registered.append(c); return true
        }
        let s = HotKeySettings(defaults: d, registrar: reg)
        #expect(s.combo == .standard)
        #expect(s.combo.display == "⌥ 空格")
        let k = HotKeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | cmdKey))
        #expect(s.change(to: k))
        #expect(s.combo.display == "⌃⌘ K")
        #expect(registered.last == k)
        #expect(HotKeySettings(defaults: d, registrar: reg).combo == k)

        taken = [UInt32(kVK_ANSI_J)]
        #expect(!s.change(to: HotKeyCombo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey))))
        #expect(s.combo == k)
        #expect(registered.last == k)
        #expect(s.problem?.contains("被系统或别的 App 占用") == true)
        #expect(!s.change(to: HotKeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey))))
        s.restoreDefault()
        #expect(s.combo == .standard && s.problem == nil)
    }

    @Test("启动时快捷键注册不上：给出看得见的提示")
    func hotKeyTakenAtLaunch() {
        let s = HotKeySettings(defaults: UserDefaults(suiteName: "test.hotkey.\(UUID())")!, registrar: { _ in false })
        #expect(s.problem?.contains("⌥ 空格") == true)
    }
}
