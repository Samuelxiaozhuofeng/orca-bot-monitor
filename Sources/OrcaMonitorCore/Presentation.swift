import Foundation

/// 把一轮结果整理成面板的三个分区和菜单栏文字。纯函数，方便测试。
public struct PanelModel: Sendable, Equatable {
    /// 🔴 等你拍板 / 有未读
    public struct Attention: Sendable, Identifiable, Hashable {
        public enum Kind: Sendable, Hashable { case needsYou, unread }
        public var id: String
        public var kind: Kind
        /// 等你拍板的那件事的标题；未读回复没有标题。
        public var title: String?
        public var botName: String
        public var host: HostRef
        public var headline: String      // 「等你拍板：xxx」/「有新回复」
        public var summary: String?
        public var jump: JumpTarget
        /// 等你拍板的事项本身（可在面板里直接回答）；未读回复为 nil。
        public var item: NeedsYouItem? = nil
        /// 未读回复卡片当前涵盖的聊天标识（点「标为已读」时一起标掉）；等你拍板为空。
        public var unreadMarkers: [String] = []
        /// 未读回复卡片最新那段聊天的 sessionId（悬停按需读全文、点「回复」预选对话用）；等你拍板为 nil。
        public var unreadSessionId: String? = nil
        /// 未读回复卡片最新那段聊天的名字（来自 worktree ps，主聊天为 nil 或 "Home"）。
        public var unreadChatTitle: String? = nil
        /// 卡片更新时间（浮卡抬头展示用）。
        public var updatedAt: Date? = nil

        /// 展示用的对话名（主对话或非空话题名）。
        public var displayChatTitle: String {
            guard let t = unreadChatTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !t.isEmpty, t != "Home", t != "主聊天" else { return "主对话" }
            return Summary.oneLine(t, max: 40)
        }

        /// 点浮卡「回复」时要预选的对话编号：拍板卡取事项所在对话，未读卡取最新未读对话；nil 表示主对话。
        public var replySessionId: String? {
            switch kind {
            case .needsYou: return item?.chatId
            case .unread: return unreadSessionId
            }
        }
    }

    public var attention: [Attention]
    /// 🟢 正在干活（bot 自己在忙，或名下有工人在忙）
    public var working: [BotStatus]
    /// 不归属任何 bot、但正在干活的工人
    public var looseWorking: [WorkerStatus]
    /// ⚪ 24 小时内活跃过的空闲 bot
    public var recent: [BotStatus]
    /// 更久没动的空闲 bot（折叠）
    public var older: [BotStatus]
    /// 被你归档收起的空闲 bot（折叠；它有新动静会自动回到上面）
    public var archived: [BotStatus]
    /// 最近被智能过滤自动收起的未读回复（面板底部折叠展示，方便主人抽查误判并点击跳转）
    public var filtered: [FilteredUnreadItem] = []
    /// 连不上的远程机器，如「VPS 暂时连不上」
    public var unreachableNotes: [String]
    public var menuTitle: String

    public static let recentWindow: TimeInterval = 24 * 3600

    /// answered：已在面板/通知里回答并发出的问题（`NeedsYouItem.answerKey`）；一件事的问题都答完了，卡片就收起。
    /// readUnread：已在本机标为已读的未读聊天标识（`UnreadChat.marker`）；全部标掉的 bot 不再显示未读卡片。
    /// suppressedUnread：智能过滤判定中（pending）或已判为过滤（filter）的未读聊天标识；与 readUnread 同口径隐藏。
    public static func build(_ snap: MonitorSnapshot, now: Date = Date(), archive: ArchiveBook = ArchiveBook(),
                             answered: Set<String> = [], readUnread: Set<String> = [],
                             suppressedUnread: Set<String> = [],
                             filtered: [FilteredUnreadItem] = []) -> PanelModel {
        let attention = attentionCards(snap, answered: answered, hiddenUnread: readUnread.union(suppressedUnread))
        let bots = snap.allBots

        let working = bots.filter(\.isBusy).sorted { a, b in
            (a.workingSince ?? a.workingWorkers.compactMap(\.stateSince).min() ?? now) <
            (b.workingSince ?? b.workingWorkers.compactMap(\.stateSince).min() ?? now)
        }
        let allIdle = bots.filter { !$0.isBusy }
            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        let idle = allIdle.filter { !archive.hides($0) }
        let archived = allIdle.filter { archive.hides($0) }
        let recent = idle.filter { ($0.lastActivity.map { now.timeIntervalSince($0) } ?? .infinity) <= recentWindow }
        let older = idle.filter { ($0.lastActivity.map { now.timeIntervalSince($0) } ?? .infinity) > recentWindow }

        let notes = snap.hosts.compactMap { h -> String? in
            let name = h.host.isRemote ? (h.host.badge ?? "远程") : "本机 Orca"
            if h.isLoading { return h.reachable ? "\(name) 读取中，先显示上次的结果" : "\(name) 读取中…" }
            if h.isStale { return h.reachable ? "\(name) 这次没读全，先显示上次的结果" : "\(name) 这次没读全，稍后再试" }
            if !h.reachable { return h.host.isRemote ? "\(name) 暂时连不上" : "本机 Orca 暂时连不上（Orca 没开？）" }
            return nil
        }
        let loose = snap.allLooseWorkers.filter(\.isWorking)
        let busyCount = working.count + loose.count
        return PanelModel(attention: attention, working: working, looseWorking: loose, recent: recent,
                          older: older, archived: archived, filtered: filtered, unreachableNotes: notes,
                          menuTitle: menuTitle(busy: busyCount, waiting: attention.count,
                                               localDown: snap.hosts.first { $0.host == .local }?.reachable == false))
    }

