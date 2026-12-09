import Foundation

/// 快速派活：这句话发到 bot 的哪个对话。
public enum DispatchDestination: Hashable, Sendable {
    /// 主对话（`bot chats` 里标 home 的那段）。
    case home
    /// 在这个 bot 的主页里新开一段对话（`agent launch`，标题由 Orca 自己起）。
    case newChat
    /// 接着聊一段已有的对话。
    case chat(id: String, title: String)

    /// 面板上的选项文字。
    public var label: String {
        switch self {
        case .home: return "主对话"
        case .newChat: return "＋新对话"
        case .chat(_, let title): return "接着聊：\(title)"
        }
    }

    /// 发完提示里「发给 X › …」那一段。
    public var shortLabel: String {
        switch self {
        case .home: return "主对话"
        case .newChat: return "新对话"
        case .chat(_, let title): return title
        }
    }
}

/// 快速派活「＋新对话」时由谁来当这个 bot（真换大脑：`agent launch --agent/--model`，照旧读 bot 主页里的身份和规矩）。
/// 发到主对话 / 已有对话时没有这个选项（那段对话的大脑换不了）。
public enum DispatchHelper: String, CaseIterable, Hashable, Sendable {
    case itself, opus, haiku, gemini, astra

    public var label: String {
        switch self {
        case .itself: return "它自己"
        case .opus: return "Claude Opus 5.5"
        case .haiku: return "Claude Haiku 5.5（快）"
        case .gemini: return "Gemini 4 Neon"
        case .astra: return "GPT-6.2 Astra"
        }
    }

    /// 写进提示里的名字（不带「快」之类的说明）。
    public var modelName: String? {
        switch self {
        case .itself: return nil
        case .opus: return "Claude Opus 5.5"
        case .haiku: return "Claude Haiku 5.5"
        case .gemini: return "Gemini 4 Neon"
        case .astra: return "GPT-6.2 Astra"
        }
    }

    /// Orca 里的 agent 和模型 id（已用 `orca agent installed` / `orca agent models --agent <id>` 核对）。
    public var agentAndModel: (agent: String, model: String)? {
        switch self {
        case .itself: return nil
        case .opus: return ("claude", "claude-opus-5-5")
        case .haiku: return ("claude", "claude-haiku-5-5")
        case .gemini: return ("antigravity", "gemini-4-neon")
        case .astra: return ("codex", "gpt-6.2-astra")
        }
    }
}

/// bot 的一段对话（主对话或「接着聊」的选项），带上次交代的事和最后一句回复（预览用）。
public struct ChatSummary: Hashable, Sendable {
    public var id: String
    public var title: String
    public var lastActivity: Date?
    public var lastAsked: String?
    public var lastSaid: String?
    public init(id: String, title: String, lastActivity: Date?, lastAsked: String? = nil, lastSaid: String? = nil) {
        self.id = id; self.title = title; self.lastActivity = lastActivity; self.lastAsked = lastAsked; self.lastSaid = lastSaid
    }

    /// 两行短预览：「你：…」「它：…」（整理成能读的一行；系统 / 工人发来的消息不当作「你」显示）。两样都没有为 nil。
    public var preview: ChatPreview? {
        let you = ChatPreview.isSystemMessage(lastAsked) ? nil : ChatPreview.clean(lastAsked)
        let it = ChatPreview.clean(lastSaid)
        guard you != nil || it != nil else { return nil }
        return ChatPreview(you: you, it: it, at: lastActivity)
    }
}

/// 选中某段对话时的短预览（只做短预览，不做展开看全文：主人已拍板，看全文去 Orca）。
public struct ChatPreview: Hashable, Sendable {
    public var you: String?
    public var it: String?
    public var at: Date?
    public init(you: String?, it: String?, at: Date?) { self.you = you; self.it = it; self.at = at }

    /// 整理成一行：去掉 Markdown 记号和图片 / 链接语法、换行并成空格、截断。空的返回 nil。
    public static func clean(_ s: String?, max: Int = 60) -> String? {
        guard var t = s else { return nil }
        t = t.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s{0,3}(#{1,6}\s+|>\s?|[-*+]\s+|\d+\.\s+)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\r", with: " ")
        for mark in ["**", "__", "~~", "`"] { t = t.replacingOccurrences(of: mark, with: "") }
        t = t.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)([^*\n]+?)\*"#, with: "$1", options: .regularExpression)
        let one = Summary.oneLine(t, max: max)
        return one.isEmpty ? nil : one
    }

    /// 系统或工人发来的消息（Orca 转进对话的通知，如以「──── From:」「[SYSTEM NOTIFICATION」开头），不是主人交代的话。
    public static func isSystemMessage(_ s: String?) -> Bool {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return t.hasPrefix("────") || t.hasPrefix("From:") || t.hasPrefix("[Agent mail")
            || t.hasPrefix("<task-notification") || t.hasPrefix("[SYSTEM NOTIFICATION")
    }
}

