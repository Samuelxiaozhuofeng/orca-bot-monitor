import Foundation

/// 数据来自哪台机器。本机或某个已配对的远程环境（如 my-vps）。
public enum HostRef: Hashable, Sendable {
    case local
    case remote(String)

    /// 传给 orca CLI 的 `--environment` 参数；本机为 nil。
    public var environmentArg: String? {
        if case .remote(let name) = self { return name }
        return nil
    }

    public var isRemote: Bool { environmentArg != nil }

    /// 面板上显示的小标记。
    public var badge: String? { isRemote ? "VPS" : nil }

    public var key: String {
        switch self {
        case .local: return "local"
        case .remote(let n): return "remote:\(n)"
        }
    }
}

/// 点击条目后要怎么把 Orca 带到对应位置。
public enum JumpTarget: Hashable, Sendable {
    /// 打开某个 bot 的某个聊天（bot 主页里的会话、等你拍板事项所在会话）。
    /// 有 botId 时先用 `orca://bot/<botId>` 把 Orca 切到这个 bot；有事项编号时直接打开那个事项。
    case botChat(bot: String, chatId: String, host: HostRef, botId: String? = nil, itemNumber: Int? = nil)
    /// 激活某个工作区（工人所在的 git 工作区）。
    case worktree(id: String, host: HostRef)
    /// 只把 Orca 切到前台。
    case appOnly
}

/// 一个在某 bot 名下干活的工人（施工/审查等），或 bot 自己的一个聊天。
public struct WorkerStatus: Hashable, Sendable, Identifiable {
    public var id: String { "\(host.key)|\(sessionId)" }
    public var sessionId: String
    public var botName: String?
    public var host: HostRef
    public var role: String           // 完整称呼：施工工人 / 审查工人 / 工人
    public var title: String          // 在做什么（任务标题首行）
    public var isWorking: Bool
    public var stateSince: Date?      // 进入当前状态的时间
    public var lastSaid: String?
    public var jump: JumpTarget
    /// 正在干活时的实时动作（仅在刘海「在忙」页展开时展示）。
    public var liveActivity: LiveActivity?

    public init(sessionId: String, botName: String?, host: HostRef, role: String, title: String,
                isWorking: Bool, stateSince: Date?, lastSaid: String?, jump: JumpTarget,
                liveActivity: LiveActivity? = nil) {
        self.sessionId = sessionId; self.botName = botName; self.host = host; self.role = role
        self.title = title; self.isWorking = isWorking; self.stateSince = stateSince
        self.lastSaid = lastSaid; self.jump = jump; self.liveActivity = liveActivity
    }
}

/// bot 的一段有未读回复的聊天。
public struct UnreadChat: Hashable, Sendable {
    public var sessionId: String
    /// 聊天 + 最后回复时间；同一段聊天有了新回复，标识就变。
    public var marker: String
    public var summary: String?
    public var updatedAt: Date?
    public var jump: JumpTarget
    /// 机器人最后一句回复原文（来自 `worktree ps` 的 `lastAssistantMessage`，未截断；供智能过滤判断用）。
    public var fullReply: String?
    /// 这段聊天的标题（来自 `worktree ps`；供智能过滤判断用）。
    public var chatTitle: String?
    /// 叫醒这段对话的那条消息（来自 `worktree ps` 的 `prompt`；供智能过滤判断用）。
    public var wakingPrompt: String?

    public init(sessionId: String, marker: String, summary: String?, updatedAt: Date?, jump: JumpTarget,
                fullReply: String? = nil, chatTitle: String? = nil, wakingPrompt: String? = nil) {
        self.sessionId = sessionId; self.marker = marker; self.summary = summary
        self.updatedAt = updatedAt; self.jump = jump
        self.fullReply = fullReply; self.chatTitle = chatTitle; self.wakingPrompt = wakingPrompt
    }
}

