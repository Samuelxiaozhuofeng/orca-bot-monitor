import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 智能过滤全链路测试：覆盖 3 个核心翻车点（判定中与过滤通知/计数、按 marker 只判一次含重启、失败/无钥匙不吞消息并报错误）及省电与钥匙安全。
@MainActor
@Suite("智能过滤（全链路）", .serialized)
struct SmartFilterFlowTests {
    private func makeDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        UserDefaults(suiteName: "test.smartfilter.\(tag)")!
    }

    private func chat(_ sid: String, stamp: Int64, reply: String, bot name: String = "甲",
                      host: HostRef = .local, title: String? = "Home", prompt: String? = nil) -> UnreadChat {
        UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)",
                   summary: Summary.oneLine(reply, max: 80),
                   updatedAt: Date().addingTimeInterval(-10),
                   jump: .botChat(bot: name, chatId: sid, host: host, botId: "id-\(name)"),
                   fullReply: reply, chatTitle: title, wakingPrompt: prompt)
    }

    private func bot(_ name: String, host: HostRef = .local, working: Bool = false,
                     chats: [UnreadChat] = [], lastSaid: String? = nil, lastSaidChatId: String? = nil) -> BotStatus {
        var b = BotStatus(name: name, host: host, isWorking: working,
                          workingTitles: working ? ["干活中"] : [],
                          workingSince: working ? Date().addingTimeInterval(-60) : nil,
                          lastActivity: Date().addingTimeInterval(-5),
                          lastSaid: lastSaid ?? chats.first?.fullReply,
                          hasUnread: !chats.isEmpty, unreadSummary: chats.first?.summary,
                          jump: chats.first?.jump ?? .botChat(bot: name, chatId: "", host: host, botId: "id-\(name)"),
                          unreadChats: chats)
        b.lastSaidChatId = lastSaidChatId ?? chats.first?.sessionId
        return b
    }

    /// 可控的假分类器：支持暂停（验证判定返回前的状态）、统计调用次数、按回复内容返回指定结果或抛错。
    final class FakeClassifier: SmartFilterClassifying, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(input: SmartFilterInput, apiKey: String)] = []
        private var handlers: [String: Result<SmartFilterVerdict, Error>] = [:]
        private var defaultResult: Result<SmartFilterVerdict, Error> = .success(
            SmartFilterVerdict(category: .needsInfo, confidence: 0.9, elapsed: 0.15)
        )
        private var holdNext = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        var callCount: Int { lock.withLock { calls.count } }

        func setResult(matching substring: String, _ result: Result<SmartFilterVerdict, Error>) {
            lock.withLock { handlers[substring] = result }
        }

        func setDefault(_ result: Result<SmartFilterVerdict, Error>) {
            lock.withLock { defaultResult = result }
        }

        func setHold(_ on: Bool) {
            lock.withLock { holdNext = on }
        }

        func releaseAll() {
            let list: [CheckedContinuation<Void, Never>] = lock.withLock {
                holdNext = false
                let w = waiters
                waiters.removeAll()
                return w
            }
            for c in list { c.resume() }
        }

        func classify(_ input: SmartFilterInput, apiKey: String) async throws -> SmartFilterVerdict {
            let shouldHold: Bool = lock.withLock {
                calls.append((input, apiKey))
                return holdNext
            }
            if shouldHold {
                await withCheckedContinuation { cont in
                    lock.withLock {
                        if holdNext {
                            waiters.append(cont)
                        } else {
                            cont.resume()
                        }
                    }
                }
            }
            let res: Result<SmartFilterVerdict, Error> = lock.withLock {
                for (sub, r) in handlers where input.replyText.contains(sub) {
                    return r
                }
                return defaultResult
            }
            return try res.get()
        }
    }

    @Test("翻车点 1：判定未返回前不弹通知不进卡片不计数字；判为过滤自动收起且进已过滤列表；判为推送只弹一次")
    func pendingHoldsThenFilterOrNotifyCleanly() async {
        _ = NSApplication.shared
        let defaults = makeDefaults()
        let secrets = MemorySecretStore()
        let fake = FakeClassifier()
        fake.setResult(matching: "派工人开工", .success(SmartFilterVerdict(category: .progressUpdate, confidence: 0.96, elapsed: 0.18)))
        fake.setResult(matching: "两个方案", .success(SmartFilterVerdict(category: .needsDecision, confidence: 0.98, elapsed: 0.19)))

        let store = MonitorStore(autoStart: false, defaults: defaults, smartClassifier: fake, secretStore: secrets)
        store.showMenuBarCounts = true
        store.setPanelVisible(true)
        #expect(store.smartFilter.saveKey("fake-gemini-key"))
        store.smartFilter.isEnabled = true

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        // 基线轮：甲、乙都空闲无未读
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲"), bot("乙")]))
        #expect(posted.isEmpty)

        // 第二轮：甲来了一条「开工通知」，先卡住接口模拟 0.2s 等待
        fake.setHold(true)
        let c1 = chat("c1", stamp: 100, reply: "我已经派工人开工，完成后汇报。", bot: "甲")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c1]), bot("乙")]))

        // 判定没回来前：不弹通知、面板不显示、菜单栏无红点无数字
        #expect(posted.isEmpty)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)

        // 放行判定：返回「开工或进度通知」→ 自动过滤
        fake.releaseAll()
        await store.waitForSmartFilterIdle()
        #expect(posted.isEmpty)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        #expect(store.panel.filtered.count == 1)
        #expect(store.panel.filtered[0].botName == "甲")
        #expect(store.panel.filtered[0].category == .progressUpdate)
        #expect(store.panel.filtered[0].jump == c1.jump)

        // 第三轮：乙来了一条「两个方案选哪个」，先卡住接口
        fake.setHold(true)
        let c2 = chat("c2", stamp: 200, reply: "两个方案你选哪个？A 或 B。", bot: "乙")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c1]), bot("乙", chats: [c2])]))
        #expect(posted.isEmpty)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)

        // 放行判定：返回「需要主人拍板」→ 卡片出现、菜单栏红点与数字为 1（不含被过滤的甲）、通知只弹一次
        fake.releaseAll()
        await store.waitForSmartFilterIdle()
        #expect(posted.count == 1)
        #expect(posted[0].kind == .unread)
        #expect(posted[0].title == "「乙」有新回复")
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].botName == "乙")
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(store.menuBar.text == "1 等你")

        // 第四轮重复刷新：不再补弹第二条通知，被过滤的甲也不计入数字
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c1]), bot("乙", chats: [c2])]))
        await store.waitForSmartFilterIdle()
        #expect(posted.count == 1)
        #expect(store.menuBar.text == "1 等你")
    }

    @Test("翻车点 2：同一 marker 多次刷新、在途刷新、VPS 轮询与重启后都只判一次")
    func eachMarkerClassifiedOnceAcrossPollsAndRestart() async {
        _ = NSApplication.shared
        let defaults = makeDefaults()
        let secrets = MemorySecretStore(initial: "fake-gemini-key")
        let fake1 = FakeClassifier()
        fake1.setResult(matching: "派工人", .success(SmartFilterVerdict(category: .progressUpdate, confidence: 0.94)))
        fake1.setResult(matching: "巡检正常", .success(SmartFilterVerdict(category: .internalOrFyi, confidence: 0.98)))

        let store1 = MonitorStore(autoStart: false, defaults: defaults, smartClassifier: fake1, secretStore: secrets)
        store1.smartFilter.isEnabled = true

        let localChat = chat("c1", stamp: 100, reply: "已派工人施工", bot: "本机助手")
        let vps = HostRef.remote("demo-vps")
        let vpsChat = chat("v1", stamp: 200, reply: "定时巡检正常", bot: "云端助手", host: vps)

        let localSnap = HostSnapshot(host: .local, reachable: true, bots: [bot("本机助手", chats: [localChat])])
        let vpsSnap = HostSnapshot(host: vps, reachable: true, bots: [bot("云端助手", host: vps, chats: [vpsChat])])

        // 在途期间又来一轮 2 秒刷新：不重发请求
        fake1.setHold(true)
        store1.receive(localSnap)
        store1.receive(localSnap)
        store1.receive(vpsSnap)
        store1.receive(vpsSnap)
        for _ in 0..<20 where fake1.callCount < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fake1.callCount == 2)

        fake1.releaseAll()
        await store1.waitForSmartFilterIdle()

        // 判定完成后再刷三轮：依然各只判过一次
        for _ in 0..<3 {
            store1.receive(localSnap)
            store1.receive(vpsSnap)
        }
        await store1.waitForSmartFilterIdle()
        #expect(fake1.callCount == 2)

        // 模拟重启应用（同一 defaults 和钥匙串，新的假分类器）
        let fake2 = FakeClassifier()
        let store2 = MonitorStore(autoStart: false, defaults: defaults, smartClassifier: fake2, secretStore: secrets)
        store2.showMenuBarCounts = true
        #expect(store2.smartFilter.isActive)

        // 重启后收到相同的本机与 VPS 未读：不重判，依然隐藏，且不重画隐藏面板
        var publishes = 0
        let bag = store2.objectWillChange.sink { publishes += 1 }
        defer { bag.cancel() }

        store2.receive(localSnap)
        store2.receive(vpsSnap)
        await store2.waitForSmartFilterIdle()
        #expect(fake2.callCount == 0)
        #expect(publishes == 0)
        #expect(store2.menuBar.icon == .orca)
        #expect(store2.menuBar.text.isEmpty)

        store2.setPanelVisible(true)
        #expect(store2.panel.attention.isEmpty)
        #expect(store2.panel.filtered.count == 2)

        // 同一对话来了新回复（stamp 变了）→ 触发一次新判定
        let localNew = chat("c1", stamp: 300, reply: "改好了，请验收。", bot: "本机助手")
        fake2.setDefault(.success(SmartFilterVerdict(category: .readyForReview, confidence: 0.99)))
        store2.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("本机助手", chats: [localNew])]))
        await store2.waitForSmartFilterIdle()
        #expect(fake2.callCount == 1)
        #expect(store2.panel.attention.count == 1)
    }

    @Test("翻车点 3：没填钥匙/开关关着保持原行为；接口失败或超时照常推送、记录错误且不重试")
    func disabledOrFailureNeverDropsMessagesAndShowsError() async {
        _ = NSApplication.shared
        let defaults = makeDefaults()
        let secrets = MemorySecretStore()
        let fake = FakeClassifier()
        let store = MonitorStore(autoStart: false, defaults: defaults, smartClassifier: fake, secretStore: secrets)
        store.showMenuBarCounts = true
        store.setPanelVisible(true)

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        // 1. 默认关 + 无钥匙：完全保持现有行为，不调接口
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")]))
        let c1 = chat("c1", stamp: 100, reply: "我已派工人开工", bot: "甲")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c1])]))
        #expect(fake.callCount == 0)
        #expect(store.panel.attention.count == 1)
        #expect(posted.count == 1)
        #expect(store.menuBar.text == "1 等你")

        // 2. 填好钥匙并开启智能过滤，但接口超时：照常推送、不吞消息、展示错误原文与时间、且不重试
        #expect(store.smartFilter.saveKey("secret-never-in-defaults"))
        // 确认钥匙明文没有写进 UserDefaults
        for (_, val) in defaults.dictionaryRepresentation() {
            #expect(!String(describing: val).contains("secret-never-in-defaults"))
        }
        // 先清空旧未读再开启开关，聚焦测试新未读 c2 超时后的行为
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")]))
        fake.setDefault(.failure(SmartFilterError.timedOut))
        store.smartFilter.isEnabled = true

        let c2 = chat("c2", stamp: 200, reply: "刚完成整理", bot: "甲")
        let snap2 = HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c2])])
        store.receive(snap2)
        await store.waitForSmartFilterIdle()

        #expect(fake.callCount == 1)
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.attention[0].unreadMarkers == ["c2@200"])
        #expect(store.menuBar.text == "1 等你")
        #expect(posted.count == 2)
        #expect(posted[1].title == "「甲」有新回复")
        #expect(store.smartFilter.lastError?.message == SmartFilterError.timedOut.localizedDescription)

        // 再次刷新同一 marker：不重试接口，也不重复弹通知
        store.receive(snap2)
        await store.waitForSmartFilterIdle()
        #expect(fake.callCount == 1)
        #expect(posted.count == 2)
    }

    @Test("等你拍板不受智能过滤影响；低置信度的可过滤类别仍照常推送")
    func needsYouUntouchedAndLowConfidenceNotifies() async {
        _ = NSApplication.shared
        let fake = FakeClassifier()
        // 置信度 0.55 < 0.7 → 拿不准就推送
        fake.setDefault(.success(SmartFilterVerdict(category: .progressUpdate, confidence: 0.55)))

        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 smartClassifier: fake, secretStore: MemorySecretStore(initial: "k"))
        store.smartFilter.isEnabled = true
        store.setPanelVisible(true)

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")]))

        let item = NeedsYouItem(uid: "u1", questionKey: "q1", botName: "甲", host: .local,
                                title: "确认发布？", summary: "等你拍板", updatedAt: Date(),
                                jump: .appOnly, chatId: "chat-u1")
        let uncertain = chat("c9", stamp: 900, reply: "先这样处理了一下，你看行不行", bot: "乙")
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲"), bot("乙", chats: [uncertain])],
                                   needsYou: [item]))
        // 等你拍板立刻显示并立刻弹通知（不等待智能过滤）
        #expect(store.panel.attention.contains { $0.kind == .needsYou })
        #expect(posted.contains { $0.kind == .needsYou })

        await store.waitForSmartFilterIdle()
        // 乙的低置信度回复也照常推送并显示
        #expect(store.panel.attention.count == 2)
        #expect(posted.contains { $0.kind == .unread && $0.subject == "乙" })
        #expect(store.panel.filtered.isEmpty)
    }

    @Test("复审回归 2：判为过滤时同步记入已读；之后关掉开关或清除钥匙，已收起的进度消息不再亮红点、不回未读卡")
    func filteredUnreadStaysReadAfterDisablingOrClearingKey() async {
        _ = NSApplication.shared
        let defaults = makeDefaults()
        let secrets = MemorySecretStore(initial: "fake-gemini-key")
        let fake = FakeClassifier()
        fake.setDefault(.success(SmartFilterVerdict(category: .progressUpdate, confidence: 0.96)))

        let store = MonitorStore(autoStart: false, defaults: defaults, smartClassifier: fake, secretStore: secrets)
        store.showMenuBarCounts = true
        store.setPanelVisible(true)
        store.smartFilter.isEnabled = true

        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")]))

        let c1 = chat("c1", stamp: 100, reply: "我已经派了两个工人去施工，完成后汇报。", bot: "甲")
        let snap1 = HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c1])])
        store.receive(snap1)
        await store.waitForSmartFilterIdle()
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        #expect(posted.isEmpty)

        // 1. 关掉智能过滤开关：已自动收起的 c1@100 依然是已读，不亮红点、不进未读卡、不弹通知
        store.smartFilter.isEnabled = false
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        store.receive(snap1)
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(posted.isEmpty)

        // 2. 重开后清除钥匙：依然保持已读，不亮红点、不进未读卡
        store.smartFilter.isEnabled = true
        #expect(store.smartFilter.clearKey())
        #expect(store.panel.attention.isEmpty)
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)

        // 3. 同一对话来了新回复（stamp 变成 200）：照常出现并通知
        let c2 = chat("c1", stamp: 200, reply: "改好了，请验收。", bot: "甲")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", chats: [c2])]))
        #expect(store.panel.attention.count == 1)
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(store.menuBar.text == "1 等你")
        #expect(posted.count == 1)
    }
}
