import Foundation

/// 一条要弹的系统通知。
public struct MonitorEvent: Hashable, Sendable {
    public enum Kind: Int, Sendable, Comparable {
        case unread = 0, workerFinished = 1, botFinished = 2, needsYou = 3
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    public var kind: Kind
    /// 去重用的唯一键。
    public var key: String
    public var title: String
    public var body: String
    public var jump: JumpTarget
    /// 这条通知说的是谁（bot 名或工人会话），用于同一轮内合并。
    public var subject: String = ""
    /// 通知上「回复」类按钮要发去哪、在回答什么；工人干完这类不能回复的为 nil。
    public var reply: NotificationReply? = nil
    /// 通知上带的按钮。
    public var buttons: [NotificationButton] = []
}

/// 比较前后两轮，找出「关键变化」。
/// 规则：
/// - 某台机器第一次查到（含应用刚启动、远程失联后恢复）只记录基线，不弹；
/// - 某台机器这一轮没查到：忘掉它的基线，恢复后重建；「读取中」沿用的旧结果不参与比较；
/// - bot 或工人从「在干活」变成「不在干活」→ 弹一次「刚干完」；
/// - 等你拍板按 bot 比：新出现的事项（同一事项重新提问也算新）弹一次；这轮没查到的 bot 沿用旧基线、不弹；
///   某个 bot 第一次查成功只建基线；
/// - 未读按聊天比：新的聊天变未读、或已未读的聊天又有新回复，都算新；同一 bot 同一轮有别的通知就合并掉。
public struct ChangeDetector: Sendable {
    struct HostState: Sendable {
        var workingBots: Set<String> = []
        /// 上一轮每个在忙 bot 正在跑的对话编号，用来精准定位刚结束的是哪段对话。
        var workingChatIdsByBot: [String: Set<String>] = [:]
        var workingWorkers: Set<String> = []
        /// 每个 bot 的等你拍板基线；没有这个 bot 的键 = 还没查成功过。
        var needsYouByBot: [String: Set<String>] = [:]
        /// 每个 bot 当前未读聊天的标识（聊天 id + 最后回复时间）。
        var unreadMarkers: [String: Set<String>] = [:]
    }

    private var states: [String: HostState] = [:]
    /// 已经弹过的通知键，防止同一变化重复弹。
    private var alreadySent: Set<String> = []

    public init() {}

    public mutating func process(_ snapshot: MonitorSnapshot, pendingUnread: Set<String> = [],
                                 filteredUnread: Set<String> = []) -> [MonitorEvent] {
        snapshot.hosts.flatMap { process(host: $0, pendingUnread: pendingUnread, filteredUnread: filteredUnread) }
    }

