import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 提示音全链路守卫：
/// 1. 翻车点 1：绝不与系统通知叠响两次，一轮同类多件只响一声；通知关掉时提示音仍照常响。
/// 2. 翻车点 2：与通知共用变化判定（首轮基线、同变化去重、失联恢复、关「扫描 VPS」均不误响）。
/// 3. 翻车点 3：测试与 `--debug-state=` / `--debug-shot=` 绝不接入真实系统播放器；不破坏省电不重画红线。
@MainActor
@Suite("提示音（全链路）", .serialized)
struct AlertSoundFlowTests {
    private func makeDefaults(_ tag: String = UUID().uuidString) -> UserDefaults {
        UserDefaults(suiteName: "test.alertsounds.\(tag)")!
    }

    private func makeStore(defaults: UserDefaults? = nil, frontmost: @escaping () -> Bool = { false }) -> (MonitorStore, () -> [AlertSound]) {
        let store = MonitorStore(autoStart: false, defaults: defaults ?? makeDefaults())
        var played: [AlertSound] = []
        store.alertSounds.player = { played.append($0) }
        store.alertSounds.isOrcaFrontmost = frontmost
        return (store, { played })
    }

    private func bot(_ name: String, host: HostRef = .local, working: Bool = false,
                     workers: [WorkerStatus] = [], unread: Bool = false, marker: String = "c1@1") -> BotStatus {
        let chats = unread ? [UnreadChat(sessionId: "c1", marker: marker, summary: "有新回复",
                                         updatedAt: Date(), jump: .appOnly)] : []
        return BotStatus(name: name, host: host, isWorking: working,
                         workingTitles: working ? ["干活中"] : [],
                         workingSince: working ? Date().addingTimeInterval(-30) : nil,
                         lastActivity: Date(), lastSaid: "做完了", hasUnread: unread,
                         unreadSummary: unread ? "有新回复" : nil, workers: workers, unreadChats: chats)
    }

    private func worker(_ id: String, bot: String, working: Bool) -> WorkerStatus {
        WorkerStatus(sessionId: id, botName: bot, host: .local, role: "施工工人", title: "任务",
                     isWorking: working, stateSince: Date(), lastSaid: "干完了", jump: .appOnly)
    }

    private func needs(_ uid: String, bot: String, host: HostRef = .local, q: String = "q1") -> NeedsYouItem {
        NeedsYouItem(uid: uid, questionKey: q, botName: bot, host: host, title: "决定 \(uid)",
                     summary: "请拍板", updatedAt: nil, jump: .appOnly, chatId: "chat-\(uid)")
    }

    // MARK: 翻车点 1：不叠响两次、一轮同类只响一次、通知开关独立