    /// 「等你拍板 / 有未读」卡片（面板与刘海动态岛共用同一口径）：没答完的事项在前，然后是没被本机收起的未读。
    /// hiddenUnread：本机已标为已读 ∪ 智能过滤判定中 / 已过滤的未读 marker。
    public static func attentionCards(_ snap: MonitorSnapshot, answered: Set<String>, hiddenUnread: Set<String>) -> [Attention] {
        var attention: [Attention] = []
        for item in snap.allNeedsYou where !(0..<item.askCount).allSatisfy({ answered.contains(item.answerKey($0)) }) {
            attention.append(Attention(id: "item|\(item.id)", kind: .needsYou,
                                       title: Summary.oneLine(item.title, max: 60), botName: item.botName, host: item.host,
                                       headline: "等你拍板：\(Summary.oneLine(item.title, max: 40))",
                                       summary: item.summary, jump: item.jump, item: item,
                                       updatedAt: item.updatedAt))
        }
        for bot in snap.allBots {
            let unread = visibleUnread(for: bot, readUnread: hiddenUnread)
            guard unread.show else { continue }
            let chats = unread.chats
            let summary = (chats.first?.summary ?? (bot.unreadChats.isEmpty ? bot.unreadSummary : nil))
                .map { Summary.oneLine($0, max: 80) }
            attention.append(Attention(id: "unread|\(bot.id)", kind: .unread, title: nil, botName: bot.name, host: bot.host,
                                       headline: chats.count > 1 ? "有 \(chats.count) 段新回复没看" : "有新回复没看",
                                       summary: summary, jump: chats.first?.jump ?? bot.unreadJump,
                                       unreadMarkers: chats.map(\.marker),
                                       unreadSessionId: chats.first?.sessionId,
                                       unreadChatTitle: chats.first?.chatTitle,
                                       updatedAt: chats.first?.updatedAt ?? bot.lastActivity))
        }

        return attention
    }

    /// 只算「几个在干活、几件等你」（给菜单栏用），面板关着时不整理卡片文字也不做排序。
    public static func counts(_ snap: MonitorSnapshot, answered: Set<String> = [],
                              readUnread: Set<String> = [],
                              suppressedUnread: Set<String> = []) -> (busy: Int, waiting: Int) {
        let bots = snap.allBots
        let hiddenUnread = readUnread.union(suppressedUnread)
        let needsYou = snap.allNeedsYou.filter { item in
            !(0..<item.askCount).allSatisfy { answered.contains(item.answerKey($0)) }
        }.count
        let unread = bots.filter { visibleUnread(for: $0, readUnread: hiddenUnread).show }.count
        let busy = bots.filter(\.isBusy).count + snap.allLooseWorkers.filter(\.isWorking).count
        return (busy: busy, waiting: needsYou + unread)
    }

    /// 去掉本机已标为已读的聊天后，这个 bot 是否还有未读以及剩下哪些聊天（`build` 和 `counts` 共用同一口径）。
    private static func visibleUnread(for bot: BotStatus, readUnread: Set<String>) -> (show: Bool, chats: [UnreadChat]) {
        guard bot.hasUnread else { return (false, []) }
        if bot.unreadChats.isEmpty { return (true, []) }
        let remaining = bot.unreadChats.filter { !readUnread.contains($0.marker) }
        return (!remaining.isEmpty, remaining)
    }

    /// 有活时如「🤖 3忙 · 1等你」；全部空闲时只显示「🤖」。
    public static func menuTitle(busy: Int, waiting: Int, localDown: Bool = false) -> String {
        if localDown { return "🤖 ?" }
        var parts: [String] = []
        if busy > 0 { parts.append("\(busy)忙") }
        if waiting > 0 { parts.append("\(waiting)等你") }
        return parts.isEmpty ? "🤖" : "🤖 " + parts.joined(separator: " · ")
    }
}

