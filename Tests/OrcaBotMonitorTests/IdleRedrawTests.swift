import Foundation
import AppKit
import SwiftUI
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 面板关着时不重画、菜单栏有变才画、快速派活与通知不受影响、稍后提醒按需查通知中心。
@MainActor
@Suite("省电：关面板不重画与按需发布", .serialized)
struct IdleRedrawTests {
    private func makeStore() -> MonitorStore {
        MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: "test.idle.\(UUID())")!)
    }

    private let recentAt = Date().addingTimeInterval(-60)

    private func bot(_ name: String, host: HostRef = .local, working: Bool = false,
                     workingChatIds: Set<String> = [], lastSaid: String? = nil,
                     hasUnread: Bool = false) -> BotStatus {
        var b = BotStatus(name: name, host: host, isWorking: working,
                          workingTitles: working ? ["干活中"] : [],
                          workingSince: working ? recentAt : nil,
                          lastActivity: recentAt,
                          lastSaid: lastSaid, hasUnread: hasUnread)
        b.workingChatIds = workingChatIds
        b.homeWorktreeId = host.isRemote ? nil : "folder:\(name)"
        return b
    }

    private func needsYou(_ uid: String, bot: String = "甲", host: HostRef = .local, q: String = "q1") -> NeedsYouItem {
        NeedsYouItem(uid: uid, questionKey: q, botName: bot, host: host, title: "决定 \(uid)",
                     summary: "请拍板", updatedAt: nil, jump: .appOnly, chatId: "chat-\(uid)")
    }

    // MARK: 翻车点 1：面板关着期间状态变了，点开第一眼就是新状态；面板开着时实时刷新、无变化不重发布

    @Test("面板关着时后台刷新不推给面板视图；点开瞬间就是最新状态；开着时内容没变不重发布、真变了立刻刷新")
    func panelSilentWhenClosedAndFreshOnOpen() {
        _ = NSApplication.shared
        let store = makeStore()
        #expect(!store.isPanelVisible)

        var storePublishes = 0
        let bag = store.objectWillChange.sink { storePublishes += 1 }
        defer { bag.cancel() }

        // 面板关着：经历刷新转圈、数据到达、更新时间变化，都不该推送给隐藏的面板视图。
        store.busy.local = true
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: true), bot("乙", lastSaid: "第一句")],
                                   needsYou: [needsYou("i1")], elapsed: 0.4))
        store.lastRefresh = Date(timeIntervalSince1970: 1_700_000_100)
        store.busy.local = false
        #expect(storePublishes == 0)
        #expect(store.panel.working.isEmpty) // 还没推给面板

        // 点开面板：立刻用最新数据渲染（不是旧的、不是空的）。
        store.setPanelVisible(true)
        #expect(storePublishes == 1)
        #expect(store.hasLoadedOnce)
        #expect(store.panel.working.map(\.name) == ["甲"])
        #expect(store.panel.attention.count == 1)
        #expect(store.panel.recent.map(\.name) == ["乙"])

        // 面板开着：收到一模一样的数据（仅 elapsed 不同），PanelModel 相等 → 不重新发布。
        storePublishes = 0
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: true), bot("乙", lastSaid: "第一句")],
                                   needsYou: [needsYou("i1")], elapsed: 0.9))
        #expect(storePublishes == 0)

        // 面板开着：数据真的变了（甲忙完、乙开始干活）→ 立刻实时刷新。
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: false, lastSaid: "干完了"), bot("乙", working: true)],
                                   needsYou: [], elapsed: 0.5))
        #expect(storePublishes == 1)
        #expect(store.panel.working.map(\.name) == ["乙"])
        #expect(store.panel.attention.isEmpty)

        // 关掉面板后：只发一次停动画/停计时，之后后台再怎么刷新都不发。
        storePublishes = 0
        store.setPanelVisible(false)
        #expect(storePublishes == 1)
        store.busy.local = true
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲", working: true)], elapsed: 0.3))
        store.lastRefresh = Date(timeIntervalSince1970: 1_700_000_200)
        store.busy.local = false
        #expect(storePublishes == 1)
    }

    // MARK: 翻车点 2：菜单栏圆点 / 数字 / 三角真变时才发布，没变时不重画

    @Test("菜单栏独立状态：绿→红→三角→开数字都立刻更新，结果没变时不发布")
    func menuBarOnlyPublishesOnRealChange() {
        _ = NSApplication.shared
        let store = makeStore()
        var menuPublishes = 0
        let bag = store.menuBarModel.objectWillChange.sink { menuPublishes += 1 }
        defer { bag.cancel() }

        // 1. 首次读到 1 个在忙：虎鲸 → 绿点（发布 1 次）。
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: true), bot("乙", lastSaid: "旧话")], elapsed: 0.3))
        #expect(menuPublishes == 1)
        #expect(store.menuBar.icon == .orcaBusy)
        #expect(store.menuBar.text.isEmpty)

        // 2. 再次刷新：仍是 1 个在忙（就算空闲 bot 的话变了、耗时变了、刷新转圈开关）→ 不发布！
        store.busy.local = true
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: true), bot("乙", lastSaid: "新话")], elapsed: 0.8))
        store.lastRefresh = Date()
        store.busy.local = false
        #expect(menuPublishes == 1)

        // 3. 出现等你拍板：绿点 → 红点（发布 +1）。
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲", working: true)],
                                   needsYou: [needsYou("i1")], elapsed: 0.4))
        #expect(menuPublishes == 2)
        #expect(store.menuBar.icon == .orcaWaiting)

        // 4. 打开「菜单栏显示数字」：文字出现（发布 +1）。
        store.showMenuBarCounts = true
        #expect(menuPublishes == 3)
        #expect(store.menuBar.text == "1 忙 · 1 等你")

        // 5. 本机连不上：换成提醒三角并清空数字（发布 +1）。
        store.receive(.unreachable(.local, elapsed: 1.0, error: "连不上"))
        #expect(menuPublishes == 4)
        #expect(store.menuBar.icon == .warning)
        #expect(store.menuBar.text.isEmpty)

        // 6. 持续连不上：不重复发布。
        store.receive(.unreachable(.local, elapsed: 1.2, error: "还是连不上"))
        #expect(menuPublishes == 4)
    }

    // MARK: 翻车点 3：快速派活开着时（面板关着）数据照常更新；系统通知照常弹

    @Test("面板关着但快速派活开着：bot 状态原地更新且不打乱输入与选中；系统通知照常弹出")
    func quickDispatchAndNotificationsWorkWhilePanelClosed() {
        _ = NSApplication.shared
        let store = makeStore()
        var posted: [MonitorEvent] = []
        store.notifier.onPost = { posted.append($0) }

        // 先建立基线（第一轮只记基线，不弹通知）。
        let initialBots = [bot("甲"), bot("乙")]
        store.receive(HostSnapshot(host: .local, reachable: true, bots: initialBots, elapsed: 0.3))
        #expect(posted.isEmpty)

        // 模拟快速派活小窗开着（面板仍然关着），用户选了「乙」、写了半句话、展开了对话列表。
        store.quick.testShown = true
        store.quick.model.load(store.allBots)
        store.quick.model.select(1)
        store.quick.model.text = "帮我看下日志"
        store.quick.model.toggleMenu(.destination)
        #expect(store.quick.model.current?.name == "乙")

        var storePublishes = 0
        var quickPublishes = 0
        let sBag = store.objectWillChange.sink { storePublishes += 1 }
        let qBag = store.quick.model.objectWillChange.sink { quickPublishes += 1 }
        defer { sBag.cancel(); qBag.cancel() }

        // 后台刷新：「乙」开始忙且主对话在忙，「甲」冒出新等你拍板，同时 VPS 上线了「云端助手」。
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲"), bot("乙", working: true, workingChatIds: ["home-b"])],
                                   needsYou: [needsYou("i-new", bot: "甲")], elapsed: 0.4))
        store.receive(HostSnapshot(host: .remote("demo-vps"), reachable: true,
                                   bots: [bot("云端助手", host: .remote("demo-vps"))], elapsed: 1.1))

        // 隐藏面板零发布；快速派活拿到了最新状态且保住用户输入、选中和列表展开；系统通知照常弹。
        #expect(storePublishes == 0)
        #expect(quickPublishes > 0)
        #expect(store.quick.model.bots.map(\.name) == ["甲", "乙", "云端助手"])
        #expect(store.quick.model.current?.name == "乙")
        #expect(store.quick.model.current?.isWorking == true)
        #expect(store.quick.model.current?.workingChatIds == ["home-b"])
        #expect(store.quick.model.text == "帮我看下日志")
        #expect(store.quick.model.menu == .destination)
        #expect(posted.count == 1)
        #expect(posted.first?.title.contains("甲") == true)

        // 再次收到一模一样的数据：快速派活也不多余发布。
        let before = quickPublishes
        store.receive(HostSnapshot(host: .local, reachable: true,
                                   bots: [bot("甲"), bot("乙", working: true, workingChatIds: ["home-b"])],
                                   needsYou: [needsYou("i-new", bot: "甲")], elapsed: 0.5))
        #expect(quickPublishes == before)
    }

    // MARK: 要求 3：dropStaleReminders 只在有稍后提醒且事项集合变化时才查通知中心

    @Test("没有稍后提醒时不查通知中心；有提醒时只在事项集合变了才查，清完后立刻停查")
    func dropStaleRemindersOnlyQueriesWhenNeeded() {
        _ = NSApplication.shared
        let store = makeStore()
        var queryCount = 0
        var removedIds: [[String]] = []
        var fakePending: [(id: String, bot: String, keys: [String])] = []

        store.notifier.pendingLoader = { done in
            queryCount += 1
            done(fakePending)
        }
        store.notifier.pendingRemover = { ids in
            removedIds.append(ids)
            let drop = Set(ids)
            fakePending.removeAll { drop.contains($0.id) }
        }

        let itemA = needsYou("a1", bot: "甲", q: "qa")

        // 1. 手里没有「稍后提醒」：哪怕事项出现、消失，都不查通知中心。
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")], needsYou: [itemA]))
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")], needsYou: []))
        #expect(queryCount == 0)

        // 2. 用户点了 itemA 的「30 分钟后再提醒」：记入稍后提醒。
        fakePending = [(id: "rem-a1", bot: "甲", keys: [itemA.answerKey(0)])]
        store.reminderGate.recordSnooze()

        // 第一次收到含 itemA 的结果：查一次，itemA 还在，保留提醒。
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")], needsYou: [itemA]))
        #expect(queryCount == 1)
        #expect(removedIds.isEmpty)

        // 接下来连续三轮事项集合完全没变：不再查通知中心！
        for _ in 0..<3 {
            store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")], needsYou: [itemA]))
        }
        #expect(queryCount == 1)

        // 3. itemA 不在等你拍板里了（事项集合变了）：查一次并撤掉过期提醒。
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("甲")], needsYou: []))
        #expect(queryCount == 2)
        #expect(removedIds == [["rem-a1"]])
        #expect(!store.reminderGate.hasReminders)

        // 4. 剩余提醒已清零：之后再有新事项出现或消失，都不再查通知中心。
        let itemB = needsYou("b1", bot: "乙", q: "qb")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("乙")], needsYou: [itemB]))
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("乙")], needsYou: []))
        #expect(queryCount == 2)
    }

    @Test("核对在途时用户新点了稍后提醒：旧回调返回空不能把新提醒盖掉")
    func reminderGateProtectsInFlightSnooze() {
        var gate = ReminderCheckGate(hasReminders: true)
        let snap = ReminderCheckGate.Snapshot(openKeys: ["local|a|q|0"], loadedHosts: ["local"], staleBots: [])
        let token = gate.beginCheck(for: snap)
        #expect(token != nil)

        // 查通知中心的回调还没回来，用户又点了新的稍后提醒。
        gate.recordSnooze()
        // 旧回调返回 0 条：版本不匹配，不能把 hasReminders 清成 false。
        gate.finishCheck(remainingItemReminders: 0, token: token!)
        #expect(gate.hasReminders)
        #expect(gate.beginCheck(for: snap) != nil)
    }

    // MARK: 审查返修 1：快速派活选了 VPS 机器人并打字，新数据里它消失了，回车仍发给原机器人（绝不悄悄切给别人）

    @Test("快速派活开着时选中 VPS 机器人并打字，新数据里它不见了：保留选中不切换，回车仍发给原机器人")
    func refreshBotsDoesNotHijackSelectedMissingBot() async {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.missing.\(UUID())")!)
        let localA = bot("本地助手", host: .local)
        let vpsBot = bot("云端助手", host: .remote("demo-vps"))
        m.load([localA, vpsBot])
        m.select(1)
        #expect(m.current?.id == vpsBot.id)
        m.text = "帮我重启备份服务"

        // VPS 临时失联或这一轮没返回远程数据：新列表里只剩本地机器人。
        m.refreshBots([localA])

        #expect(m.current?.id == vpsBot.id)
        #expect(m.text == "帮我重启备份服务")

        var sentTo: [BotStatus] = []
        let ok = await m.send { req in
            sentTo.append(req.bot)
            return .success(DispatchReceipt(chatId: "vps-chat-1"))
        }
        #expect(ok)
        #expect(sentTo.map(\.id) == [vpsBot.id])
    }

    // MARK: 审查返修 2：面板关掉再重开，展开的拍板卡片和写了一半的回复草稿不丢失

    @Test("展开卡片写一半回复 → 关面板 → 重开：展开状态和草稿都还在")
    func panelCloseAndReopenPreservesDraftAndExpansion() throws {
        _ = NSApplication.shared
        let store = makeStore()
        let item = NeedsYouItem(uid: "draft-1", questionKey: "q1", botName: "媒体助手", host: .local,
                                title: "录音保留多久？", summary: "需要你拍板", updatedAt: nil,
                                jump: .appOnly, chatId: "chat-1", fullText: "录音要留几天？",
                                decisions: [Decision(prompt: "留几天？", options: [.init(label: "7 天", recommended: true)])])
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("媒体助手")], needsYou: [item]))
        store.setPanelVisible(true)

        let host = NSHostingController(rootView: PanelView(store: store, initialExpanded: ["item|\(item.id)"]))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: PanelSize.width, height: 600))
        func pump(_ rounds: Int = 6) {
            for _ in 0..<rounds {
                host.view.setFrameSize(NSSize(width: PanelSize.width, height: 600))
                host.view.layoutSubtreeIfNeeded()
                if let rep = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                    host.view.cacheDisplay(in: host.view.bounds, to: rep)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
        }
        pump()

        // 在展开的输入框里写一半回复。
        let field = try #require(Self.findView(NSTextField.self, in: host.view) { $0.isEditable }, "展开后应出现回复输入框")
        field.stringValue = "先留 14 天再说"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        pump()
        #expect(field.stringValue == "先留 14 天再说")

        // 关面板，再重开面板。
        store.setPanelVisible(false)
        pump()
        store.setPanelVisible(true)
        pump()

        // 重开后卡片仍是展开状态（能找到可编辑输入框），且草稿内容完整保留。
        let fieldAfter = try #require(Self.findView(NSTextField.self, in: host.view) { $0.isEditable }, "重开面板后卡片应仍保持展开")
        #expect(fieldAfter.stringValue == "先留 14 天再说")
    }

    // MARK: A + B 协同：关掉「扫描 VPS」后，菜单栏和面板都不再显示 VPS

    @Test("关掉「扫描 VPS」后，菜单栏状态和面板立即移除 VPS 条目，晚到的远程结果也被忽略")
    func turningOffScanVPSClearsMenuBarAndPanel() {
        let store = makeStore()
        store.showMenuBarCounts = true
        let vps = HostRef.remote("demo-vps")
        let vpsBot = bot("云端助手", host: vps, working: true)
        let vpsItem = needsYou("vps-1", bot: "云端助手", host: vps)

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [bot("本机助手")], elapsed: 0.3))
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [vpsBot], needsYou: [vpsItem], elapsed: 1.2))

        // 面板关着时：菜单栏已经显示 VPS 的红点和数字。
        #expect(store.menuBar.icon == .orcaWaiting)
        #expect(store.menuBar.text == "1 忙 · 1 等你")

        // 打开面板，再关掉「扫描 VPS」：面板和菜单栏都立刻清掉 VPS。
        store.setPanelVisible(true)
        #expect(store.panel.working.map(\.name) == ["云端助手"])
        #expect(store.panel.attention.count == 1)

        store.scanVPS = false
        #expect(store.menuBar.icon == .orca)
        #expect(store.menuBar.text.isEmpty)
        #expect(store.panel.working.isEmpty)
        #expect(store.panel.attention.isEmpty)
        #expect(!store.timingText.contains("VPS"))

        // 关掉之后若在途的远程结果晚到：被忽略，不会重新出现在菜单栏或面板。
        store.receive(HostSnapshot(host: vps, reachable: true, bots: [vpsBot], needsYou: [vpsItem], elapsed: 1.5))
        #expect(store.menuBar.icon == .orca)
        #expect(store.panel.working.isEmpty)
        #expect(store.panel.attention.isEmpty)
    }

    private static func findView<T: NSView>(_ type: T.Type, in root: NSView, where match: (T) -> Bool) -> T? {
        if let v = root as? T, match(v) { return v }
        for sub in root.subviews {
            if let hit = findView(type, in: sub, where: match) { return hit }
        }
        return nil
    }
}
