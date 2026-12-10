import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

@MainActor
@Suite("系统唤醒静默轮过滤（全链路）", .serialized)
struct SilentTurnFlowTests {
    private func makeDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        UserDefaults(suiteName: "test.silentturn.\(tag)")!
    }

    private func readJSON(entries: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["ok": true, "result": ["entries": entries]])
    }

    private func msg(_ role: String, _ text: String) -> [String: Any] {
        ["kind": "message", "role": role, "text": text]
    }

    private func tool(_ name: String = "execute") -> [String: Any] {
        ["kind": "tool", "name": name]
    }

    /// 可控假命令行执行器：按 sessionId / host 返回指定结果，并支持暂停验证「读取未返回前」的暂扣状态。
    final class ControlledReadRunner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []
        private var handlers: [String: Result<Data, Error>] = [:]
        private var heldKeys: Set<String> = []
        private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
        private var defaultData: Data

        init(defaultData: Data) { self.defaultData = defaultData }

        var calls: [[String]] { lock.withLock { recorded } }

        func setResult(forId id: String, _ result: Result<Data, Error>) {
            lock.withLock { handlers[id] = result }
        }

        func hold(id: String) {
            lock.withLock { _ = heldKeys.insert(id) }
        }

        func release(id: String) {
            let list: [CheckedContinuation<Void, Never>] = lock.withLock {
                heldKeys.remove(id)
                return waiters.removeValue(forKey: id) ?? []
            }
            for c in list { c.resume() }
        }

        func waitUntilCalled(id: String) async {
            let end = Date().addingTimeInterval(3)
            while Date() < end {
                let hit = lock.withLock { recorded.contains { $0.contains("--id=orca_session_id:\(id)") } }
                if hit { return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
            let idArg = args.first { $0.hasPrefix("--id=") } ?? ""
            let id = idArg.replacingOccurrences(of: "--id=orca_session_id:", with: "")
            let shouldHold = lock.withLock {
                recorded.append(args)
                return heldKeys.contains(id)
            }
            if shouldHold {
                await withCheckedContinuation { c in
                    lock.withLock {
                        if heldKeys.contains(id) {
                            waiters[id, default: []].append(c)
                        } else {
                            c.resume()
                        }
                    }
                }
            }
            let res: Result<Data, Error> = lock.withLock { handlers[id] ?? .success(defaultData) }
            return try res.get()
        }
    }

    final class SpyClassifier: SmartFilterClassifying, @unchecked Sendable {
        private let lock = NSLock()
        private var inputs: [SmartFilterInput] = []
        var callCount: Int { lock.withLock { inputs.count } }
        func classify(_ input: SmartFilterInput, apiKey: String) async throws -> SmartFilterVerdict {
            lock.withLock { inputs.append(input) }
            return SmartFilterVerdict(category: .readyForReview, confidence: 0.95, elapsed: 0.05)
        }
    }

    private func chat(_ sid: String, stamp: Int64, reply: String?, bot name: String = "甲",
                      host: HostRef = .local, prompt: String?) -> UnreadChat {
        UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)",
                   summary: reply.map { Summary.oneLine($0, max: 80) },
                   updatedAt: Date().addingTimeInterval(-5),
                   jump: .botChat(bot: name, chatId: sid, host: host, botId: "id-\(name)"),
                   fullReply: reply, chatTitle: "Home", wakingPrompt: prompt)
    }

    private func makeBot(_ name: String, host: HostRef = .local, working: Bool = false,
                         workingIds: Set<String> = [], chats: [UnreadChat] = [],
                         lastSaid: String? = nil, lastSaidChatId: String? = nil) -> BotStatus {
        var b = BotStatus(name: name, host: host, isWorking: working,
                          workingTitles: working ? ["干活中"] : [],
                          workingSince: working ? Date().addingTimeInterval(-30) : nil,
                          lastActivity: Date(),
                          lastSaid: lastSaid ?? chats.first?.fullReply,
                          hasUnread: !chats.isEmpty, unreadSummary: chats.first?.summary,
                          jump: chats.first?.jump ?? .botChat(bot: name, chatId: "", host: host, botId: "id-\(name)"),
                          unreadChats: chats)
        b.workingChatIds = workingIds
        b.lastSaidChatId = lastSaidChatId ?? chats.first?.sessionId
        return b
    }

    @Test("翻车点 1 & 3：静默一轮全出口过滤（含残留旧话与智能过滤跳过）→ 同一对话再说话正常出现并只弹一次；主人空回复零读取不滤")
    func silentThenSpokenAcrossAllOutputsAndOwnerEmptyUntouched() async {
        _ = NSApplication.shared
        let silentJSON = readJSON(entries: [
            msg("assistant", "上一轮旧话"),
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────\n完工"),
            msg("assistant", "NO_REPLY"),
        ])
        let spokenJSON = readJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_2 (worker_done) ────\n完工"),
            msg("assistant", "新主页已经合并，也装到你电脑上了。"),
        ])
        let runner = ControlledReadRunner(defaultData: silentJSON)
        runner.setResult(forId: "c1", .success(silentJSON))
        let classifier = SpyClassifier()

        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 smartClassifier: classifier,
                                 secretStore: MemorySecretStore(initial: "k"),
                                 messageReader: FullMessageReader(runner: runner))
        store.showMenuBarCounts = true
        store.setPanelVisible(true)
        store.smartFilter.isEnabled = true

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        // 基线轮
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲"), makeBot("乙")]))

        // 1. 静默轮（worktree ps 仍残留上一轮旧话），先卡住读取验证暂扣
        runner.hold(id: "c1")
        let silentChat = chat("c1", stamp: 100, reply: "上一轮旧话", bot: "甲",
                              prompt: "──── From: STRUCTWORKER_1 (worker_done) ────\n完工")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [silentChat]), makeBot("乙")]))

        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        #expect(store.island.model.state.unreadPages.isEmpty)
        #expect(posted.isEmpty)
        #expect(classifier.callCount == 0, "暂扣期间不能提前调智能过滤")

        // 放行：返回 NO_REPLY → 静默，全出口都看不到、不调智能过滤、不弹通知
        runner.release(id: "c1")
        await store.waitForSilentTurnIdle()
        await store.waitForSmartFilterIdle()
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        #expect(store.island.model.state.unreadPages.isEmpty)
        #expect(posted.isEmpty)
        #expect(classifier.callCount == 0, "判为静默后也不应调智能过滤")
        #expect(runner.calls.count == 1)

        // 同一 marker 再次刷新：命中内存结论，不重复跑 agent read
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [silentChat]), makeBot("乙")]))
        await store.waitForSilentTurnIdle()
        #expect(runner.calls.count == 1)

        // 2. 同一对话 c1 之后主机器人说了正经话（stamp 变为 200）→ 照常进所有出口、走智能过滤、只弹一次通知
        runner.setResult(forId: "c1", .success(spokenJSON))
        let spokenChat = chat("c1", stamp: 200, reply: "新主页已经合并，也装到你电脑上了。", bot: "甲",
                              prompt: "──── From: STRUCTWORKER_2 (worker_done) ────\n完工")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [spokenChat]), makeBot("乙")]))
        await store.waitForSilentTurnIdle()
        await store.waitForSmartFilterIdle()

        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].botName == "甲")
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(store.menuBar.text == "1 等你")
        #expect(store.island.model.state.unreadPages.count == 1)
        #expect(classifier.callCount == 1)
        #expect(posted.count == 1)
        #expect(posted[0].kind == .unread)
        #expect(posted[0].title == "「甲」有新回复")

        // 3. 主人亲口发的话 + 空回复：零 agent read，不滤、照常算未读
        let callsBeforeOwner = runner.calls.count
        store.smartFilter.isEnabled = false
        let ownerEmpty = chat("c2", stamp: 300, reply: nil, bot: "乙", prompt: "帮我检查一下")
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [makeBot("甲", chats: [spokenChat]), makeBot("乙", chats: [ownerEmpty])]))
        #expect(runner.calls.count == callsBeforeOwner, "主人亲口发起的对话不应触发 agent read")
        #expect(store.panel.attention.count == 2)
        #expect(posted.count == 2)
    }

    @Test("追加翻车点 2：读取未回来时来了新 marker 不套旧结论；读取期间被读掉或标已读后不再冒出来")
    func inFlightRaceNewMarkerAndReadWhilePending() async {
        _ = NSApplication.shared
        let silentJSON = readJSON(entries: [msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"), msg("assistant", "NO_REPLY")])
        let spokenJSON = readJSON(entries: [msg("user", "──── From: STRUCTWORKER_2 (worker_done) ────"), msg("assistant", "已经做好了")])
        let runner = ControlledReadRunner(defaultData: silentJSON)
        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 messageReader: FullMessageReader(runner: runner))
        store.setPanelVisible(true)
        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲"), makeBot("乙"), makeBot("丙")]))

        // A. c1@100 在途期间换成了 c1@200（主人或机器人新说了一句）
        runner.setResult(forId: "c1", .success(silentJSON))
        runner.hold(id: "c1")
        let oldChat = chat("c1", stamp: 100, reply: "旧话", bot: "甲", prompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [oldChat]), makeBot("乙"), makeBot("丙")]))
        await runner.waitUntilCalled(id: "c1")

        // c1@100 还没回来，c1@200 来了且是正经话
        let newChat = chat("c1", stamp: 200, reply: "已经做好了", bot: "甲", prompt: "──── From: STRUCTWORKER_2 (worker_done) ────")
        runner.setResult(forId: "c1", .success(spokenJSON))
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [newChat]), makeBot("乙"), makeBot("丙")]))
        runner.release(id: "c1")
        await store.waitForSilentTurnIdle()

        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].unreadMarkers == ["c1@200"])
        #expect(posted.count == 1)

        // B. 乙的 c2@100 在途期间被主人在 Orca 里读掉（unreadChats 变空）→ 回来不再冒出来
        runner.setResult(forId: "c2", .success(spokenJSON))
        runner.hold(id: "c2")
        let bChat = chat("c2", stamp: 100, reply: "乙的回复", bot: "乙", prompt: "──── From: STRUCTWORKER_3 (worker_done) ────")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [newChat]), makeBot("乙", chats: [bChat]), makeBot("丙")]))
        await runner.waitUntilCalled(id: "c2")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [newChat]), makeBot("乙"), makeBot("丙")]))
        runner.release(id: "c2")
        await store.waitForSilentTurnIdle()
        #expect(!store.panel.attention.contains { $0.botName == "乙" })
        #expect(!posted.contains { $0.subject == "乙" })

        // C. 丙的 c3@100 在途期间被本机标为已读 → 回来后不进面板、不亮红点、不弹通知
        runner.setResult(forId: "c3", .success(spokenJSON))
        runner.hold(id: "c3")
        let cChat = chat("c3", stamp: 100, reply: "丙的回复", bot: "丙", prompt: "──── From: STRUCTWORKER_4 (worker_done) ────")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("甲", chats: [newChat]), makeBot("乙"), makeBot("丙", chats: [cChat])]))
        await runner.waitUntilCalled(id: "c3")
        store.readUnread.markRead(host: .local, markers: ["c3@100"])
        runner.release(id: "c3")
        await store.waitForSilentTurnIdle()
        #expect(!store.panel.attention.contains { $0.botName == "丙" })
        #expect(!posted.contains { $0.subject == "丙" })
    }

    @Test("追加翻车点 3：「刚忙完」不重不漏（通知、提示音、岛 4 秒露面）——静默不出、说话只出一次、主人发起立刻出")
    func botFinishedSilentSuppressedSpokenOnceAndOwnerImmediate() async {
        _ = NSApplication.shared
        let silentJSON = readJSON(entries: [msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"), msg("assistant", "NO_REPLY")])
        let spokenJSON = readJSON(entries: [msg("user", "──── From: STRUCTWORKER_2 (worker_done) ────"), msg("assistant", "活干完了")])
        let runner = ControlledReadRunner(defaultData: silentJSON)

        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 messageReader: FullMessageReader(runner: runner))
        store.island.justDoneDuration = 5
        var posted: [MonitorEvent] = []
        var playedSounds: [AlertSound] = []
        store.notifier.onPost = { posted.append($0) }
        store.alertSounds.player = { playedSounds.append($0) }
        store.alertSounds.isOrcaFrontmost = { false }

        // 基线：甲、乙、丙都在干活
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", working: true, workingIds: ["c-a"]),
            makeBot("乙", working: true, workingIds: ["c-b"]),
            makeBot("丙", working: true, workingIds: ["c-c"]),
        ]))

        // 1. 甲被系统唤醒且静默收尾（残留旧话）：通知、提示音、岛露面全不出
        runner.setResult(forId: "c-a", .success(silentJSON))
        runner.hold(id: "c-a")
        let aChat = chat("c-a", stamp: 100, reply: "上一轮旧话", bot: "甲", prompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", chats: [aChat], lastSaid: "上一轮旧话", lastSaidChatId: "c-a"),
            makeBot("乙", working: true, workingIds: ["c-b"]),
            makeBot("丙", working: true, workingIds: ["c-c"]),
        ]))
        #expect(posted.isEmpty && playedSounds.isEmpty && store.island.justDone == nil)
        runner.release(id: "c-a")
        await store.waitForSilentTurnIdle()
        #expect(posted.isEmpty, "静默轮不弹「刚忙完」")
        #expect(playedSounds.isEmpty, "静默轮不响忙完提示音")
        #expect(store.island.justDone == nil, "静默轮岛不露面")

        // 2. 乙被系统唤醒且真说了话：等待时不弹，回来后只弹一次，重复刷新不重弹
        runner.setResult(forId: "c-b", .success(spokenJSON))
        runner.hold(id: "c-b")
        let bChat = chat("c-b", stamp: 200, reply: "活干完了", bot: "乙", prompt: "──── From: STRUCTWORKER_2 (worker_done) ────")
        let snapB = HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", chats: [aChat], lastSaid: "上一轮旧话", lastSaidChatId: "c-a"),
            makeBot("乙", chats: [bChat], lastSaid: "活干完了", lastSaidChatId: "c-b"),
            makeBot("丙", working: true, workingIds: ["c-c"]),
        ])
        store.receive(snapB)
        #expect(posted.isEmpty && playedSounds.isEmpty)

        runner.release(id: "c-b")
        await store.waitForSilentTurnIdle()
        #expect(posted.map(\.title) == ["「乙」刚忙完"])
        #expect(playedSounds.count == 1)

        // 重复刷新同一快照：不弹第二次
        store.receive(snapB)
        await store.waitForSilentTurnIdle()
        #expect(posted.count == 1)
        #expect(playedSounds.count == 1)

        // 3. 丙由主人亲口发起：零 agent read、立刻弹「刚忙完」且岛露面（先标乙已读清空页面以验岛露面）
        store.readUnread.markRead(host: .local, markers: ["c-b@200"])
        store.rebuildPanel()
        let callsBeforeOwner = runner.calls.count
        let cChat = chat("c-c", stamp: 300, reply: "主人要的做好了", bot: "丙", prompt: "帮我查一下")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", chats: [aChat], lastSaid: "上一轮旧话", lastSaidChatId: "c-a"),
            makeBot("乙", chats: [bChat], lastSaid: "活干完了", lastSaidChatId: "c-b"),
            makeBot("丙", chats: [cChat], lastSaid: "主人要的做好了", lastSaidChatId: "c-c"),
        ]))
        #expect(runner.calls.count == callsBeforeOwner, "主人发起的一轮不等也不读 agent read")
        #expect(posted.count == 2 && posted[1].title == "「丙」刚忙完")
        #expect(playedSounds.count == 2)
    }

    @Test("VPS 慢不拖本机；读取失败或 20 条全工具照常算未读且不重试；关面板关岛照常拦截且不重画")
    func vpsIsolationFailureFallbackNoRetryAndHeadlessPowerSaving() async {
        _ = NSApplication.shared
        let toolsOnly = readJSON(entries: Array(repeating: tool(), count: 20))
        let spokenJSON = readJSON(entries: [msg("user", "[SYSTEM NOTIFICATION] done"), msg("assistant", "本机汇报")])
        let silentJSON = readJSON(entries: [msg("user", "[SYSTEM NOTIFICATION] done"), msg("assistant", "NO_REPLY")])
        let runner = ControlledReadRunner(defaultData: spokenJSON)
        runner.setResult(forId: "vps-slow", .success(silentJSON))
        runner.setResult(forId: "loc-fast", .success(spokenJSON))
        runner.setResult(forId: "loc-fail", .failure(CLIError.timedOut(10)))
        runner.setResult(forId: "loc-tools", .success(toolsOnly))

        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 messageReader: FullMessageReader(runner: runner))
        // 面板关着 + 岛开关关着
        store.showNotchIsland = false
        var publishes = 0
        let bag = store.objectWillChange.sink { publishes += 1 }
        defer { bag.cancel() }

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        let vps = HostRef.remote("demo-vps")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("本机甲"), makeBot("本机乙"), makeBot("本机丙")]))
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [makeBot("远程甲", host: vps)]))

        // VPS 卡住时，本机 loc-fast 照常立刻通过并弹通知
        runner.hold(id: "vps-slow")
        let vpsChat = chat("vps-slow", stamp: 100, reply: "旧话", bot: "远程甲", host: vps, prompt: "[SYSTEM NOTIFICATION] done")
        let locFast = chat("loc-fast", stamp: 100, reply: "本机汇报", bot: "本机甲", prompt: "[SYSTEM NOTIFICATION] done")
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [makeBot("远程甲", host: vps, chats: [vpsChat])]))
        await runner.waitUntilCalled(id: "vps-slow")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [makeBot("本机甲", chats: [locFast]), makeBot("本机乙"), makeBot("本机丙")]))

        // 等本机完成（VPS 仍卡着）
        let end = Date().addingTimeInterval(2)
        while !posted.contains(where: { $0.subject == "本机甲" }) && Date() < end {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(posted.contains { $0.subject == "本机甲" }, "VPS 卡住不能拖住本机未读和通知")

        // 放行 VPS（静默）→ VPS 不弹通知
        runner.release(id: "vps-slow")
        await store.waitForSilentTurnIdle()
        #expect(!posted.contains { $0.subject == "远程甲" })

        // 超时（loc-fail）和 20 条全工具（loc-tools）均照常算未读，且再次刷新不再重试
        let failChat = chat("loc-fail", stamp: 200, reply: "超时兜底", bot: "本机乙", prompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        let toolChat = chat("loc-tools", stamp: 200, reply: "工具很多", bot: "本机丙", prompt: "──── From: STRUCTWORKER_2 (worker_done) ────")
        let snapFail = HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("本机甲", chats: [locFast]),
            makeBot("本机乙", chats: [failChat]),
            makeBot("本机丙", chats: [toolChat]),
        ])
        store.receive(snapFail)
        await store.waitForSilentTurnIdle()
        #expect(posted.contains { $0.subject == "本机乙" })
        #expect(posted.contains { $0.subject == "本机丙" })

        let callsAfterFirst = runner.calls.count
        store.receive(snapFail)
        await store.waitForSilentTurnIdle()
        #expect(runner.calls.count == callsAfterFirst, "失败或拿不准的同一 marker 不许重试轮询")
        #expect(publishes == 0, "面板关着时静默检测收口不向隐藏面板发 objectWillChange")
    }

    @Test("必查条 1：未读因静默规则消失时，岛上正在写回复保留草稿、标为已消失且绝不发给别人")
    func islandDraftPreservedWhenUnreadDisappearsBySilentRule() async {
        _ = NSApplication.shared
        let silentJSON = readJSON(entries: [msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"), msg("assistant", "NO_REPLY")])
        let runner = ControlledReadRunner(defaultData: silentJSON)
        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 messageReader: FullMessageReader(runner: runner))
        store.island.start(offscreen: true)
        let c = try! #require(store.island.controller)
        c.screenOverride = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                 safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680)
        var sent: [DispatchRequest] = []
        c.replyDispatch = { @MainActor req in sent.append(req); return .success(DispatchReceipt(chatId: "ok")) }

        // 先有一条主人发起的正常未读（甲）和另一条（乙），主人在岛上给甲写草稿
        let aOwner = chat("c-a", stamp: 100, reply: "甲的正常回复", bot: "甲", prompt: "主人问甲")
        let bOwner = chat("c-b", stamp: 100, reply: "乙的正常回复", bot: "乙", prompt: "主人问乙")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", chats: [aOwner]),
            makeBot("乙", chats: [bOwner]),
        ]))
        c.setExpanded(true)
        let pageA = try! #require(c.ui.unreadResolved.page)
        #expect(pageA.attention.botName == "甲")
        let targetA = IslandReplyTarget.forUnread(pageA)
        c.updateReplyDraft("给甲还没写完的草稿", for: targetA.draftKey)

        // 后台刷新：甲的新一轮是工人交活静默轮（c-a@200），被规则过滤消失，只剩乙
        let aSilent = chat("c-a", stamp: 200, reply: "甲的正常回复", bot: "甲", prompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            makeBot("甲", chats: [aSilent]),
            makeBot("乙", chats: [bOwner]),
        ]))
        await store.waitForSilentTurnIdle()

        #expect(store.island.model.state.unreadPages.map(\.attention.botName) == ["乙"])
        #expect(c.ui.unreadResolved.page?.attention.botName == "甲", "写草稿期间原卡片消失仍扣住不换成乙")
        #expect(c.ui.unreadResolved.orphaned, "原卡片应标为已消失")
        #expect(c.ui.drafts[targetA.draftKey] == "给甲还没写完的草稿", "草稿必须保留")
        #expect(sent.isEmpty, "绝不能自动发给别人")
    }
}