/// 「归档」记录：只是这个小工具自己记着哪些忙完的 bot 先不看，不动 Orca 里的任何东西。
/// 记下归档那一刻它最后活动的时间；之后它只要有新动静（最后活动时间变新），就自动回到列表里。
public struct ArchiveBook: Sendable, Equatable {
    /// bot 标识 → 归档时它的最后活动时间
    public var stamps: [String: Date]

    public init(stamps: [String: Date] = [:]) { self.stamps = stamps }

    public func hides(_ bot: BotStatus) -> Bool {
        guard let stamp = stamps[bot.id] else { return false }
        return (bot.lastActivity ?? .distantPast) <= stamp
    }

    public mutating func archive(_ bot: BotStatus, now: Date = Date()) {
        stamps[bot.id] = bot.lastActivity ?? now
    }

    public mutating func restore(_ bot: BotStatus) { stamps[bot.id] = nil }

    /// 去掉已经失效的记录（那个 bot 之后又有了新动静）。没读到的 bot 不动，免得机器一时连不上就丢记录。
    public mutating func prune(seen bots: [BotStatus]) {
        for bot in bots where stamps[bot.id] != nil && !hides(bot) { stamps[bot.id] = nil }
    }
}

/// 「标为已读」记录：只在本机记下哪些未读回复已收起，不动 Orca 里的对话。
/// 用 `UnreadChat.marker`（对话 id@最后回复时间）做标识：同一段对话有新回复时 marker 会变，卡片自动重新出现。
/// 按机器分桶保存：完整读到某台机器时清理这台上已失效的记录，不误伤另一台一时连不上的机器。
public struct ReadUnreadBook: Sendable, Equatable {
    /// 机器标识（HostRef.key）→ 被标为已读的 UnreadChat.marker 集合
    public var byHost: [String: Set<String>]

    public init(byHost: [String: Set<String>] = [:]) {
        self.byHost = byHost.filter { !$0.value.isEmpty }
    }

    public init(encoded: [String: [String]]) {
        var map: [String: Set<String>] = [:]
        for (host, list) in encoded {
            let set = Set(list.filter { !$0.isEmpty })
            if !set.isEmpty { map[host] = set }
        }
        self.byHost = map
    }

    /// 供本机偏好保存（UserDefaults）。
    public var encoded: [String: [String]] {
        byHost.mapValues { $0.sorted() }
    }

    /// 全部被标为已读的 marker 集合（传给 `PanelModel.build` / `counts`）。
    public var markers: Set<String> {
        byHost.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    public var isEmpty: Bool { byHost.isEmpty }

    /// 把某台机器上卡片里当前列出的这批未读对话一起标为已读。
    public mutating func markRead(host: HostRef, markers: [String]) {
        let valid = markers.filter { !$0.isEmpty }
        guard !valid.isEmpty else { return }
        byHost[host.key, default: []].formUnion(valid)
    }

    /// 去掉已经失效的记录：完整读到这台机器时，已不在任何未读里的 marker（Orca 里已读、有了新回复等）就删掉。
    /// 没连上、读取中或没读全时不清理，也不动其它机器的记录。
    public mutating func prune(host snap: HostSnapshot) {
        guard snap.reachable, !snap.isLoading, !snap.isStale else { return }
        let key = snap.host.key
        guard var kept = byHost[key], !kept.isEmpty else { return }
        let active = Set(snap.bots.flatMap { $0.unreadChats.map(\.marker) })
        kept.formIntersection(active)
        let next: Set<String>? = kept.isEmpty ? nil : kept
        if byHost[key] != next { byHost[key] = next }
    }
}

/// 「最近刚忙完」每行名字下面那句：这段聊天叫什么 + 它最后说的话。
public enum RecentDetail {
    public static func parts(_ bot: BotStatus) -> (topic: String?, said: String?) {
        (bot.lastTopic, bot.lastSaid.map { Summary.oneLine($0, max: 120) })
    }
}

public enum TimeText {
    /// 「刚刚」「5 分钟」「2 小时」「3 天」
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "不到 1 分钟" }
        if s < 3600 { return "\(s / 60) 分钟" }
        if s < 86400 {
            let h = s / 3600, m = (s % 3600) / 60
            return m > 0 && h < 6 ? "\(h) 小时 \(m) 分" : "\(h) 小时"
        }
        return "\(s / 86400) 天"
    }

    /// 「刚刚」「12 分钟前」「3 小时前」「2 天前」
    public static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "很久以前" }
        let s = now.timeIntervalSince(date)
        if s < 60 { return "刚刚" }
        return duration(s) + "前"
    }
}