    @Test("翻车点 1：提示音开着时两类通知本身静音不叠响；新未读不响自定义音且保留通知原声；一轮多件只响一声")
    func noDoubleSoundAndSingleSoundPerRound() throws {
        let (store, played) = makeStore()
        var posted: [(event: MonitorEvent, withSound: Bool)] = []
        store.notifier.onPostWithSound = { e, withSound in
            posted.append((e, withSound))
        }

        // 基线：甲、乙、丙都在干活，丁空闲
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            bot("甲", working: true, workers: [worker("w1", bot: "甲", working: true)]),
            bot("乙", working: true),
            bot("丙"),
        ]))
        #expect(played().isEmpty)
        #expect(posted.isEmpty)

        // 同一轮里：甲、乙与甲的工人同时忙完 → 3 条通知全部静音，提示音只响 1 声「忙完」
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            bot("甲", working: false, workers: [worker("w1", bot: "甲", working: false)]),
            bot("乙", working: false),
            bot("丙"),
        ]))
        #expect(played() == [.defaultFinished])
        #expect(posted.count == 3)
        #expect(posted.allSatisfy { !$0.withSound })

        // 直接核对真实 UNMutableNotificationContent.sound 确实为 nil / .default
        let sampleDone = try #require(posted.first(where: { $0.event.kind == .botFinished })?.event)
        #expect(store.notifier.makeContent(for: sampleDone, withSound: false).sound == nil)
        #expect(store.notifier.makeContent(for: sampleDone, withSound: true).sound == .default)

        // 同一轮里出现 2 条等你拍板 → 2 条通知全部静音，提示音只响 1 声「等你拍板」
        posted.removeAll()
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲"), bot("乙"), bot("丙")],
                                   needsYou: [needs("n1", bot: "甲", q: "q1"), needs("n2", bot: "乙", q: "q2")]))
        #expect(played() == [.defaultFinished, .defaultNeedsYou])
        #expect(posted.count == 2)
        #expect(posted.allSatisfy { $0.event.kind == .needsYou && !$0.withSound })

        // 出现新未读 → 不响自定义提示音，系统通知保留声音
        posted.removeAll()
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲"), bot("乙"), bot("丙", unread: true, marker: "c9@1")],
                                   needsYou: [needs("n1", bot: "甲", q: "q1"), needs("n2", bot: "乙", q: "q2")]))
        #expect(played() == [.defaultFinished, .defaultNeedsYou])
        #expect(posted.count == 1)
        #expect(posted[0].event.kind == .unread && posted[0].withSound == true)
    }

    @Test("通知总开关关掉时提示音仍正常工作；提示音总开关关掉时系统通知恢复带声")
    func independentFromNotificationToggle() {
        let (store, played) = makeStore()
        var posted: [(kind: MonitorEvent.Kind, withSound: Bool)] = []
        store.notifier.onPostWithSound = { e, withSound in posted.append((e.kind, withSound)) }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: true), bot("乙", working: true)]))

        // 关掉系统通知，提示音保持开 → 不发通知，但提示音照响
        store.notificationsOn = false
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: false), bot("乙", working: true)]))
        #expect(posted.isEmpty)
        #expect(played() == [.defaultFinished])

        // 开回通知、关掉提示音 → 不响自定义提示音，系统通知恢复带声音
        store.notificationsOn = true
        store.alertSounds.isEnabled = false
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: false), bot("乙", working: false)]))
        #expect(played() == [.defaultFinished])
        #expect(posted.count == 1)
        #expect(posted[0].kind == .botFinished && posted[0].withSound == true)
    }

    // MARK: 翻车点 2：首轮基线 / 失联恢复 / 关 VPS / Orca 前台均不误响

    @Test("翻车点 2：首轮基线、失联恢复、关掉「扫描 VPS」后均不误响")
    func baselineReconnectAndVpsToggleNoFalseSound() {
        let (store, played) = makeStore()
        let vps = HostRef.remote("demo-vps")

        // 1. 本机与 VPS 第一轮只建基线（即使已有忙、拍板）→ 0 声
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: true)],
                                   needsYou: [needs("l1", bot: "甲")]))
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: true)]))
        #expect(played().isEmpty)

        // 2. VPS 失联后恢复且状态全变（忙完 + 新拍板）→ 重建基线，0 声
        store.receive(.unreachable(vps, elapsed: 1.0, error: "断网"))
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: false)],
                                   needsYou: [needs("v1", bot: "云端", host: vps, q: "qv1")]))
        #expect(played().isEmpty)

        // 3. 恢复后的真实新变化照常响 1 声
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: false)],
                                   needsYou: [needs("v1", bot: "云端", host: vps, q: "qv1"),
                                              needs("v2", bot: "云端", host: vps, q: "qv2")]))
        #expect(played() == [.defaultNeedsYou])

        // 4. 关掉「扫描 VPS」：晚到的远程变化完全忽略，0 声
        store.scanVPS = false
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: false)],
                                   needsYou: [needs("v3", bot: "云端", host: vps, q: "qv3")]))
        #expect(played() == [.defaultNeedsYou])

        // 5. 重新打开「扫描 VPS」：第一轮只重建基线不误响，之后的新变化才响
        store.scanVPS = true
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: true)]))
        #expect(played() == [.defaultNeedsYou])
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [bot("云端", host: vps, working: false)]))
        #expect(played() == [.defaultNeedsYou, .defaultFinished])
    }

    @Test("Orca 在最前台时不响提示音，且这两类通知同样静音")
    func silentWhenOrcaFrontmost() {
        var orcaFront = true
        let (store, played) = makeStore(frontmost: { orcaFront })
        var posted: [(kind: MonitorEvent.Kind, withSound: Bool)] = []
        store.notifier.onPostWithSound = { e, withSound in posted.append((e.kind, withSound)) }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: true), bot("乙", working: true)]))

        // Orca 在前台：甲忙完 → 不响提示音，通知也静音
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: false), bot("乙", working: true)]))
        #expect(played().isEmpty)
        #expect(posted.count == 1 && !posted[0].withSound)

        // 切走 Orca：乙忙完 → 正常响一声
        orcaFront = false
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: false), bot("乙", working: false)]))
        #expect(played() == [.defaultFinished])
    }

    // MARK: 齿轮设置持久化与选音效试听

    @Test("齿轮切换音效立刻试听（选「无」不试听），且开关和选择在重启后记住")
    func settingsPersistAndPreviewOnSelect() {
        let suite = "test.alertsounds.persist.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = AlertSoundController(defaults: defaults, useSystemPlayer: false)
        var previewed: [AlertSound] = []
        controller.player = { previewed.append($0) }

        #expect(controller.isEnabled == true)
        #expect(controller.finished == .defaultFinished)
        #expect(controller.needsYou == .defaultNeedsYou)

        controller.selectFinished(.tink)
        controller.selectFinished(.none)
        controller.selectNeedsYou(.hero)
        #expect(previewed == [.tink, .hero])

        controller.isEnabled = false

        // 模拟重启：同 defaults 恢复全部选择
        let restored = AlertSoundController(defaults: defaults, useSystemPlayer: false)
        #expect(restored.isEnabled == false)
        #expect(restored.finished == .none)
        #expect(restored.needsYou == .hero)
    }

    // MARK: 翻车点 3：测试和调试参数绝不真响，且不破坏省电红线

    @Test("翻车点 3：测试与 --debug-state= / --debug-shot= 不接入系统播放器；面板关着时播提示音不触发面板重画")
    func silentInTestsDebugAndZeroIdleRedraws() {
        #expect(!AlertSoundController.shouldUseSystemPlayer(autoStart: false, arguments: ["app"]))
        #expect(!AlertSoundController.shouldUseSystemPlayer(autoStart: true, arguments: ["app", "--debug-state=demo"]))
        #expect(!AlertSoundController.shouldUseSystemPlayer(autoStart: true, arguments: ["app", "--debug-shot=/tmp/a.png"]))
        #expect(AlertSoundController.shouldUseSystemPlayer(autoStart: true, arguments: ["app"]))

        let (store, played) = makeStore()
        #expect(!store.alertSounds.usesSystemPlayer)
        #expect(!store.isPanelVisible)

        var storePublishes = 0
        let bag = store.objectWillChange.sink { storePublishes += 1 }
        defer { bag.cancel() }

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: true)]))
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: false)]))
        #expect(played() == [.defaultFinished])
        #expect(storePublishes == 0)
    }

    // MARK: 返修回归：智能过滤放行与关闭开关释放被按住的忙完事件

    private final class HoldableClassifier: SmartFilterClassifying, @unchecked Sendable {
        private let lock = NSLock()
        private var hold = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var verdict = SmartFilterVerdict(category: .needsDecision, confidence: 0.95, elapsed: 0.1)

        func setHold(_ on: Bool) { lock.withLock { hold = on } }

        func releaseAll() {
            let list: [CheckedContinuation<Void, Never>] = lock.withLock {
                hold = false
                let w = waiters
                waiters.removeAll()
                return w
            }
            for c in list { c.resume() }
        }

        func classify(_ input: SmartFilterInput, apiKey: String) async throws -> SmartFilterVerdict {
            let shouldHold = lock.withLock { hold }
            if shouldHold {
                await withCheckedContinuation { cont in
                    lock.withLock {
                        if hold { waiters.append(cont) } else { cont.resume() }
                    }
                }
            }
            return lock.withLock { verdict }
        }
    }

    @Test("返修回归：智能过滤判定放行与关闭开关释放被按住的忙完事件，各自响一声提示音且只响一声")
    func smartFilterReleaseAndDisablePlayAlertSoundOnce() async {
        let classifier = HoldableClassifier()
        let secrets = MemorySecretStore()
        let store = MonitorStore(autoStart: false, defaults: makeDefaults(),
                                 smartClassifier: classifier, secretStore: secrets)
        var played: [AlertSound] = []
        var posted: [(kind: MonitorEvent.Kind, withSound: Bool)] = []
        store.alertSounds.player = { played.append($0) }
        store.alertSounds.isOrcaFrontmost = { false }
        store.notifier.onPostWithSound = { e, withSound in posted.append((e.kind, withSound)) }

        #expect(store.smartFilter.saveKey("test-only-key"))
        store.smartFilter.isEnabled = true

        func doneWithUnread(_ name: String, sid: String, marker: String) -> BotStatus {
            let chat = UnreadChat(sessionId: sid, marker: marker, summary: "有方案等你拍板",
                                  updatedAt: Date(), jump: .appOnly, fullReply: "有两个方案请你确认。")
            var b = BotStatus(name: name, host: .local, isWorking: false, lastActivity: Date(),
                              lastSaid: chat.fullReply, hasUnread: true, unreadSummary: chat.summary,
                              unreadChats: [chat])
            b.lastSaidChatId = sid
            return b
        }

        // 基线：甲、乙都在干活
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            bot("甲", working: true),
            bot("乙", working: true),
        ]))
        #expect(played.isEmpty)

        // 场景 1：甲忙完并带未读 → 先被智能过滤按住（0 声），判定放行后经 reapplyAfterSmartFilter 响 1 声忙完
        classifier.setHold(true)
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            doneWithUnread("甲", sid: "chat-a", marker: "chat-a@1"),
            bot("乙", working: true),
        ]))
        #expect(played.isEmpty)
        #expect(posted.isEmpty)

        classifier.releaseAll()
        await store.waitForSmartFilterIdle()
        #expect(played == [.defaultFinished])
        #expect(posted.count == 1)
        #expect(posted[0].kind == .botFinished && !posted[0].withSound)

        // 场景 2：乙忙完并带未读被按住期间，主人直接关掉智能过滤开关 → 经 handleSmartFilterStateChange 释放并响 1 声忙完
        posted.removeAll()
        classifier.setHold(true)
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [
            doneWithUnread("甲", sid: "chat-a", marker: "chat-a@1"),
            doneWithUnread("乙", sid: "chat-b", marker: "chat-b@1"),
        ]))
        #expect(played == [.defaultFinished])
        #expect(posted.isEmpty)

        store.smartFilter.isEnabled = false
        classifier.releaseAll()
        #expect(played == [.defaultFinished, .defaultFinished])
        #expect(posted.count == 1)
        #expect(posted[0].kind == .botFinished && !posted[0].withSound)
    }
}
