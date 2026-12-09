import Foundation
import CoreGraphics

/// 刘海动态岛要显示的全部内容（纯数据、可比较）。
/// 只在菜单栏同一时机重算一份；和上一份相等就不发布、不重画。时长按分钟取整，所以「忙了 8 分」不会每秒变。
/// 排队：等你拍板 > 有未读 > 刚忙完（4 秒）> 正在干活；同类按最早提出先排，不自动轮播。
public struct NotchIsland: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case hidden, busy, decision, unread, justDone }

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
        public init(role: String, title: String, minutes: Int?) { self.role = role; self.title = title; self.minutes = minutes }
    }

    /// 一个在干活的机器人（或不归属任何机器人的工人）。
    public struct Busy: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var isRemote: Bool
        public var title: String
        public var workers: [Worker]
        /// 已忙多少分钟（向下取整）；不知道何时开始为 nil。
        public var minutes: Int?
        public var jump: JumpTarget
        /// 是否是不归属任何机器人的无主工人（左翼画成一只小虎鲸，而不是大虎鲸）。
        public var isLooseWorker: Bool
        public init(id: String, name: String, isRemote: Bool, title: String, workers: [Worker], minutes: Int?,
                    jump: JumpTarget, isLooseWorker: Bool = false) {
            self.id = id; self.name = name; self.isRemote = isRemote; self.title = title
            self.workers = workers; self.minutes = minutes; self.jump = jump; self.isLooseWorker = isLooseWorker
        }
    }

    public var pages: [Page] = []
    public var busy: [Busy] = []
    /// 刚忙完的机器人名（露面 4 秒）。
    public var justDone: String?

    public init(pages: [Page] = [], busy: [Busy] = [], justDone: String? = nil) {
        self.pages = pages; self.busy = busy; self.justDone = justDone
    }

    public var mode: Mode {
        if let first = pages.first { return first.isDecision ? .decision : .unread }
        if justDone != nil { return .justDone }
        return busy.isEmpty ? .hidden : .busy
    }

    public var decisionCount: Int { pages.filter(\.isDecision).count }
    /// 「N 条未读」：没被收起的未读对话总数。
    public var unreadChatCount: Int {
        pages.filter { !$0.isDecision }.reduce(0) { $0 + max(1, $1.attention.unreadMarkers.count) }
    }

    /// 从这一轮数据整理岛的内容。answered / hiddenUnread 与面板同一口径（`PanelModel.attentionCards`）。
    /// justDone 只在没有拍板 / 未读要显示时才保留。
    public static func build(_ snap: MonitorSnapshot, now: Date = Date(), answered: Set<String> = [],
                             hiddenUnread: Set<String> = [], justDone: String? = nil) -> NotchIsland {
        let cards = PanelModel.attentionCards(snap, answered: answered, hiddenUnread: hiddenUnread)
        let earliest: (PanelModel.Attention, PanelModel.Attention) -> Bool = { a, b in
            let x = a.updatedAt ?? .distantFuture, y = b.updatedAt ?? .distantFuture
            return x != y ? x < y : a.id < b.id
        }
        var pages: [Page] = []
        for card in cards.filter({ $0.kind == .needsYou }).sorted(by: earliest) {
            guard let item = card.item else { continue }
            for i in 0..<item.askCount where !answered.contains(item.answerKey(i)) {
                pages.append(Page(id: item.answerKey(i), attention: card, question: i))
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
            Busy(id: b.id, name: b.name, isRemote: b.host.isRemote,
                 title: b.workingTitles.first.map { Summary.oneLine($0, max: 60) } ?? (b.isWorking ? "在干活" : "已交给工人"),
                 workers: b.workingWorkers.map { Worker(role: $0.role, title: Summary.oneLine($0.title, max: 60), minutes: mins($0.stateSince)) },
                 minutes: mins(b.workingSince ?? b.workingWorkers.compactMap(\.stateSince).min()),
                 jump: b.busyJump)
        }
        busy += snap.allLooseWorkers.filter(\.isWorking).map { w in
            Busy(id: w.id, name: w.botName.map { "\($0) 的\(w.role)" } ?? w.role, isRemote: w.host.isRemote,
                 title: Summary.oneLine(w.title, max: 60), workers: [], minutes: mins(w.stateSince), jump: w.jump,
                 isLooseWorker: true)
        }
        return NotchIsland(pages: pages, busy: busy, justDone: pages.isEmpty ? justDone : nil)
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

/// 收起态「正在干活」左翼的一群虎鲸（纯函数，视图只照着画）：
/// 每个在忙机器人一只大虎鲸、名下工人紧跟其后画更小的，无主工人各算一只小的；
/// 最多画 4 组（各自名下工人最多画 2 只），可用宽度不够时自动少画，把余数并进末尾「+N」，整组后保留一个静止绿点。
public struct IslandBusyFlock: Equatable, Sendable {
    public enum Orca: Equatable, Sendable {
        case bot
        case worker
    }

    public struct Item: Equatable, Sendable {
        public var kind: Orca
        /// 是否紧跟在所属机器人后面的工人（间距更紧，一眼看出归属）。
        public var attached: Bool
        public init(kind: Orca, attached: Bool = false) {
            self.kind = kind; self.attached = attached
        }
    }

    public var items: [Item]
    /// 未画出来的余数；大于 0 时末尾显示「+N」。
    public var overflow: Int

    public init(items: [Item] = [], overflow: Int = 0) {
        self.items = items; self.overflow = overflow
    }

    public static let maxEntries = 4
    public static let maxWorkersPerBot = 2
    public static let botSize: CGFloat = 15
    public static let workerSize: CGFloat = 10
    public static let workerGap: CGFloat = 1.5
    public static let groupGap: CGFloat = 3.5
    public static let overflowGap: CGFloat = 3.5
    public static let dotGap: CGFloat = 6
    public static let dotSize: CGFloat = 6.5

    /// 末尾「+N」文字预留宽度（11pt semibold monospacedDigit）。
    public static func overflowTextWidth(_ n: Int) -> CGFloat {
        guard n > 0 else { return 0 }
        return ceil(7.5 + CGFloat(String(n).count) * 7.5)
    }

    /// 整组虎鲸 + 可选「+N」+ 末尾绿点的渲染宽度。
    public static func contentWidth(items: [Item], overflow: Int) -> CGFloat {
        guard !items.isEmpty || overflow > 0 else { return 0 }
        var w: CGFloat = 0
        for (i, item) in items.enumerated() {
            if i > 0 { w += item.attached ? workerGap : groupGap }
            w += item.kind == .bot ? botSize : workerSize
        }
        if overflow > 0 {
            if !items.isEmpty { w += overflowGap }
            w += overflowTextWidth(overflow)
        }
        w += dotGap + dotSize
        return w
    }

    public var contentWidth: CGFloat { Self.contentWidth(items: items, overflow: overflow) }

    /// 按忙列表与左翼可用内容宽度算出要画的虎鲸序列和「+N」。
    public static func build(_ busy: [NotchIsland.Busy], maxContentWidth: CGFloat? = nil) -> IslandBusyFlock {
        let total = busy.reduce(0) { $0 + ($1.isLooseWorker ? 1 : 1 + $1.workers.count) }
        guard total > 0 else { return IslandBusyFlock() }

        var items: [Item] = []
        for b in busy.prefix(maxEntries) {
            if b.isLooseWorker {
                items.append(Item(kind: .worker, attached: false))
            } else {
                items.append(Item(kind: .bot, attached: false))
                for _ in 0..<min(b.workers.count, maxWorkersPerBot) {
                    items.append(Item(kind: .worker, attached: true))
                }
            }
        }

        if let maxW = maxContentWidth {
            let initialW = contentWidth(items: items, overflow: total - items.count)
            if initialW > maxW {
                var candidate = items
                var best = items
                var bestW = initialW
                while candidate.count > 1 {
                    candidate.removeLast()
                    let w = contentWidth(items: candidate, overflow: total - candidate.count)
                    if w <= maxW {
                        best = candidate
                        bestW = w
                        break
                    }
                    if w < bestW {
                        best = candidate
                        bestW = w
                    }
                }
                items = best
            }
        }

        return IslandBusyFlock(items: items, overflow: total - items.count)
    }
}

/// 岛的尺寸与位置（纯几何，方便单测）。尺寸来自主人定稿原型（原型刘海 152pt 宽）：
/// 其余状态两翼宽度固定、对称贴刘海；收起态「正在干活」左翼随虎鲸只数紧凑增长、不得超出刘海左侧可用区域；外接屏用独立胶囊。
public enum IslandGeometry {
    public enum Screen: Equatable, Sendable {
        /// 有刘海的内建屏：刘海在屏幕上的位置（左下角原点，屏幕坐标），以及屏幕给刘海左侧留的可用宽度。
        case notch(CGRect, leftSpace: CGFloat)
        /// 没有刘海：主屏整块区域。
        case external(CGRect)
    }

    /// 收起态的尺寸与两翼分配（刘海屏左翼可能略宽于右翼，窗口按两翼严格对齐硬件刘海）。
    public struct Placement: Equatable, Sendable {
        public var size: CGSize
        public var leftWing: CGFloat
        public var rightWing: CGFloat
        public var flock: IslandBusyFlock
        public init(size: CGSize, leftWing: CGFloat = 0, rightWing: CGFloat = 0, flock: IslandBusyFlock = IslandBusyFlock()) {
            self.size = size; self.leftWing = leftWing; self.rightWing = rightWing; self.flock = flock
        }
    }

    public static let prototypeNotchWidth: CGFloat = 152
    public static let expandedWidth: CGFloat = 420
    public static let bannerHeight: CGFloat = 28
    public static let capsuleHeight: CGFloat = 26
    public static let capsuleTopGap: CGFloat = 3
    public static let wingPadding: CGFloat = 12
    public static let externalPadding: CGFloat = 11

    /// 原型里各状态收起时的整体宽度（刘海屏 / 外接屏）。
    static func prototypeWidth(_ mode: NotchIsland.Mode, multiBusy: Bool, external: Bool) -> CGFloat {
        switch mode {
        case .hidden: return 0
        case .busy: return external ? (multiBusy ? 136 : 128) : (multiBusy ? 262 : 254)
        case .decision: return external ? 320 : 408
        case .unread: return external ? 216 : 356
        case .justDone: return external ? 218 : 360   // 原型 344：四个字的机器人名放不下，加宽 16pt
        }
    }

    public static func wingsHeight(_ screen: Screen) -> CGFloat {
        if case .notch(let r, _) = screen { return max(24, r.height) }
        return capsuleHeight
    }

    /// 两翼中间留给刘海的空位（外接屏只留一点间隔）。
    public static func notchGap(_ screen: Screen) -> CGFloat {
        if case .notch(let r, _) = screen { return r.width + 4 }
        return 14
    }

    public static func collapsedLayout(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> Placement {
        guard mode != .hidden else { return Placement(size: .zero) }
        let multi = busy.count > 1
        let h = wingsHeight(screen) + (mode == .decision ? bannerHeight : 0)
        switch screen {
        case .notch(let r, let leftSpace):
            let baseWing = (prototypeWidth(mode, multiBusy: multi, external: false) - prototypeNotchWidth) / 2
            guard mode == .busy else {
                return Placement(size: CGSize(width: r.width + baseWing * 2, height: h),
                                 leftWing: baseWing, rightWing: baseWing)
            }
            let maxLeft = max(0, floor(leftSpace))
            let maxContent = max(0, maxLeft - wingPadding - 2)
            let flock = IslandBusyFlock.build(busy, maxContentWidth: maxContent)
            let neededLeft = flock.contentWidth > 0 ? ceil(wingPadding + flock.contentWidth + 2) : baseWing
            let leftWing = min(maxLeft, max(baseWing, neededLeft))
            return Placement(size: CGSize(width: r.width + leftWing + baseWing, height: h),
                             leftWing: leftWing, rightWing: baseWing, flock: flock)
        case .external(let s):
            let baseW = prototypeWidth(mode, multiBusy: multi, external: true)
            guard mode == .busy else {
                return Placement(size: CGSize(width: baseW, height: h))
            }
            let maxCapsule = s.width > 0 ? min(expandedWidth, max(0, floor(s.width - 24))) : expandedWidth
            let rightBudget: CGFloat = multi ? 44 : 40
            let overhead = externalPadding * 2 + notchGap(screen) + rightBudget
            let flock = IslandBusyFlock.build(busy, maxContentWidth: max(0, maxCapsule - overhead))
            let neededW = flock.contentWidth > 0 ? ceil(flock.contentWidth + overhead) : baseW
            let w = min(maxCapsule, max(baseW, neededW))
            return Placement(size: CGSize(width: w, height: h), flock: flock)
        }
    }

    public static func collapsedSize(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> CGSize {
        collapsedLayout(mode, busy: busy, screen: screen).size
    }

    /// 悬停展开后的宽度：420pt；以刘海（或屏幕）为中心，至少完整覆盖收起态的左右两翼（避免鼠标停在最外侧虎鲸上展开后脱出窗口）。
    public static func expandedWidth(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> CGFloat {
        let c = collapsedLayout(mode, busy: busy, screen: screen)
        if case .notch(let r, _) = screen {
            return ceil(max(expandedWidth, r.width + max(c.leftWing, c.rightWing) * 2))
        }
        return max(expandedWidth, c.size.width)
    }

    /// 窗口位置：刘海屏顶边齐平、按左翼宽度严格对齐硬件刘海（对称或未传 leftWing 时以刘海为中心）；外接屏在顶部正中、离顶边 3pt。
    public static func frame(size: CGSize, leftWing: CGFloat? = nil, screen: Screen) -> CGRect {
        switch screen {
        case .notch(let r, _):
            let x = leftWing.map { (r.minX - $0).rounded() } ?? (r.midX - size.width / 2).rounded()
            return CGRect(x: x, y: r.maxY - size.height, width: size.width, height: size.height)
        case .external(let s):
            return CGRect(x: (s.midX - size.width / 2).rounded(), y: s.maxY - capsuleTopGap - size.height,
                          width: size.width, height: size.height)
        }
    }

    /// 刘海宽度为 0 时（没刘海）退成外接屏胶囊。
    public static func screen(frame: CGRect, safeTop: CGFloat, leftAreaWidth: CGFloat?, rightAreaWidth: CGFloat?) -> Screen {
        guard safeTop > 0, let l = leftAreaWidth, let r = rightAreaWidth else { return .external(frame) }
        let w = frame.width - l - r
        guard w > 0 else { return .external(frame) }
        return .notch(CGRect(x: frame.minX + l, y: frame.maxY - safeTop, width: w, height: safeTop), leftSpace: l)
    }
}