    /// pendingUnread：正在等智能过滤判定的未读 marker（先按住不弹，也不记入已见基线，等结果回来后再决定）。
    /// filteredUnread：已被智能过滤判为「自动收起」的未读 marker（不弹通知，同时记入已见，避免关闭开关后补弹旧消息）。
    public mutating func process(host snap: HostSnapshot, pendingUnread: Set<String> = [],
                                 filteredUnread: Set<String> = []) -> [MonitorEvent] {
        let key = snap.host.key
        if snap.isLoading || snap.isStale { return [] }
        guard snap.reachable else {
            // 连不上：忘掉这台的基线，恢复后重新建基线，避免把失联期间的差异当成一堆变化刷屏。
            states[key] = nil
            return []
        }
        guard let before = states[key] else {
            states[key] = Self.state(of: snap, previous: nil)
            return []
        }
        var now = Self.state(of: snap, previous: before)

        var events: [MonitorEvent] = []
        let botsByName = Dictionary(snap.bots.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let workersById = Dictionary((snap.bots.flatMap(\.workers) + snap.looseWorkers).map { ($0.sessionId, $0) },
                                     uniquingKeysWith: { a, _ in a })
        let tag = snap.host.isRemote ? "（VPS）" : ""

        for item in snap.needsYou where !snap.staleItemBots.contains(item.botName) {
            // 这个 bot 以前没查成功过：这次只建基线。
            guard let old = before.needsYouByBot[item.botName], !old.contains(item.questionKey) else { continue }
            events.append(MonitorEvent(kind: .needsYou, key: "needs:\(key):\(item.questionKey)",
                                       title: "「\(item.botName)」\(tag)等你拍板",
                                       body: item.summary ?? item.title, jump: item.jump, subject: item.botName,
                                       reply: .forItem(item), buttons: NotificationPlan.needsYou(item)))
        }
        for name in before.workingBots.subtracting(now.workingBots) {
            guard let bot = botsByName[name] else { continue }
            // 这条刚结束的回复如果正在等静默检测 / 智能过滤或已被过滤，同步按住 / 静音「刚忙完」，防止噪音或旧话先弹出来。
            let finishedChatIds = before.workingChatIdsByBot[name] ?? []
            let candidates: [UnreadChat]
            if !finishedChatIds.isEmpty {
                candidates = bot.unreadChats.filter { finishedChatIds.contains($0.sessionId) }
            } else if let chatId = bot.lastSaidChatId,
                      let unread = bot.unreadChats.first(where: { $0.sessionId == chatId }) {
                candidates = [unread]
            } else {
                let seen = before.unreadMarkers[name] ?? []
                candidates = bot.unreadChats.filter { !seen.contains($0.marker) }
            }
            var confirmedPick: UnreadChat? = nil
            if !candidates.isEmpty {
                let confirmed = candidates.filter {
                    !pendingUnread.contains($0.marker) && !filteredUnread.contains($0.marker)
                }
                if let latest = confirmed.max(by: { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }) {
                    confirmedPick = latest
                } else {
                    if candidates.contains(where: { pendingUnread.contains($0.marker) }) {
                        now.workingBots.insert(name)
                        if !finishedChatIds.isEmpty { now.workingChatIdsByBot[name] = finishedChatIds }
                        continue
                    }
                    if candidates.allSatisfy({ filteredUnread.contains($0.marker) }) {
                        continue
                    }
                }
            }
            // 正文是哪段聊天说的，点开和回复就去哪段（不用「未读优先」的默认入口，免得回复发进另一段聊天）。
            let saidJump: JumpTarget
            let bodyText: String
            if let pick = confirmedPick {
                saidJump = Self.chatId(pick.jump) != nil
                    ? pick.jump
                    : .botChat(bot: name, chatId: pick.sessionId, host: snap.host, botId: Self.botId(bot.jump))
                bodyText = (pick.fullReply ?? pick.summary).map { Summary.oneLine($0, max: 80) } ?? "去看看它的回复"
            } else {
                saidJump = bot.lastSaid != nil && bot.lastSaidChatId != nil
                    ? .botChat(bot: name, chatId: bot.lastSaidChatId!, host: snap.host, botId: Self.botId(bot.jump)) : bot.jump
                bodyText = bot.lastSaid.map { Summary.oneLine($0, max: 80) } ?? "去看看它的回复"
            }
            events.append(MonitorEvent(kind: .botFinished, key: "botdone:\(key):\(name):\(bot.lastActivity?.timeIntervalSince1970 ?? 0)",
                                       title: "「\(name)」\(tag)刚忙完",
                                       body: bodyText,
                                       jump: saidJump, subject: name,
                                       reply: NotificationReply(target: SendTarget(botName: name, host: snap.host, sessionId: Self.chatId(saidJump))),
                                       buttons: NotificationPlan.chat))
        }
        for sid in before.workingWorkers.subtracting(now.workingWorkers) {
            guard let w = workersById[sid] else { continue }
            let owner = w.botName.map { "「\($0)」的" } ?? ""
            events.append(MonitorEvent(kind: .workerFinished, key: "workerdone:\(key):\(sid):\(w.stateSince?.timeIntervalSince1970 ?? 0)",
                                       title: "\(owner)\(w.role)\(tag)干完了",
                                       body: w.lastSaid.map { Summary.oneLine($0, max: 80) } ?? w.title,
                                       jump: w.jump))
        }
        for bot in snap.bots {
            let seen = before.unreadMarkers[bot.name] ?? []
            let fresh = bot.unreadChats.filter {
                !seen.contains($0.marker) && !pendingUnread.contains($0.marker) && !filteredUnread.contains($0.marker)
            }
            guard let newest = fresh.first else { continue }
            events.append(MonitorEvent(kind: .unread,
                                       key: "unread:\(key):\(bot.name):\(fresh.map(\.marker).sorted().joined(separator: ","))",
                                       title: "「\(bot.name)」\(tag)有新回复",
                                       body: newest.summary ?? "", jump: newest.jump, subject: bot.name,
                                       reply: NotificationReply(target: SendTarget(botName: bot.name, host: snap.host, sessionId: newest.sessionId)),
                                       buttons: NotificationPlan.chat))
        }

        // 同一个 bot 同一轮已有「刚忙完」或「等你拍板」，「有新回复」就不再单独弹。
        let otherBots = Set(events.filter { $0.kind == .botFinished || $0.kind == .needsYou }.map(\.subject))
        events.removeAll { $0.kind == .unread && otherBots.contains($0.subject) }
        // 仍在判定中的新未读不写入已见基线（除非它本来就在基线里，或同轮已由刚忙完/等你拍板通知过）。
        if !pendingUnread.isEmpty {
            for bot in snap.bots where !otherBots.contains(bot.name) {
                let prevSeen = before.unreadMarkers[bot.name] ?? []
                let kept = bot.unreadChats.map(\.marker).filter { m in
                    !pendingUnread.contains(m) || prevSeen.contains(m)
                }
                now.unreadMarkers[bot.name] = Set(kept)
            }
        }
        states[key] = now
        events = events.filter { alreadySent.insert($0.key).inserted }
        return events.sorted { $0.kind > $1.kind }
    }

    static func botId(_ j: JumpTarget) -> String? {
        if case .botChat(_, _, _, let id, _) = j { return id }
        return nil
    }

    static func chatId(_ j: JumpTarget) -> String? {
        if case .botChat(_, let chat, _, _, _) = j { return chat }
        return nil
    }

    /// 这一轮的状态。没查到事项的 bot 沿用上一轮的基线（没有上一轮就不建）。
    static func state(of snap: HostSnapshot, previous: HostState?) -> HostState {
        var s = HostState()
        for b in snap.bots {
            if b.isWorking {
                s.workingBots.insert(b.name)
                if !b.workingChatIds.isEmpty { s.workingChatIdsByBot[b.name] = b.workingChatIds }
            }
            s.unreadMarkers[b.name] = Set(b.unreadChats.map(\.marker))
            for w in b.workers where w.isWorking { s.workingWorkers.insert(w.sessionId) }
            if snap.staleItemBots.contains(b.name) {
                if let old = previous?.needsYouByBot[b.name] { s.needsYouByBot[b.name] = old }
            } else {
                s.needsYouByBot[b.name] = []
            }
        }
        for w in snap.looseWorkers where w.isWorking { s.workingWorkers.insert(w.sessionId) }
        for item in snap.needsYou where !snap.staleItemBots.contains(item.botName) {
            s.needsYouByBot[item.botName, default: []].insert(item.questionKey)
        }
        return s
    }
}