/// 一个 bot 的汇总状态。
public struct BotStatus: Hashable, Sendable, Identifiable {
    public var id: String { "\(host.key)|\(name)" }
    public var name: String
    public var host: HostRef
    /// bot 自己的某个聊天正在干活。
    public var isWorking: Bool
    /// 正在干活的聊天的标题（它在忙什么）。
    public var workingTitles: [String]
    /// 正在干活的那几段聊天的 id（快速派活据此判断主对话是不是在忙）。
    public var workingChatIds: Set<String> = []
    /// 正在干活的聊天 id → 友好标题（保证追加话展示的对话名与实际发送对话严格对应）。
    public var workingChatTitles: [String: String] = [:]
    /// 正在干活的聊天 id → 实时动作（`toolName` / `toolInput` / 本轮中途说的最新一句 / 在跑帮手数）。
    public var workingActivities: [String: LiveActivity] = [:]
    /// bot 主页工作区的选择器（`worktree ps` 里 botHome 那个的 worktreeId，如 `folder:<id>`）；开新对话用。
    public var homeWorktreeId: String?
    public var workingSince: Date?
    public var lastActivity: Date?
    public var lastSaid: String?
    /// 最后说话的那段聊天叫什么（主聊天没有名字，为 nil）。
    public var lastTopic: String?
    /// 最后说话的那段聊天（「刚忙完」通知的正文取自这里，回复也发到这里）。
    public var lastSaidChatId: String?
    /// bot 有你还没看的新回复。
    public var hasUnread: Bool
    public var unreadSummary: String?
    public var workers: [WorkerStatus]
    /// 默认点击目标（未读 > 在干活 > 最近的聊天）。
    public var jump: JumpTarget
    /// 正在干活的那段聊天（「正在干活」那行点它）。
    public var workingJump: JumpTarget?
    /// 有未读回复的聊天，最新的在前（「有新回复」那行点第一段）。
    public var unreadChats: [UnreadChat]

    public init(name: String, host: HostRef, isWorking: Bool = false, workingTitles: [String] = [],
                workingSince: Date? = nil, lastActivity: Date? = nil, lastSaid: String? = nil,
                hasUnread: Bool = false, unreadSummary: String? = nil, workers: [WorkerStatus] = [],
                jump: JumpTarget = .appOnly, workingJump: JumpTarget? = nil, unreadChats: [UnreadChat] = [],
                lastTopic: String? = nil) {
        self.name = name; self.host = host; self.isWorking = isWorking; self.workingTitles = workingTitles
        self.workingSince = workingSince; self.lastActivity = lastActivity; self.lastSaid = lastSaid
        self.hasUnread = hasUnread; self.unreadSummary = unreadSummary; self.workers = workers; self.jump = jump
        self.workingJump = workingJump; self.unreadChats = unreadChats; self.lastTopic = lastTopic
    }

    /// 点「正在干活」那行去的地方：自己在忙的聊天 > 名下正在忙的工人 > 默认。
    public var busyJump: JumpTarget { workingJump ?? workingWorkers.first?.jump ?? jump }

    /// 点「有新回复」时去的地方。
    public var unreadJump: JumpTarget { unreadChats.first?.jump ?? jump }

    public var workingWorkers: [WorkerStatus] { workers.filter(\.isWorking) }
    /// bot 本身或其名下任一工人在干活。
    public var isBusy: Bool { isWorking || !workingWorkers.isEmpty }
}

/// 「等你拍板」事项（Orca 里状态为 Needs you 的 item）。
public struct NeedsYouItem: Hashable, Sendable, Identifiable {
    public var id: String { "\(host.key)|\(uid)" }
    public var uid: String
    /// 每次重新提问会换一个；用来判断是不是「新的」等你拍板。
    public var questionKey: String
    public var botName: String
    public var host: HostRef
    public var title: String
    public var summary: String?
    public var updatedAt: Date?
    public var jump: JumpTarget
    /// 问题所在聊天（回复发到这里）；即 `agent send` 要的 orca_session_id 去掉前缀。
    public var chatId: String?
    /// 问题全文。
    public var fullText: String?
    /// 一个事项里可能同时问好几个问题，每个问题各带选项；没有结构化问题时为空（只能自己写回复）。
    public var decisions: [Decision]

