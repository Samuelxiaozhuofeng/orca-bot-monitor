import Foundation
import SwiftUI
import AppKit
import Quartz
import OrcaMonitorCore

/// 岛窗口：不抢焦点的浮窗；只有主人点进输入框时才临时允许成为键盘窗口。
/// 不加 fullScreenAuxiliary（不盖在全屏应用上）；不让系统把它挤出菜单栏那一条。
final class NotchIslandPanel: NSPanel {
    var allowsKey = false
    weak var quickLook: IslandQuickLook?
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLook != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.beginControl(panel) }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.endControl(panel) }
    }
}

/// 岛上按钮要走的现有路径（跳转、本机标已读、打开快速派活回复、再提醒、刚忙完控制与主对话查询）。
struct IslandActions {
    var jump: (JumpTarget) -> Void = { _ in }
    var markRead: (PanelModel.Attention) -> Void = { _ in }
    var reply: (PanelModel.Attention, String?) -> Void = { _, _ in }
    var snoozeDecision: (NeedsYouItem) -> Void = { _ in }
    var pauseJustDone: () -> Void = {}
    var clearJustDone: () -> Void = {}
    var botLookup: (HostRef, String) -> BotStatus? = { _, _ in nil }
    var homeChatLookup: (BotStatus) async throws -> String = { _ in throw SendError.noHomeChat }
    var lateNotice: (String, String) -> Void = { _, _ in }
    /// 派活卡用的机器人列表（与快速派活同一份 `allBots`）。
    var bots: () -> [BotStatus] = { [] }
    /// 空闲主页卡开合（开着时岛状态顺带算「最近刚忙完」）。
    var homeOpenChanged: (Bool) -> Void = { _ in }
    /// 是否正展开并停在「在忙」页（开着时才写入实时动作文字并加快对话库信号间隔，离开即恢复）。
    var watchingBusyChanged: (Bool) -> Void = { _ in }
}

/// 就地验收展开的输入框模式（「要返工」会加「要返工：」前缀；「回复…」发原话）。
enum IslandAcceptMode: Equatable {
    case rework
    case reply
}

/// 岛上「看得见的交互状态」：展开没有、当前页签、拍板/未读当前页、输入框、草稿、发送进度、未读与刚忙完全文。
@MainActor
final class IslandUIState: ObservableObject {
    @Published var expanded = false
    /// 当前刘海主题（换主题时整张岛重建一次）。
    @Published var theme = IslandTheme.current
    @Published var activeTab: NotchIsland.Tab = .decision
    @Published var decisionResolved = IslandPager.Resolved(page: nil, index: nil, total: 0)
    @Published var unreadResolved = IslandPager.Resolved(page: nil, index: nil, total: 0)
    @Published var inputOpen = false
    @Published var focusedDraftKey: String?
    @Published var hasKeyboard = false
    @Published var expandedBusyId: String?
    @Published var expandedRecentId: String?
    /// 草稿按页或「机器 + 对话标识」记在内存（App 退出即丢）。
    @Published var drafts: [String: String] = [:]
    /// 自由文本回复（未读 / 在忙 / 刚忙完）的倒数与发送状态。
    @Published var replySends: [String: IslandSendEntry] = [:]
    @Published var unreadContent: [String: AttentionPreviewModel.Content] = [:]
    /// 刚忙完单卡 / 列表展开项按需读到的全文（只记展开过的）。
    @Published var recentContent: [String: AttentionPreviewModel.Content] = [:]
    /// 交付卡片的输入框展开模式（按 draftKey 隔离；默认收起）。
    @Published var acceptComposerMode: [String: IslandAcceptMode] = [:]
    /// 眼前显示的状态（正扣着一页时以那一页为准）。
    @Published var mode: NotchIsland.Mode = .hidden
    @Published var screen: IslandGeometry.Screen = .external(.zero)
    @Published var contentWidth: CGFloat = 0
    /// 未读 / 刚忙完单卡的高度预算：长回复时卡片随内容变高，最多约到屏幕高度六成（短回复照旧紧凑）。
    var readingBudget: CGFloat { Self.readingBudget(screen) }
    static func readingBudget(_ screen: IslandGeometry.Screen) -> CGFloat {
        let h: CGFloat
        switch screen {
        case .notch(let r, _): h = r.maxY
        case .external(let s): h = s.height
        }
        return max(244, min(640, floor(h * 0.6) - 120))
    }
    @Published var reduceMotion = false
    /// 空闲时呼出的主页卡（上派活、下最近刚忙完）；只在岛本身没内容时出现。
    @Published var home = false
    /// 键盘是主人主动要来的（快捷键 / 面板「回复」）：Esc 退出输入框后岛仍拿着键盘，可用数字键拍板、←→ 换页签，再按 Esc 才收起。
    @Published var keyboardSummoned = false
    /// 每次需要让输入框拿焦点时加一。
    @Published var focusToken = 0
    /// 拖拽悬停在刘海上方时的单一大接收区预览；非 nil 时窗口展开为接收区并扣住不自动收起。
    @Published var dropPreview: IslandDropPreview?

    var resolved: IslandPager.Resolved {
        if expanded { return activeTab == .unread ? unreadResolved : decisionResolved }
        return mode == .unread ? unreadResolved : decisionResolved
    }
    var page: NotchIsland.Page? { resolved.page }

    /// 未读全文的键：机器 + 未读 marker（同一机器人换了对话或有新回复，marker 就变，当新内容重读）。
    static func unreadKey(_ p: NotchIsland.Page) -> String {
        FullMessageReader.cacheKey(host: p.attention.host, marker: p.attention.unreadMarkers.first ?? p.id)
    }

