import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func busyPause(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

@MainActor
private func busyWaitUntil(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await busyPause(0.03) }
}

/// 刘海「在忙」页实时动作：
/// 1. 收起态与非在忙页签零重画（工具切换发布次数为 0）；
/// 2. 五种离开方式（收起、切页签、无内容消失、关开关、锁屏睡眠）全部恢复原间隔且不动 windowsOpen；
/// 3. 动作刷新不打断在忙行已展开输入框、草稿与 3 秒倒数。
@MainActor
@Suite("刘海在忙页实时动作：零拖累、离开恢复与草稿稳定", .serialized)
struct NotchIslandBusyActivityTests {
    let protoScreen = IslandGeometry.screen(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680
    )

    private func makeStore() -> MonitorStore {
        let d = UserDefaults(suiteName: "test.island.busyact.\(UUID())")!
        let store = MonitorStore(autoStart: false, defaults: d)
        let make = store.island.makeController
        store.island.makeController = {
            let c = make!()
            c.screenOverride = protoScreen
            c.replyUndoDelay = 0.25
            c.replyLinger = 0.05
            c.hoverInDelay = 0.05
            c.hoverOutDelay = 0.1
            return c
        }
        store.island.start(offscreen: true)
        return store
    }

    private func busyBot(_ name: String, sid: String = "chat-b1", tool: String?, input: String? = nil,
                         said: String? = nil, children: Int = 0, since: Date) -> BotStatus {
        var b = BotStatus(
            name: name, host: .local, isWorking: true,
            workingTitles: ["整理周报"],
            workingSince: since,
            lastActivity: since,
            workingJump: .botChat(bot: name, chatId: sid, host: .local)
        )
        b.workingChatIds = [sid]
        b.workingChatTitles[sid] = "整理周报"
        b.workingActivities[sid] = LiveActivity(toolName: tool, toolInput: input, lastSaid: said, runningChildren: children)
        return b
    }

    private func decisionItem(_ uid: String) -> NeedsYouItem {
        NeedsYouItem(
            uid: uid, questionKey: "q-\(uid)", botName: "文档助手", host: .local,
            title: "确认方案 \(uid)", summary: "等你确认", updatedAt: Date(), jump: .appOnly,
            chatId: "chat-\(uid)",
            decisions: [Decision(prompt: "选哪个？", options: [.init(label: "A", recommended: true)])]
        )
    }

    private func host(_ bots: [BotStatus], items: [NeedsYouItem] = []) -> HostSnapshot {
        HostSnapshot(host: .local, reachable: true, bots: bots, needsYou: items, elapsed: 0.2)
    }

    // MARK: 翻车点 1：收起态不被动作变化拖累

    @Test("翻车点 1：岛收起时机器人连续换工具发布次数为 0；展开在忙页后立即显示并随工具更新")
    func collapsedDoesNotPublishOnToolChanges() async {
        _ = NSApplication.shared
        let store = makeStore()
        let since = Date().addingTimeInterval(-180)
        let c = store.island.controller!

        store.receive(host([busyBot("日程管家", tool: "Bash", input: "echo secret", since: since)]))
        #expect(store.island.model.state.mode == .busy)
        #expect(store.island.model.state.busy.first?.activity == nil, "收起态绝不含动作文字")
        #expect(!store.planner.conditions.watchingBusy)

        var publishes = 0
        let bag = store.island.model.objectWillChange.sink { publishes += 1 }
        defer { bag.cancel() }

        // 收起态连续喂入只有工具 / 刚说 / 帮手数不同的多份数据：发布次数必须为 0。
        store.receive(host([busyBot("日程管家", tool: "Read", input: "/Users/secret/A.swift", said: "看了 A", children: 1, since: since)]))
        store.receive(host([busyBot("日程管家", tool: "Edit", input: "/Users/secret/B.swift", said: "改了 B", children: 2, since: since)]))
        store.receive(host([busyBot("日程管家", tool: "WebSearch", input: "swift", said: nil, children: 0, since: since)]))
        #expect(publishes == 0, "收起态换工具绝不能触发发布和重画")

        // 展开并落到「在忙」页：立刻显示当前动作，后续换工具才更新。
        c.setExpanded(true)
        await busyPause(0.05)
        #expect(publishes == 1)
        #expect(store.island.model.state.busy.first?.activity == "正在：上网查资料")
        #expect(store.planner.conditions.watchingBusy)

        store.receive(host([busyBot("日程管家", tool: "Edit", input: "/Users/secret/Parsing.swift", said: "刚改完解析器", children: 1, since: since)]))
        #expect(publishes == 2)
        #expect(store.island.model.state.busy.first?.activity == "正在：修改文件 Parsing.swift · 1 个帮手在跑")
        #expect(store.island.model.state.busy.first?.lastSaid == "刚说：刚改完解析器")
        let expandedHeightWithLines = c.frame.height
        #expect(expandedHeightWithLines > 120 && c.hostingSizingOptions == [])

        // 收起后再次换工具：发布次数为 0。
        c.setExpanded(false)
        let afterCollapse = publishes
        store.receive(host([busyBot("日程管家", tool: "Bash", input: "swift test", since: since)]))
        #expect(publishes == afterCollapse, "收起后恢复零发布")
        #expect(store.island.model.state.busy.first?.activity == nil)
    }