/// 一个 bot 的对话一览：主对话和最近几段已有对话。
public struct ChatList: Hashable, Sendable {
    public var home: ChatSummary?
    public var recent: [ChatSummary]
    public var homeId: String? { home?.id }
    /// 主对话最近一次被交代的事（它在忙时提示「在忙什么」；系统消息不算）。
    public var homeAsked: String? {
        ChatPreview.isSystemMessage(home?.lastAsked) ? nil : home?.lastAsked.map { Summary.oneLine($0, max: 40) }
    }
    public init(home: ChatSummary?, recent: [ChatSummary]) { self.home = home; self.recent = recent }
    public init(homeId: String?, homeAsked: String?, recent: [ChatSummary]) {
        self.init(home: homeId.map { ChatSummary(id: $0, title: "主对话", lastActivity: nil, lastAsked: homeAsked) }, recent: recent)
    }

    /// 这个目的地那段对话（新对话没有）。
    public func chat(for dest: DispatchDestination) -> ChatSummary? {
        switch dest {
        case .home: return home
        case .newChat: return nil
        case .chat(let id, _): return recent.first { $0.id == id }
        }
    }
}

/// 开新对话的回执里不对劲的地方（如实告诉主人，不说成「已发到新对话」）。
public enum LaunchWarning: Hashable, Sendable {
    /// Orca 退成了终端，没开成对话。
    case terminal
    /// 对话开出来了，但回执没说开场白送到了。
    case promptNotDelivered
}

/// 发出去之后的回执：实际发到 / 开出的是哪段对话（拿得到 id 时），用来点一下打开它。
public struct DispatchReceipt: Hashable, Sendable {
    public var chatId: String?
    /// Orca 回执原文（截断，只写进运行日志便于排查）。
    public var raw: String?
    public var warning: LaunchWarning?
    public init(chatId: String?, raw: String? = nil, warning: LaunchWarning? = nil) {
        self.chatId = chatId; self.raw = raw; self.warning = warning
    }
}

extension OrcaParser {
    /// `bot chats --json`：主对话，以及除主对话外、没关闭的对话按最近活动排的前 limit 条（标题过长截断）。
    public static func parseChatList(_ data: Data, limit: Int = 4, titleMax: Int = 22) throws -> ChatList {
        let result = try unwrap(data)
        let rows = (result["chats"] as? [JSON] ?? []).filter { ($0["closed"] as? Bool) != true }
        let homes = rows.filter { ($0["home"] as? Bool) == true }
        let home = homes.first { text($0["homeOf"]) == "owner" } ?? homes.first
        func summary(_ r: JSON) -> ChatSummary? {
            guard let id = text(r["id"]) else { return nil }
            let at = (r["lastActivityAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            return ChatSummary(id: id, title: Summary.oneLine(text(r["title"]) ?? "未命名对话", max: titleMax), lastActivity: at,
                               lastAsked: text(r["lastAsked"]), lastSaid: text(r["lastSaid"]))
        }
        let chats = rows.filter { ($0["home"] as? Bool) != true }.compactMap(summary)
        let recent = chats.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }.prefix(limit)
        return ChatList(home: home.flatMap(summary), recent: Array(recent))
    }

    /// `bot list --json`：bot 名 → 它平时用的 agent（只看本机的 bot）。
    public static func parseBotAgents(_ data: Data) throws -> [String: String] {
        var out: [String: String] = [:]
        for b in try unwrap(data)["bots"] as? [JSON] ?? [] where b["server"] == nil || b["server"] is NSNull {
            if let n = text(b["name"]), let a = text(b["agent"]) { out[n] = a }
        }
        return out
    }
}

extension BotStatus {
    /// bot 在 Orca 里的 id（来自 `bot list`，拼 `orca://bot/<id>` 链接用）。
    public var botId: String? {
        for j in [jump, workingJump].compactMap({ $0 }) + unreadChats.map(\.jump) {
            if case .botChat(_, _, _, let id?, _) = j, !id.isEmpty { return id }
        }
        return nil
    }

    /// 能不能「＋新对话」：只给本机、知道主页文件夹的 bot（VPS 上的这一轮没验证，不提供）。
    public var canStartNewChat: Bool { !host.isRemote && homeWorktreeId != nil }

    /// 发完后「点一下打开那个对话」去的地方。本机能精确到对话；VPS 上的只能精确到 bot（见 AGENTS.md 环境事实）；
    /// 拿不到对话 id 时退到打开这个 bot。
    public func dispatchedChatTarget(chatId: String?) -> JumpTarget {
        let chat = host.isRemote ? "" : (chatId ?? "")
        if chat.isEmpty && botId == nil { return .appOnly }
        return .botChat(bot: name, chatId: chat, host: host, botId: botId)
    }
}
