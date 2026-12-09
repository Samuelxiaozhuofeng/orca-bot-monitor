import Foundation
import AppKit
import OrcaMonitorCore

/// 刘海动态岛的接线：和菜单栏同一时机算一份轻量状态，不走面板推送，不碰 `objectWillChange`（面板关着不发布）。
/// 不新增任何 orca 调用种类、不新增后台定时读取；岛窗口不算「窗口开着」，不改变读取节奏。
extension MonitorStore {
    /// 齿轮里的「显示刘海动态岛」（默认开，记住选择）。
    var showNotchIsland: Bool {
        get { island.enabled }
        set {
            guard newValue != island.enabled else { return }
            objectWillChange.send()
            island.setEnabled(newValue)
        }
    }

    func setUpIsland(start: Bool) {
        island.onNeedSync = { [weak self] in self?.syncIsland() }
        island.makeController = { [weak self] in
            let c = NotchIslandController(model: self?.island.model ?? NotchIslandModel(),
                                          replies: self?.replies ?? ReplyCenter(),
                                          reader: self?.preview.reader ?? FullMessageReader())
            c.actions = IslandActions(
                jump: { [weak self] in self?.jump($0) },
                markRead: { [weak self] in self?.markUnreadRead($0) },
                reply: { [weak self] a, text in self?.openQuickDispatchForReply(a, replyText: text) })
            return c
        }
        // 背后截图 / 自检时由调试入口用假刘海几何离屏启动，这里不上屏。
        let debugIsland = CommandLine.arguments.contains { $0.hasPrefix("--debug-shot=") || $0.hasPrefix("--debug-island") }
        // 等应用启动完再建窗口（在 App 初始化期间建浮窗、画 SwiftUI 会卡住启动）。
        if start && !debugIsland { Task { @MainActor [weak self] in self?.island.start() } }
    }

    /// 和菜单栏同一时机：开关关着时什么都不算。
    func syncIsland() {
        guard island.enabled else { return }
        island.apply(NotchIsland.build(currentSnapshot(), now: Date(), answered: replies.answeredKeys,
                                       hiddenUnread: readUnread.markers.union(allSuppressedUnreadMarkers()),
                                       justDone: island.justDone))
    }

    /// 本轮的变化（和「刚忙完」通知同一批事件：启动第一轮只建基线、失联恢复不算）。
    func noteIslandEvents(_ events: [MonitorEvent]) {
        guard island.enabled, let done = events.first(where: { $0.kind == .botFinished }) else { return }
        island.flashJustDone(done.subject)
    }
}