    // MARK: 翻车点 2：五种离开方式全部恢复原间隔，且 windowsOpen 始终 false

    @Test("翻车点 2：收起、切页签、无内容消失、关开关、锁屏睡眠五种离开方式全部恢复原间隔且不动 windowsOpen")
    func allFiveExitPathsRestoreIntervalWithoutTouchingWindowsOpen() {
        _ = NSApplication.shared
        let store = makeStore()
        let since = Date().addingTimeInterval(-180)
        let c = store.island.controller!
        let normalGap = store.planner.timing.sessionsGap
        let fastGap = store.planner.timing.watchingBusySessionsGap

        func enterBusyTab(withDecision: Bool = true) {
            let items = withDecision ? [decisionItem("d1")] : []
            store.receive(host([busyBot("日程管家", tool: "Bash", since: since)], items: items))
            c.setExpanded(true)
            c.selectTab(.busy)
            #expect(store.planner.conditions.watchingBusy)
            #expect(store.planner.effectiveSessionsGap == fastGap)
            #expect(!store.planner.conditions.windowsOpen)
        }

        // 1) 收起
        enterBusyTab()
        c.setExpanded(false)
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)

        // 2) 切到别的页签
        enterBusyTab(withDecision: true)
        c.selectTab(.decision)
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)
        c.setExpanded(false)

        // 3) 岛因没内容消失（所有在忙机器人忙完）
        enterBusyTab(withDecision: false)
        store.receive(host([]))
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)

        // 4) 锁屏 / 睡眠（控制器暂停 + PowerWatch 暂停）
        enterBusyTab(withDecision: false)
        c.setPaused(true)
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)
        c.setPaused(false)

        // 5) 关掉刘海动态岛总开关
        enterBusyTab(withDecision: false)
        store.showNotchIsland = false
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)
    }

    // MARK: 必查条 1：动作刷新不打断在忙行输入框、草稿与倒数

    @Test("必查条 1：在忙行展开输入框有草稿或倒数中，工具切换刷新绝不收起行、不换人、不丢草稿")
    func activityUpdatesPreserveBusyRowInputDraftAndCountdown() async throws {
        _ = NSApplication.shared
        let store = makeStore()
        let since = Date().addingTimeInterval(-180)
        let c = store.island.controller!
        var sent: [DispatchRequest] = []
        c.replyDispatch = { @MainActor req in   // 在主线程记账：不和测试读 sent 抢同一个数组
            sent.append(req)
            return .success(DispatchReceipt(chatId: "chat-b1"))
        }

        store.receive(host([busyBot("日程管家", sid: "chat-b1", tool: "Read", input: "/a/One.swift", since: since)]))
        c.setExpanded(true)
        let row = store.island.model.state.busy[0]
        c.toggleBusyRow(row.id)
        let target = IslandReplyTarget.forBusy(row)
        c.updateReplyDraft("顺便看看深色效果", for: target.draftKey)

        #expect(c.ui.expandedBusyId == row.id)
        #expect(c.ui.focusedDraftKey == target.draftKey)

        // 连续多次工具切换与刚说更新：行仍展开、焦点仍在、草稿完好，同时动作文字实时更新。
        store.receive(host([busyBot("日程管家", sid: "chat-b1", tool: "Edit", input: "/a/Two.swift", said: "改完第二处", since: since)]))
        store.receive(host([busyBot("日程管家", sid: "chat-b1", tool: "Bash", input: "swift test", said: "正在跑单测", children: 1, since: since)]))
        #expect(c.ui.expandedBusyId == row.id, "动作刷新不能收起正在输入的在忙行")
        #expect(c.ui.focusedDraftKey == target.draftKey, "动作刷新不能丢掉输入框焦点")
        #expect(c.ui.drafts[target.draftKey] == "顺便看看深色效果", "动作刷新不能丢草稿")
        #expect(store.island.model.state.busy[0].activity == "正在：运行命令 · 1 个帮手在跑")
        #expect(store.island.model.state.busy[0].lastSaid == "刚说：正在跑单测")

        // 回车进入 3 秒倒数：倒数期间再换工具，仍发给原对象、内容不错。
        #expect(c.submitReply(target))
        store.receive(host([busyBot("日程管家", sid: "chat-b1", tool: "WebSearch", input: "docs", since: since)]))
        #expect(c.ui.expandedBusyId == row.id)
        if case .counting? = c.ui.replySends[target.draftKey]?.phase {} else {
            Issue.record("倒数不应被动作刷新打断")
        }

        await busyWaitUntil { sent.count == 1 }
        try #require(sent.count == 1)
        #expect(sent[0].bot.name == "日程管家")
        #expect(sent[0].destination == .chat(id: "chat-b1", title: "整理周报"))
        #expect(sent[0].message == "顺便看看深色效果")
    }

    @Test("返修 2：展开在忙页有草稿时岛变为不可见，间隔回到 15 秒且草稿和展开态不动；回到可见自动恢复 3 秒")
    func hiddenPanelStopsFastRefreshWhilePreservingDraft() {
        _ = NSApplication.shared
        let store = makeStore()
        let since = Date().addingTimeInterval(-180)
        let c = store.island.controller!
        let normalGap = store.planner.timing.sessionsGap
        let fastGap = store.planner.timing.watchingBusySessionsGap

        store.receive(host([busyBot("日程管家", sid: "chat-b1", tool: "Edit", input: "/a/Foo.swift", since: since)]))
        c.setExpanded(true)
        let row = store.island.model.state.busy[0]
        c.toggleBusyRow(row.id)
        let target = IslandReplyTarget.forBusy(row)
        c.updateReplyDraft("切全屏回来再发", for: target.draftKey)

        #expect(store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == fastGap)
        #expect(!store.planner.conditions.windowsOpen)
        #expect(store.island.model.state.busy[0].activity == "正在：修改文件 Foo.swift")

        // 切到全屏应用，岛窗口在屏幕上不可见：间隔立刻回到 15 秒，草稿/展开状态/发送对象全不动。
        c.setVisibilityOverride(false)
        #expect(!store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == normalGap)
        #expect(!store.planner.conditions.windowsOpen)
        #expect(c.ui.expanded && c.ui.activeTab == .busy)
        #expect(c.ui.expandedBusyId == row.id)
        #expect(c.ui.drafts[target.draftKey] == "切全屏回来再发")

        // 切回桌面，岛窗口恢复可见：自动恢复 3 秒间隔并刷新出当前动作，草稿仍在。
        c.setVisibilityOverride(true)
        #expect(store.planner.conditions.watchingBusy)
        #expect(store.planner.effectiveSessionsGap == fastGap)
        #expect(!store.planner.conditions.windowsOpen)
        #expect(c.ui.expandedBusyId == row.id)
        #expect(c.ui.drafts[target.draftKey] == "切全屏回来再发")
        #expect(store.island.model.state.busy[0].activity == "正在：修改文件 Foo.swift")
    }
}