    /// 刚忙完全文的键：机器 + 稳定缓存标识（对话编号 + 最后动静时间）。
    static func recentKey(_ r: NotchIsland.Recent) -> String {
        let marker = r.readMarker ?? "recent:\(r.sessionId ?? r.id)@0"
        return FullMessageReader.cacheKey(host: r.host, marker: marker)
    }
    var isExternal: Bool { if case .external = screen { return true }; return false }
}

/// 刘海动态岛草稿的稳定标识（按「机器 + 对话标识」保存，只在内存中，App 退出即丢）。
enum IslandDraftKey {
    static func chat(host: HostRef, sessionId: String) -> String {
        "\(host.key)|chat|\(sessionId)"
    }

    static func unread(_ attention: PanelModel.Attention) -> String {
        if let sid = attention.unreadSessionId, !sid.isEmpty {
            return chat(host: attention.host, sessionId: sid)
        }
        return "\(attention.host.key)|unread|\(attention.id)"
    }

    static func busy(_ b: NotchIsland.Busy) -> String {
        if let sid = b.workingSessionId, !sid.isEmpty {
            return chat(host: b.host, sessionId: sid)
        }
        return "\(b.host.key)|home|\(b.name)"
    }

    static func recent(_ r: NotchIsland.Recent) -> String {
        if let sid = r.sessionId, !sid.isEmpty {
            return chat(host: r.host, sessionId: sid)
        }
        return "\(r.host.key)|recent|\(r.name)"
    }
}

/// 岛上自由文本回复的发送目标（按下回车那一刻冻结；之后后台刷新、翻页、列表重排都不会改动它）。
struct IslandReplyTarget: Equatable {
    enum Origin: Equatable {
        case unread(attention: PanelModel.Attention)
        case busy(busyId: String)
        case recent(recentId: String, isJustDoneBanner: Bool)
    }

    var draftKey: String
    var host: HostRef
    var botName: String
    var chatTitle: String
    /// 明确的目标对话编号；nil 仅出现在两种情况：
    /// - `useHomeFallback == true`（在忙机器人未确定工作对话，发到主对话并现查主对话编号）；
    /// - `useHomeFallback == false`（未读 / 刚忙完确定不了对话编号，拦住不发并明说）。
    var sessionId: String?
    var useHomeFallback: Bool
    var jump: JumpTarget
    var origin: Origin

    var isRemote: Bool { host.isRemote }

    var successLabel: String {
        switch origin {
        case .busy: return "已排队发给 \(botName)"
        case .unread, .recent: return "已发给 \(botName)"
        }
    }

    static func forUnread(_ page: NotchIsland.Page) -> IslandReplyTarget {
        let a = page.attention
        let sid = (a.unreadSessionId?.isEmpty == false) ? a.unreadSessionId : nil
        return IslandReplyTarget(
            draftKey: IslandDraftKey.unread(a),
            host: a.host,
            botName: a.botName,
            chatTitle: a.displayChatTitle,
            sessionId: sid,
            useHomeFallback: false,
            jump: a.jump,
            origin: .unread(attention: a)
        )
    }

    static func forBusy(_ b: NotchIsland.Busy) -> IslandReplyTarget {
        let sid = (b.workingSessionId?.isEmpty == false) ? b.workingSessionId : nil
        return IslandReplyTarget(
            draftKey: IslandDraftKey.busy(b),
            host: b.host,
            botName: b.name,
            chatTitle: b.chatTitle,
            sessionId: sid,
            useHomeFallback: sid == nil,
            jump: b.jump,
            origin: .busy(busyId: b.id)
        )
    }

    static func forRecent(_ r: NotchIsland.Recent, isJustDoneBanner: Bool) -> IslandReplyTarget {
        let sid = (r.sessionId?.isEmpty == false) ? r.sessionId : nil
        return IslandReplyTarget(
            draftKey: IslandDraftKey.recent(r),
            host: r.host,
            botName: r.name,
            chatTitle: r.chatTitle,
            sessionId: sid,
            useHomeFallback: false,
            jump: r.jump,
            origin: .recent(recentId: r.id, isJustDoneBanner: isJustDoneBanner)
        )
    }
}

/// 单条自由文本回复的发送状态（按 draftKey 跟踪，倒数 3 秒可撤销，发送中防连按）。
struct IslandSendEntry: Equatable {
    enum Phase: Equatable {
        case counting(until: Date)
        case sending
        case sent(label: String, at: Date)
        case failed(why: String, canRetry: Bool, uncertain: Bool)
    }

    var target: IslandReplyTarget
    var text: String
    var phase: Phase
    /// 固定话术（「通过」「可以合并」）不读、不覆盖、不清空主人输入框里的草稿；「要返工」保留原始草稿（不带前缀）。
    var preservesDraft: Bool = false
    /// 来自就地验收区（「已选「…」· N 秒后发回」/「✓ 已发回「…」」）。
    var isAcceptance: Bool = false

    var isInFlight: Bool {
        switch phase {
        case .counting, .sending: return true
        case .sent, .failed: return false
        }
    }

    var isHolding: Bool {
        switch phase {
        case .counting, .sending, .sent: return true
        case .failed: return false
        }
    }
}

/// 岛上输入框拿着键盘时支持的按键（由局部按键监听翻译，便于单测直接喂键）。
enum IslandKey: Equatable {
    case escape
    case enter
    case left
    case right
}

/// 按键后的处理结果。
enum IslandKeyOutcome: Equatable {
    case passThrough
    case exitedInput
    case collapsedIsland
    case submitted
    case flipped
}
