import Foundation
import CoreGraphics

/// 刘海动态岛要显示的全部内容（纯数据、可比较）。
/// 只在菜单栏同一时机重算一份；和上一份相等就不发布、不重画。时长按分钟取整，所以「忙了 8 分」不会每秒变。
/// 排队：等你拍板 > 有未读 > 刚忙完（4 秒）> 正在干活；同类按最早提出先排，不自动轮播。
public struct NotchIsland: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case hidden, busy, decision, unread, justDone }

    /// 展开卡顶部轻页签：只显示当前有内容的类别，优先级 拍板 > 未读 > 在忙 > 刚忙完；
    /// 「派活」固定在最右（不算内容类别，不进 availableTabs / defaultTab）。
    public enum Tab: String, Equatable, Hashable, Sendable, CaseIterable {
        case decision, unread, busy, recent, dispatch
    }

    /// 展开卡里的一页：等你拍板的一个问题（一个事项几个问题就几页，各答各的），或一个机器人的未读回复。
    public struct Page: Equatable, Sendable, Identifiable {
        /// 拍板页 = 回答标识（`NeedsYouItem.answerKey`，和面板、通知同一个）；未读页 = 卡片 id。
        public var id: String
        public var attention: PanelModel.Attention
        /// 拍板页是事项里的第几个问题；未读页为 0。
        public var question: Int

        public init(id: String, attention: PanelModel.Attention, question: Int) {
            self.id = id; self.attention = attention; self.question = question
        }

        public var isDecision: Bool { attention.kind == .needsYou }
        public var item: NeedsYouItem? { attention.item }
        public var decision: Decision? {
            guard let it = item, question < it.decisions.count else { return nil }
            return it.decisions[question]
        }
        /// 刘海下方那一行 / 展开卡里的题干。
        public var questionText: String {
            if let d = decision, !d.prompt.isEmpty { return d.prompt }
            return attention.item?.summary ?? attention.title ?? attention.summary ?? ""
        }
        /// 发给 bot 的整句里引用的题干（和面板 `QuestionBlock.send` 同一写法）。
        public var replyPrompt: String? { decision?.prompt ?? item?.fullText ?? item?.summary }
    }

    public struct Worker: Equatable, Sendable {
        public var role: String
        public var title: String
        public var minutes: Int?
        /// 展开并停在「在忙」页时才填入的简短当前动作；其余时候为 nil。
        public var action: String?
        public init(role: String, title: String, minutes: Int?, action: String? = nil) {
            self.role = role; self.title = title; self.minutes = minutes; self.action = action
        }
    }

    /// 一个在干活的机器人（或不归属任何机器人的工人）。
    public struct Busy: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var host: HostRef
        public var isRemote: Bool
        public var title: String
        public var workers: [Worker]
        /// 已忙多少分钟（向下取整）；不知道何时开始为 nil。
        public var minutes: Int?
        public var jump: JumpTarget
        /// 是否是不归属任何机器人的无主工人（左翼画成一只小虎鲸，而不是大虎鲸；不能原地追加话）。
        public var isLooseWorker: Bool
        /// 数据里能确定的「正在干活的那段对话」编号；无法确定时为 nil（追加话时发到主对话）。
        public var workingSessionId: String?
        /// 展示用的目标对话名（「主对话」或正在干活的那段对话名）。
        public var chatTitle: String
        /// 展开并停在「在忙」页时才填入的「正在：…」一行；收起态或其它页签一律为 nil。
        public var activity: String?
        /// 展开并停在「在忙」页且本轮中途说过话时才填入的「刚说：…」一行；其余时候为 nil。
        public var lastSaid: String?
        public init(id: String, name: String, isRemote: Bool, title: String, workers: [Worker], minutes: Int?,
                    jump: JumpTarget, isLooseWorker: Bool = false, host: HostRef = .local,
                    workingSessionId: String? = nil, chatTitle: String = "主对话",
                    activity: String? = nil, lastSaid: String? = nil) {
            self.id = id; self.name = name; self.isRemote = isRemote; self.title = title
            self.workers = workers; self.minutes = minutes; self.jump = jump; self.isLooseWorker = isLooseWorker
            self.host = host; self.workingSessionId = workingSessionId; self.chatTitle = chatTitle
            self.activity = activity; self.lastSaid = lastSaid
        }
    }

    /// 最近 24 小时内忙完的机器人（未归档，按最近活动倒序，最多 3 条；不新增任何 CLI 读取）。
    public struct Recent: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var host: HostRef
        public var isRemote: Bool { host.isRemote }
        /// 最后说话那段对话的名字（主对话为「主对话」）。
        public var chatTitle: String
        /// 最后说话那段对话的编号；为 nil 时确定不了对话，拦住不发并明说。
        public var sessionId: String?
        /// 供按需读全文缓存用的稳定标识（对话编号 + 最后动静时间）。
        public var readMarker: String?
        /// 它最后说的话（摘要或正文）。
        public var lastSaid: String
        /// 多久以前（如「刚刚」「12 分钟前」）。
        public var agoText: String
        public var jump: JumpTarget

        public init(id: String, name: String, host: HostRef, chatTitle: String, sessionId: String?,
                    lastSaid: String, agoText: String, jump: JumpTarget, readMarker: String? = nil) {
            self.id = id; self.name = name; self.host = host; self.chatTitle = chatTitle
            self.sessionId = sessionId; self.readMarker = readMarker
            self.lastSaid = lastSaid; self.agoText = agoText; self.jump = jump
        }
    }

    public var pages: [Page] = []
    public var busy: [Busy] = []
    /// 刚忙完的机器人名（露面 4 秒）。
    public var justDone: String?
    /// 刚忙完那一位的详情（4 秒内悬停展开直接接话用）。
    public var justDoneDetail: Recent?
    /// 最近 3 个忙完的机器人（只在岛有可见内容时顺带算，空闲隐藏时为空以免产生无用重算/发布）。
    public var recent: [Recent] = []

    public init(pages: [Page] = [], busy: [Busy] = [], justDone: String? = nil,
                justDoneDetail: Recent? = nil, recent: [Recent] = []) {
        self.pages = pages; self.busy = busy; self.justDone = justDone
        self.justDoneDetail = justDoneDetail; self.recent = recent
    }

    public var mode: Mode {
        if let first = pages.first { return first.isDecision ? .decision : .unread }
        if justDone != nil { return .justDone }
        return busy.isEmpty ? .hidden : .busy
    }

    public var decisionPages: [Page] { pages.filter(\.isDecision) }
    public var unreadPages: [Page] { pages.filter { !$0.isDecision } }
    public var decisionCount: Int { decisionPages.count }
    /// 「N 条未读」：没被收起的未读对话总数。
    public var unreadChatCount: Int {
        unreadPages.reduce(0) { $0 + max(1, $1.attention.unreadMarkers.count) }
    }

    /// 展开卡顶部要显示的页签（只显示当前有内容的类别）。
    public var availableTabs: [Tab] {
        var tabs: [Tab] = []
        if !decisionPages.isEmpty { tabs.append(.decision) }
        if !unreadPages.isEmpty { tabs.append(.unread) }
        if !busy.isEmpty { tabs.append(.busy) }
        if !recent.isEmpty || justDone != nil { tabs.append(.recent) }
        return tabs
    }

    /// 悬停展开时默认落在哪一页：刚忙完 4 秒露面展开直接看「刚忙完」，其余按 拍板 > 未读 > 在忙 > 刚忙完。
    public var defaultTab: Tab? {
        if mode == .justDone { return .recent }
        return availableTabs.first
    }

    /// 判断在忙机器人追加话发到哪段对话：
    /// 1) 机器人自身在忙且只有一个在忙对话 → 发那段对话；
    /// 2) 机器人自身在忙且 `workingJump` 指向最新在忙对话的 sessionId → 发那段对话；
    /// 3) 其余情况（例如只有名下工人在忙，或拿不到对话编号）→ 返回 nil，追加话时发到主对话。
    public static func resolveBusyChat(for b: BotStatus) -> (sessionId: String?, chatTitle: String) {
        guard b.isWorking else { return (nil, "主对话") }
        var sid: String?
        if b.workingChatIds.count == 1 {
            sid = b.workingChatIds.first
        } else if case .botChat(_, let cid, _, _, _) = b.workingJump, !cid.isEmpty {
            sid = cid
        }
        guard let sid, !sid.isEmpty else { return (nil, "主对话") }
        let rawSource: String?
        if let mapped = b.workingChatTitles[sid] {
            rawSource = mapped
        } else if b.workingChatTitles.isEmpty && b.workingChatIds.count <= 1 {
            rawSource = b.workingTitles.first
        } else {
            rawSource = nil
        }
        let raw = rawSource?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if let raw, !raw.isEmpty, raw != "主聊天", raw != "Home" {
            title = Summary.oneLine(raw, max: 40)
        } else {
            title = "主对话"
        }
        return (sid, title)
    }

    /// 从这一轮数据整理岛的内容（includeRecent 见下方「最近刚忙完」）。answered / hiddenUnread 与面板同一口径（`PanelModel.attentionCards`）。
    /// snoozed 仅对岛生效（面板拍板卡不受影响）。justDone 只在没有拍板 / 未读要显示时才保留。
    public static func build(_ snap: MonitorSnapshot, now: Date = Date(), answered: Set<String> = [],
                             hiddenUnread: Set<String> = [], justDone: String? = nil,
                             justDoneHost: HostRef? = nil, archive: ArchiveBook = ArchiveBook(),
                             snoozed: Set<String> = [], includeRecent: Bool = false,
                             includeBusyActivity: Bool = false) -> NotchIsland {
        let cards = PanelModel.attentionCards(snap, answered: answered, hiddenUnread: hiddenUnread)
        let earliest: (PanelModel.Attention, PanelModel.Attention) -> Bool = { a, b in
            let x = a.updatedAt ?? .distantFuture, y = b.updatedAt ?? .distantFuture
            return x != y ? x < y : a.id < b.id
        }
        var pages: [Page] = []
        for card in cards.filter({ $0.kind == .needsYou }).sorted(by: earliest) {
            guard let item = card.item else { continue }
            for i in 0..<item.askCount {
                let key = item.answerKey(i)
                if !answered.contains(key) && !snoozed.contains(key) {
                    pages.append(Page(id: key, attention: card, question: i))
                }
            }
        }
        for card in cards.filter({ $0.kind == .unread }).sorted(by: earliest) {
            pages.append(Page(id: card.id, attention: card, question: 0))
        }

        func mins(_ since: Date?) -> Int? { since.map { max(0, Int(now.timeIntervalSince($0) / 60)) } }
        let bots = snap.allBots.filter(\.isBusy).sorted { a, b in
            (a.workingSince ?? a.workingWorkers.compactMap(\.stateSince).min() ?? now) <
            (b.workingSince ?? b.workingWorkers.compactMap(\.stateSince).min() ?? now)
        }
        var busy = bots.map { b in
            let target = resolveBusyChat(for: b)
            let rowTitle: String
            if b.isWorking, target.sessionId != nil {
                rowTitle = Summary.oneLine(target.chatTitle, max: 60)
            } else {
                rowTitle = b.workingTitles.first.map { Summary.oneLine($0, max: 60) } ?? (b.isWorking ? "在干活" : "已交给工人")
            }
            var activityText: String? = nil
            var lastSaidText: String? = nil
            if includeBusyActivity && b.isWorking {
                let live = target.sessionId.flatMap { b.workingActivities[$0] } ?? b.workingActivities.values.first
                activityText = BusyActivity.activityLine(live)
                lastSaidText = BusyActivity.lastSaidLine(live)
            }
            return Busy(id: b.id, name: b.name, isRemote: b.host.isRemote,
                        title: rowTitle,
                        workers: b.workingWorkers.map {
                            Worker(role: $0.role, title: Summary.oneLine($0.title, max: 60), minutes: mins($0.stateSince),
                                   action: includeBusyActivity ? BusyActivity.describe($0.liveActivity) : nil)
                        },
                        minutes: mins(b.workingSince ?? b.workingWorkers.compactMap(\.stateSince).min()),
                        jump: b.busyJump, isLooseWorker: false, host: b.host,
                        workingSessionId: target.sessionId, chatTitle: target.chatTitle,
                        activity: activityText, lastSaid: lastSaidText)
        }
        busy += snap.allLooseWorkers.filter(\.isWorking).map { w in
            Busy(id: w.id, name: w.botName.map { "\($0) 的\(w.role)" } ?? w.role, isRemote: w.host.isRemote,
                 title: Summary.oneLine(w.title, max: 60), workers: [], minutes: mins(w.stateSince), jump: w.jump,
                 isLooseWorker: true, host: w.host,
                 activity: includeBusyActivity ? BusyActivity.activityLine(w.liveActivity) : nil,
                 lastSaid: includeBusyActivity ? BusyActivity.lastSaidLine(w.liveActivity) : nil)
        }

        let activeJustDone = pages.isEmpty ? justDone : nil
        let isVisible = !pages.isEmpty || !busy.isEmpty || activeJustDone != nil

        func makeRecent(_ b: BotStatus) -> Recent {
            let sid = (b.lastSaidChatId?.isEmpty == false) ? b.lastSaidChatId : nil
            let chatTitle = (b.lastTopic?.isEmpty == false) ? b.lastTopic! : "主对话"
            let said = b.lastSaid.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let jump: JumpTarget = sid.map { .botChat(bot: b.name, chatId: $0, host: b.host, botId: b.botId) } ?? b.jump
            let marker: String? = sid.map { s in
                let ts = b.lastActivity.map { String(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? "0"
                return "recent:\(s)@\(ts)"
            }
            return Recent(id: b.id, name: b.name, host: b.host, chatTitle: chatTitle, sessionId: sid,
                          lastSaid: String(said.prefix(600)), agoText: TimeText.ago(b.lastActivity, now: now),
                          jump: jump, readMarker: marker)
        }

        var recent: [Recent] = []
        var justDoneDetail: Recent?
        // includeRecent：空闲主页卡呼出期间也要「最近刚忙完」（平时空闲隐藏不算，免得无用重算 / 发布）。
        if isVisible || includeRecent {
            let recentBots = snap.allBots
                .filter { !$0.isBusy && !archive.hides($0) }
                .filter { ($0.lastActivity.map { now.timeIntervalSince($0) } ?? .infinity) <= PanelModel.recentWindow }
                .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
                .prefix(3)
            recent = recentBots.map(makeRecent)

            if let jd = activeJustDone {
                if let match = snap.allBots.first(where: { $0.name == jd && (justDoneHost == nil || $0.host == justDoneHost) }) {
                    justDoneDetail = makeRecent(match)
                } else {
                    justDoneDetail = Recent(id: "justdone|\(jd)", name: jd, host: justDoneHost ?? .local,
                                            chatTitle: "主对话", sessionId: nil, lastSaid: "", agoText: "刚刚", jump: .appOnly)
                }
            }
        }
        return NotchIsland(pages: pages, busy: busy, justDone: activeJustDone,
                           justDoneDetail: justDoneDetail, recent: recent)
    }
}

/// 两翼上的短文字（越短越好：两翼按定稿做得很窄）。
public enum IslandText {
    /// 右翼极简进度：单个忙「8 分」「2 时」，多个忙「2 忙」。
    public static func busyWing(_ busy: [NotchIsland.Busy]) -> String {
        if busy.count > 1 { return "\(busy.count) 忙" }
        guard let m = busy.first?.minutes else { return busy.isEmpty ? "" : "忙" }
        if m < 1 { return "<1 分" }
        return m < 60 ? "\(m) 分" : "\(m / 60) 时"
    }

    /// 展开后的「忙了 8 分钟」。
    public static func busyLong(_ minutes: Int?) -> String {
        guard let m = minutes else { return "在忙" }
        return "忙了 " + TimeText.duration(TimeInterval(m * 60))
    }

    /// 翻页器 / 角标「1/3」。
    public static func badge(_ index: Int, _ total: Int) -> String { "\(index + 1)/\(total)" }
}

/// 展开卡当前显示哪一页：认页的标识、不认下标，所以后台刷新重排后眼前这一件不变。
public enum IslandPager {
    public struct Resolved: Equatable, Sendable {
        public var page: NotchIsland.Page?
        /// 在 pages 里的位置；页已经不在队列里（被扣住显示）时为 nil。
        public var index: Int?
        public var total: Int
        /// 眼前这一件已不在等你拍板 / 未读里，但因倒数、发送中或有草稿被扣住显示。
        public var orphaned: Bool { page != nil && index == nil }
        public init(page: NotchIsland.Page?, index: Int?, total: Int) {
            self.page = page; self.index = index; self.total = total
        }
    }

    /// selected：上次看的那页 id；held：上次看的那页内容；holding：那页有倒数 / 发送 / 草稿要扣住；
    /// lastIndex：那页上次所在位置（它没了又不用扣住时，顺位显示原位置上的下一件）。
    public static func resolve(pages: [NotchIsland.Page], selected: String?, held: NotchIsland.Page?,
                               holding: Bool, lastIndex: Int) -> Resolved {
        if let selected, let i = pages.firstIndex(where: { $0.id == selected }) {
            return Resolved(page: pages[i], index: i, total: pages.count)
        }
        if holding, let held, held.id == selected {
            return Resolved(page: held, index: nil, total: pages.count)
        }
        guard !pages.isEmpty else { return Resolved(page: nil, index: nil, total: 0) }
        let i = min(max(0, lastIndex), pages.count - 1)
        return Resolved(page: pages[i], index: i, total: pages.count)
    }
}
