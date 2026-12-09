import AppKit
import OrcaMonitorCore

/// 应用状态里和「快速派活」小条相关的入口：快捷键开关、从浮卡点「回复」带着对话打开。
extension MonitorStore {
    /// 快速派活小条：按快捷键或点面板底部「派活」。
    func toggleQuickDispatch() {
        quick.toggle(bots: allBots)
    }

    func openQuickDispatch(offscreen: Bool = false) {
        preview.hideImmediately()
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
        NSApp.keyWindow?.orderOut(nil)
        for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("MenuBarExtraWindow") {
            w.orderOut(nil)
        }
        quick.show(bots: allBots, preselect: preselect)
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
