import Foundation
import AppKit
import OrcaMonitorCore

/// 截屏全局快捷键与自管附件目录的依赖容器（集中收纳，不撑大 `MonitorStore.swift`）。
@MainActor
final class MonitorDropSupport {
    let attachmentStore: DropAttachmentStore
    let captureHotKey: CaptureHotKeyController

    init(autoStart: Bool, attachmentStore: DropAttachmentStore = DropAttachmentStore(),
         captureHotKeyRegistrar: ((HotKeyCombo) -> Bool)? = nil,
         captureHotKeyUnregistrar: (() -> Void)? = nil) {
        self.attachmentStore = attachmentStore
        self.captureHotKey = (autoStart && captureHotKeyRegistrar == nil)
            ? CaptureHotKeyController()
            : CaptureHotKeyController(registrar: captureHotKeyRegistrar ?? { _ in true },
                                      unregistrar: captureHotKeyUnregistrar ?? {})
    }
}

/// 刘海动态岛的接线：和菜单栏同一时机算一份轻量状态，不走面板推送，不碰 `objectWillChange`（面板关着不发布）。
/// 不新增任何 orca 调用种类、不新增后台定时读取；岛窗口不算「窗口开着」，不改变读取节奏。
extension MonitorStore {
    var captureHotKey: CaptureHotKeyController { dropSupport.captureHotKey }
    var attachmentStore: DropAttachmentStore { dropSupport.attachmentStore }
    /// 齿轮里的「显示刘海动态岛」（默认开，记住选择）。
    var showNotchIsland: Bool {
        get { island.enabled }
        set {
            guard newValue != island.enabled else { return }
            objectWillChange.send()
            // 两个派活界面不能同时开：打开刘海模式时先收掉快速派活小窗（关掉时岛整个拆掉，截屏快捷键一并注销）。
            if newValue { quick.close(reason: "改用刘海动态岛") }
            island.setEnabled(newValue)
            if !newValue { schedule() }
            captureHotKey.setActive(newValue)
        }
    }

    /// 齿轮里的「刘海主题」。
    var islandTheme: IslandTheme {
        get { island.theme }
        set {
            guard newValue != island.theme else { return }
            objectWillChange.send()
            island.setTheme(newValue)
        }
    }

    /// 截屏丢给虎鲸（全局快捷键 ⌃⇧A 触发；刘海开关关着时直接忽略）。
    func triggerIslandScreenCapture() {
        guard let c = islandEntry else { return }
        c.triggerScreenCapture()
    }

    func setUpIsland(start: Bool) {
        DropAttachmentStore.log = { AppLog.info($0) }
        captureHotKey.setOnPress { [weak self] in self?.triggerIslandScreenCapture() }
        captureHotKey.setActive(island.enabled)
        if start && !Self.isDebugState {
            let store = self.attachmentStore
            Task.detached(priority: .utility) {
                let removed = store.cleanupExpired(olderThan: DropAttachmentStore.retentionDays)
                if removed > 0 { AppLog.info("清理了 \(removed) 个超过 7 天的过期附件") }
            }
        }
        island.onNeedSync = { [weak self] in self?.syncIsland() }
        island.makeController = { [weak self] in
            let c = NotchIslandController(model: self?.island.model ?? NotchIslandModel(),
                                          replies: self?.replies ?? ReplyCenter(),
                                          reader: self?.preview.reader ?? FullMessageReader(),
                                          dispatcher: self?.dispatcher, quickModel: self?.quick.model)
            if let store = self?.attachmentStore { c.attachmentStore = store }
            c.actions = IslandActions(
                jump: { [weak self] in self?.jump($0) },
                markRead: { [weak self] in self?.markUnreadRead($0) },
                reply: { [weak self] a, text in self?.openQuickDispatchForReply(a, replyText: text) },
                snoozeDecision: { [weak self] item in self?.snoozeDecisionFromIsland(item) },
                pauseJustDone: { [weak self] in self?.island.pauseJustDoneTimer() },
                clearJustDone: { [weak self] in self?.island.clearJustDone() },
                botLookup: { [weak self] host, name in self?.allBots.first { $0.host == host && $0.name == name } },
                homeChatLookup: { [weak self] bot in
                    guard let sender = self?.replies.sender else { throw SendError.noHomeChat }
                    return try await sender.homeChat(bot: bot.name, host: bot.host)
                },
                lateNotice: { [weak self] title, body in self?.notifier.postNote(title: title, body: body) },
                bots: { [weak self] in self?.allBots ?? [] },
                homeOpenChanged: { [weak self] open in
                    guard let self, self.island.homeOpen != open else { return }
                    self.island.homeOpen = open
                    self.syncIsland()
                },
                watchingBusyChanged: { [weak self] watching in
                    self?.setIslandWatchingBusy(watching)
                }
            )
            return c
        }
        // 背后截图 / 自检时由调试入口用假刘海几何离屏启动，这里不上屏。
        let debugIsland = CommandLine.arguments.contains { $0.hasPrefix("--debug-shot=") || $0.hasPrefix("--debug-island") }
        // 等应用启动完再建窗口（在 App 初始化期间建浮窗、画 SwiftUI 会卡住启动）。
        if start && !debugIsland { Task { @MainActor [weak self] in self?.island.start() } }
    }

    /// 岛上拍板卡点「30 分钟后再提醒」：在岛上暂隐 30 分钟（不影响面板），并排一条 30 分钟后弹出的系统通知。
    func snoozeDecisionFromIsland(_ item: NeedsYouItem) {
        island.snoozeDecision(item)
        notifier.snoozeNeedsYou(item, delay: island.snoozeDuration)
        AppLog.info("刘海动态岛：已设「\(item.title)」30 分钟后再提醒")
    }

    /// 岛进入或离开「展开且停在在忙页」：立即同步动作文字，并把对话库信号最小间隔切到 3 秒或恢复 15 秒。
    func setIslandWatchingBusy(_ watching: Bool) {
        guard island.watchingBusy != watching else { return }
        island.watchingBusy = watching
        if island.enabled { syncIsland() }
        schedule()
    }

    /// 和菜单栏同一时机：开关关着时什么都不算。
    func syncIsland() {
        guard island.enabled else { return }
        let now = Date()
        island.apply(NotchIsland.build(currentSnapshot(now: now), now: now, answered: replies.answeredKeys,
                                       hiddenUnread: readUnread.markers.union(allSuppressedUnreadMarkers()),
                                       justDone: island.justDone, justDoneHost: island.justDoneHost,
                                       archive: archive, snoozed: island.activeSnoozedKeys(now: now),
                                       includeRecent: island.homeOpen,
                                       includeBusyActivity: island.watchingBusy))
        island.controller?.refreshDispatchBots(allBots)
    }

    /// 本轮的变化（和「刚忙完」通知同一批事件：启动第一轮只建基线、失联恢复不算）。
    func noteIslandEvents(_ events: [MonitorEvent]) {
        guard island.enabled, let done = events.first(where: { $0.kind == .botFinished }) else { return }
        let host: HostRef
        if case .botChat(_, _, let h, _, _) = done.jump { host = h } else { host = .local }
        island.flashJustDone(done.subject, host: host)
    }
}
