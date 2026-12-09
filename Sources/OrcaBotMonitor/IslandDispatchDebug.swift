import AppKit
import OrcaMonitorCore

/// 刘海第二期的调试姿态（配 `--debug-state=island --debug-island=<姿态> --debug-shot=… --debug-shot-target=island`，背后画图，不上屏）：
/// - `dispatch-tab`：岛有内容时的「派活」页签（新对话 + 选了模型）；`dispatch-counting`：派活倒数中
/// - `dispatch-existing`：派活发到已有对话（两行预览）；`dispatch-dropdown`：对话下拉展开
/// - `home`：空闲主页卡；`home-reply`：主页卡里点开一条刚忙完的回复框
/// - `reply-entry`：模拟面板浮卡点「回复」进岛（未读页、输入框聚焦）
/// 假数据、假发送器：截图过程绝不会发出任何东西（倒数设成 10 分钟，到不了点）。
extension AppDelegate {
    @MainActor
    static func dispatchPose(_ pose: String, store: MonitorStore) {
        guard let c = store.island.controller else { return }
        let m = store.quick.model
        m.chatLoader = { DispatchFixtures.chats($0) }
        c.replyUndoDelay = 600
        switch pose {
        case "home", "home-reply":
            store.debugFreeze(hosts: DispatchFixtures.idleHosts(), loaded: true)
            store.syncIsland()
            c.summonDispatch(takeKeyboard: false)
            if pose == "home-reply", let first = store.island.model.state.recent.first {
                c.toggleRecentRow(first.id)
                c.updateReplyDraft("顺手把明天那 2 篇也预整理了", for: IslandReplyTarget.forRecent(first, isJustDoneBanner: false).draftKey)
            }
        case "dispatch-tab", "dispatch-counting", "dispatch-existing", "dispatch-dropdown":
            store.debugFreeze(hosts: DispatchFixtures.withHomes(IslandFixtures.hosts("tabs-unread")), loaded: true)
            store.syncIsland()
            c.summonDispatch(takeKeyboard: true)
            Task { @MainActor in
                for _ in 0..<50 where m.chats == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
                switch pose {
                case "dispatch-tab":
                    m.cycleModel(1)
                    m.text = "把外接屏的胶囊深色样式再核对一遍"
                case "dispatch-counting":
                    m.text = "把外接屏的胶囊深色样式再核对一遍"
                    c.submitDispatch(forceNew: false)
                case "dispatch-existing":
                    m.pickDestination(2)
                case "dispatch-dropdown":
                    m.pickDestination(2)
                    m.toggleMenu(.destination)
                default: break
                }
                c.schedulePlace()
            }
        case "reply-entry":
            store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
            store.syncIsland()
            guard let a = store.island.model.state.unreadPages.first?.attention else { return }
            let pre = QuickDispatchPreselect(host: a.host, botName: a.botName, sessionId: a.replySessionId, fallbackTitle: "未读对话")
            c.openReply(a, loadedText: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。\n\n要我顺手把外接屏深色截图也补上吗？", fallback: pre)
        default: break
        }
    }

    /// `--debug-verify-island` 追加的第二期自检：主页卡呼出 / 收回、派活页签与快捷键开合，尺寸仍由手动 frame 决定。
    @MainActor
    static func verifyDispatch(_ c: NotchIslandController, store: MonitorStore) async -> (ok: Bool, log: String) {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        store.quick.model.chatLoader = { DispatchFixtures.chats($0) }
        store.debugFreeze(hosts: DispatchFixtures.idleHosts(), loaded: true)
        store.syncIsland(); await pause(0.4)
        let idleHidden = !c.isShown && c.dispatchState.hotZoneWanted == (c.ui.screen.isNotch)
        c.summonDispatch(takeKeyboard: false); await pause(0.35)
        let homeOpen = c.isShown && c.ui.home && c.frame.width >= IslandGeometry.expandedWidth && c.frame.height > 150
            && !c.dispatchState.hotZoneWanted && !(c.panel?.allowsKey ?? true)
        c.pointerExited(); await pause(0.4)
        let homeClosed = !c.isShown && !c.ui.home && !c.ui.expanded
        c.hotKeyPressed(); await pause(0.35)
        let keyOpen = c.ui.home && c.ui.hasKeyboard && c.ui.focusedDraftKey == IslandDispatchState.draftKey
        c.hotKeyPressed(); await pause(0.4)
        let keyClosed = !c.ui.expanded && !c.ui.hasKeyboard && !(c.panel?.allowsKey ?? true)
        store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
        store.syncIsland(); await pause(0.3)
        c.hotKeyPressed(); await pause(0.35)
        let tabOpen = c.ui.activeTab == .dispatch && !c.ui.home && c.ui.hasKeyboard && c.frame.height > 150
        _ = c.handleDispatchKey(.escape); await pause(0.1)
        let esc1 = c.ui.expanded && c.ui.hasKeyboard && c.ui.focusedDraftKey == nil
        c.relinquishKeyboard(); c.setExpanded(false); await pause(0.35)
        let ok = idleHidden && homeOpen && homeClosed && keyOpen && keyClosed && tabOpen && esc1
        return (ok, "idleHidden=\(idleHidden) home=\(homeOpen)/\(homeClosed) hotkey=\(keyOpen)/\(keyClosed) dispatchTab=\(tabOpen) esc=\(esc1)")
    }
}

extension IslandGeometry.Screen {
    var isNotch: Bool { if case .notch = self { return true }; return false }
}

/// 第二期截图用的全虚构示例数据。
enum DispatchFixtures {
    private static func ago(_ m: Double) -> Date { Date().addingTimeInterval(-m * 60) }