    public init(uid: String, questionKey: String, botName: String, host: HostRef, title: String,
                summary: String?, updatedAt: Date?, jump: JumpTarget,
                chatId: String? = nil, fullText: String? = nil, decisions: [Decision] = []) {
        self.uid = uid; self.questionKey = questionKey; self.botName = botName; self.host = host
        self.title = title; self.summary = summary; self.updatedAt = updatedAt; self.jump = jump
        self.chatId = chatId; self.fullText = fullText; self.decisions = decisions
    }

    /// 要分别回答的问题个数（没有结构化问题时算 1 个自由回答）。
    public var askCount: Int { max(1, decisions.count) }

    /// 第 i 个问题的「回答标识」：同一次提问里每个问题只能回答一次；重新提问后标识会变。
    public func answerKey(_ i: Int) -> String { "\(id)|\(questionKey)|\(i)" }

    /// 回复要发给谁：问题所在聊天；不知道是哪段聊天时发到 bot 的主聊天。
    public var replyTarget: SendTarget { SendTarget(botName: botName, host: host, sessionId: chatId) }
}

/// 事项里的一个问题。
public struct Decision: Hashable, Sendable {
    public struct Option: Hashable, Sendable {
        public var label: String
        public var recommended: Bool
        public init(label: String, recommended: Bool = false) { self.label = label; self.recommended = recommended }
    }
    public var prompt: String
    public var options: [Option]
    public init(prompt: String, options: [Option]) { self.prompt = prompt; self.options = options }
}

/// 给谁发消息：bot 的某段聊天；sessionId 为 nil 时发到它的主聊天。
public struct SendTarget: Hashable, Sendable {
    public var botName: String
    public var host: HostRef
    public var sessionId: String?
    public init(botName: String, host: HostRef, sessionId: String?) {
        self.botName = botName; self.host = host
        self.sessionId = (sessionId?.isEmpty ?? true) ? nil : sessionId
    }
}

/// 一台机器的一次查询结果。
public struct HostSnapshot: Sendable {
    public var host: HostRef
    /// false 表示这台机器这一轮没查到（超时/断网/出错）。
    public var reachable: Bool
    public var bots: [BotStatus]
    /// 不归属任何 bot 的工人。
    public var looseWorkers: [WorkerStatus]
    public var needsYou: [NeedsYouItem]
    /// 这一轮「等你拍板」没查成功、沿用上次结果的 bot（不改通知基线、不弹）。
    public var staleItemBots: Set<String>
    /// 上一轮的查询还没回来，这份是沿用的旧结果（不参与通知比较）。
    public var isLoading: Bool
    /// 这一轮没读全（比如工作区列表被截断又补不齐），这份是沿用的上次结果（不参与通知比较）。
    public var isStale: Bool = false
    public var elapsed: TimeInterval
    public var errorMessage: String?

    public init(host: HostRef, reachable: Bool, bots: [BotStatus] = [], looseWorkers: [WorkerStatus] = [],
                needsYou: [NeedsYouItem] = [], staleItemBots: Set<String> = [], isLoading: Bool = false,
                elapsed: TimeInterval = 0, errorMessage: String? = nil) {
        self.host = host; self.reachable = reachable; self.bots = bots; self.looseWorkers = looseWorkers
        self.needsYou = needsYou; self.staleItemBots = staleItemBots; self.isLoading = isLoading
        self.elapsed = elapsed; self.errorMessage = errorMessage
    }

    public static func unreachable(_ host: HostRef, elapsed: TimeInterval, error: String) -> HostSnapshot {
        HostSnapshot(host: host, reachable: false, elapsed: elapsed, errorMessage: error)
    }
}

/// 一轮刷新的全部结果。
public struct MonitorSnapshot: Sendable {
    public var hosts: [HostSnapshot]
    public var takenAt: Date

    public init(hosts: [HostSnapshot], takenAt: Date) {
        self.hosts = hosts; self.takenAt = takenAt
    }

    public var reachableHosts: [HostSnapshot] { hosts.filter(\.reachable) }
    public var allBots: [BotStatus] { reachableHosts.flatMap(\.bots) }
    public var allNeedsYou: [NeedsYouItem] { reachableHosts.flatMap(\.needsYou) }
    public var allLooseWorkers: [WorkerStatus] { reachableHosts.flatMap(\.looseWorkers) }
}
