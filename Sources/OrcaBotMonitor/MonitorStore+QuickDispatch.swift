import AppKit
import OrcaMonitorCore

/// 应用状态里和「快速派活」小条相关的入口：快捷键开关、从浮卡点「回复」带着对话打开。
extension MonitorStore {
    /// 齿轮「显示刘海动态岛」开着时，派活入口都改道进岛（关着则仍是原来的快速派活小窗，一点不变）。
    var islandEntry: NotchIslandController? { showNotchIsland ? island.controller : nil }

    /// 快速派活：按快捷键（刘海模式下：岛拿着键盘再按是收起，否则在岛里呼出派活并聚焦输入框）。
    func toggleQuickDispatch() {
        if let c = islandEntry {
            quick.close(reason: "改用刘海动态岛")
            c.hotKeyPressed()
            return
        }
        quick.toggle(bots: allBots)
    }

    /// 面板底部「派活」：同快捷键呼出（刘海模式下进岛）。
    func openQuickDispatch(offscreen: Bool = false) {
        preview.hideImmediately()
        if !offscreen, let c = islandEntry {
            closeMenuPanel()
            quick.close(reason: "改用刘海动态岛")
            if !c.isDispatchVisible || !c.ui.hasKeyboard { c.summonDispatch(takeKeyboard: true) }
            return
        }
        if offscreen { quick.show(bots: allBots, offscreen: true); return }
        NSApp.keyWindow?.orderOut(nil)
        quick.show(bots: allBots)
    }

    /// 从浮卡点「回复」：收起面板和浮卡，打开快速派活并预选这个机器人和这段对话，复用浮卡已拿到的回复正文。
    func openQuickDispatchForReply(_ attention: PanelModel.Attention, replyText: String? = nil, offscreen: Bool = false) {
        preview.hideImmediately()
        let fallback = attention.kind == .needsYou ? (attention.title ?? "拍板对话") : "未读对话"
        let quote = resolveReplyQuote(for: attention, loadedText: replyText)
        let preselect = QuickDispatchPreselect(host: attention.host, botName: attention.botName,
                                               sessionId: attention.replySessionId, fallbackTitle: fallback,
                                               replyQuote: quote)
        if offscreen { quick.show(bots: allBots, preselect: preselect, offscreen: true); return }
        closeMenuPanel()
        if let c = islandEntry {
            quick.close(reason: "改用刘海动态岛")
            c.openReply(attention, loadedText: quote, fallback: preselect)
            return
        }
        quick.show(bots: allBots, preselect: preselect)
    }

    /// 收起下拉面板（以及当前的键盘窗口），把位置让给快速派活 / 岛。
    private func closeMenuPanel() {
        NSApp.keyWindow?.orderOut(nil)
        for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("MenuBarExtraWindow") {
            w.orderOut(nil)
        }
    }

    fileprivate func resolveReplyQuote(for attention: PanelModel.Attention, loadedText: String?) -> String? {
        let bot = allBots.first { $0.name == attention.botName && $0.host == attention.host }
        let candidates: [String?] = [
            loadedText, attention.kind == .needsYou ? attention.item?.fullText : nil,
            attention.summary, bot?.unreadSummary, bot?.lastSaid
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}