    /// 本机机器人补上主页（才有「＋新对话」）。
    static func withHomes(_ hosts: [HostSnapshot]) -> [HostSnapshot] {
        hosts.map { h in
            var h = h
            if !h.host.isRemote {
                h.bots = h.bots.map { var b = $0; b.homeWorktreeId = "folder:demo-\(b.name)"; return b }
            }
            return h
        }
    }

    /// 空闲：没人干活、没有拍板 / 未读，最近 24 小时内有三个刚忙完。
    static func idleHosts() -> [HostSnapshot] {
        var notes = BotStatus(name: "笔记整理", host: .local, lastActivity: ago(1),
                              lastSaid: "今天的 6 篇阅读摘录已按主题归好类，提炼出 3 条待回顾问题。要顺手预整理明天那 2 篇吗？",
                              lastTopic: "主对话")
        notes.lastSaidChatId = "demo-note-home"
        var coder = BotStatus(name: "代码助手", host: .local, lastActivity: ago(12),
                              lastSaid: "已把打包脚本和省电守卫全部跑绿，可以验收。", lastTopic: "刘海直接回复改造")
        coder.lastSaidChatId = "demo-code-1"
        var cloud = BotStatus(name: "云端助手", host: .remote("demo-vps"), lastActivity: ago(60),
                              lastSaid: "上周日志已打包归档，释放空间 1.8 GB。", lastTopic: "夜间日志归档")
        cloud.lastSaidChatId = "demo-vps-1"
        return withHomes([HostSnapshot(host: .local, reachable: true, bots: [notes, coder]),
                          HostSnapshot(host: .remote("demo-vps"), reachable: true, bots: [cloud])])
    }

    static func chats(_ bot: BotStatus) -> ChatList? {
        let now = Date()
        let home = ChatSummary(id: "\(bot.name)-home", title: "主对话", lastActivity: now.addingTimeInterval(-90),
                               lastAsked: "把今天的事情按优先级排一下", lastSaid: "排好了，最急的两件放在最上面。")
        return ChatList(home: home, recent: [
            ChatSummary(id: "\(bot.name)-1", title: "外接屏胶囊样式", lastActivity: now.addingTimeInterval(-1800),
                        lastAsked: "外接屏没有刘海时胶囊放哪", lastSaid: "放在主屏顶部正中，已避开左侧菜单和右侧图标。"),
            ChatSummary(id: "\(bot.name)-2", title: "周末读书清单", lastActivity: now.addingTimeInterval(-7200),
                        lastAsked: "挑三本适合周末读的书", lastSaid: "挑了三本，都在两百页以内。"),
        ])
    }
}
