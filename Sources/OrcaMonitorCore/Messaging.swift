import Foundation

/// 代主人给 bot 发的话。工具自己不调 AI，只把主人的回答原样转过去，附上是在回答哪件事的哪个问题，
/// 好让 bot 一看就懂并自己把回答记到事项上（Orca 没有「主人回答事项」的命令）。
public enum ReplyText {
    public static func answer(title: String, prompt: String?, answer: String) -> String {
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = Summary.oneLine(title, max: 60)
        guard let prompt, !prompt.isEmpty else { return "关于「\(t)」，我的回答：\(a)" }
        return "关于「\(t)」里的问题「\(Summary.oneLine(prompt, max: 120))」，我的回答：\(a)"
    }
}

/// 发消息出错时给主人看的话。面板提示和系统通知共用这一套判断和文案：
/// - 明确没发出去（发送前的查询出错、Orca 明确拒绝）：标题「没发给…」；
/// - 写命令已经调用过但结果不明（DispatchUncertain）：标题「发给…的结果不明」，原因里写「可能已发出，先去看一眼」。
public enum SendErrorText {
    /// 写命令已调用、结果不明（不能当没发过再发一次）。
    public static func isUncertain(_ error: Error) -> Bool { error is DispatchUncertain }

    public static func headline(bot: String, uncertain: Bool) -> String {
        uncertain ? "发给「\(bot)」的结果不明" : "没发给「\(bot)」"
    }

    public static func describe(_ error: Error) -> String {
        switch error {
        case CLIError.timedOut:
            // 只会出现在写命令之前（查主对话、查 bot 平时的 agent）：写命令超时会变成 DispatchUncertain。
            return "没发：等 Orca 回应超时了，这句还没发出去，可以直接重试"
        case CLIError.notFound: return "没发：找不到 Orca 的命令行工具"
        case CLIError.failed: return "没发：Orca 没有回应（Orca 开着吗？）"
        case CLIError.botNotFound: return "没发：Orca 里找不到这个 bot 了"
        case SendError.noHomeChat: return "没发：找不到这个 bot 的主聊天"
        case SendError.noHome: return "没发：不知道这个 bot 的主页在哪，开不了新对话"
        case SendError.noAgent: return "没发：不知道这个 bot 平时用哪个大脑，开不了新对话"
        case let u as DispatchUncertain:
            let what = u.launch ? "新对话可能已经开出来了" : "可能已发出"
            if u.expired { return "结果不明：Orca 已经查不到上次那次的回执，\(what)，先去 Orca 看一眼；确实没有的话改一下这句话再发" }
            if u.replay == nil { return "结果不明，\(what)，先去 Orca 看一眼" }
            return "结果不明，\(what)，先去 Orca 看一眼；确认没有再按回车（只会原样重放那一次，不会多\(u.launch ? "开" : "发")）"
        case CLIError.orcaError(let m):
            if m.contains("No agent") { return "没发：Orca 里找不到这段聊天了（可能已关闭）" }
            return "没发：Orca 说 \(m.prefix(80))"
        default: return "没发：" + "\(error)".prefix(100)
        }
    }
}

public enum SendError: Error, Sendable {
    case noHomeChat
    /// 不知道这个 bot 的主页文件夹 / 平时用的 agent，开不了新对话。
    case noHome, noAgent
}

/// 给 bot 的聊天发消息（唯一的写操作）。忙的 bot 会把消息排在手头的活后面，不打断它（不用 --now）。
public actor MessageSender {
    let runner: CommandRunning
    let timeout: TimeInterval

    public init(runner: CommandRunning = OrcaCLI(), timeout: TimeInterval = 20) {
        self.runner = runner; self.timeout = timeout
    }

    func env(_ host: HostRef) -> [String] { host.environmentArg.map { ["--environment", $0] } ?? [] }

    /// bot 的主聊天：`bot chats --bot <名> --json` 里标为 home 的那段。每次发都现查，不用长期缓存
    /// （主对话会换，旧缓存会把话发进旧主对话）。
    public func homeChat(bot: String, host: HostRef) async throws -> String {
        let data = try await runner.run(["bot", "chats", "--bot", bot, "--json"] + env(host), timeout: timeout)
        guard let id = try OrcaParser.parseHomeChat(data) else { throw SendError.noHomeChat }
        return id
    }

    /// 发一条消息（面板拍板、通知上的回复）。正文用 `--text=` 的写法，免得以「-」开头的话被当成命令参数。
    /// 写命令已调用但结果不明时抛 DispatchUncertain（提示「结果不明，可能已发出」）。
    public func send(_ text: String, to target: SendTarget) async throws {
        let sid: String
        if let s = target.sessionId { sid = s } else { sid = try await homeChat(bot: target.botName, host: target.host) }
        _ = try await write(text, sessionId: sid, host: target.host, replaying: nil)
    }
}

/// 待发的回复。面板里点了选项先倒数几秒（可撤销），到点才发；同一个问题同时只会有一条在路上，发出后不能再发。
public struct Outbox: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case counting(until: Date)
        case sending
        case sent(at: Date)
        case failed(String)
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: String { key }
        public var key: String
        /// 主人选的或写的那句（界面上显示）。
        public var answer: String
        /// 真正发给 bot 的整句话。
        public var message: String
        public var target: SendTarget
        public var phase: Phase
        /// 从通知上发的（出错时用通知告诉主人）。
        public var fromNotification: Bool
        /// 这一条发出后一并算答过的其它问题（多问题事项在通知上一次写完）。
        public var alsoAnswers: [String] = []
        /// 面板里有对应卡片、可以在那里重试。
        public var panelRetry: Bool = false
    }

    public private(set) var entries: [String: Entry] = [:]
    public init() {}

    /// 这个问题的那条（也包括被别的回答一并答掉的情况）。
    public func entry(_ key: String) -> Entry? {
        entries[key] ?? entries.values.first { $0.alsoAnswers.contains(key) }
    }

    /// 排一条回复。这个问题已经在倒数、在发或已发出时不理会（防连点、防重复）；之前发失败的可以重来。
    @discardableResult
    public mutating func schedule(key: String, answer: String, message: String, target: SendTarget,
                                  now: Date, delay: TimeInterval, fromNotification: Bool = false,
                                  alsoAnswers: [String] = [], panelRetry: Bool = false) -> Bool {
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return false }
        let covers = Set([key] + alsoAnswers)
        for k in covers {
            if let e = entry(k), !e.isFailed { return false }
        }
        // 之前发失败、又涉及这些问题的旧记录作废，免得之后被重试再发一遍。
        for (k, e) in entries where e.isFailed && !covers.isDisjoint(with: [e.key] + e.alsoAnswers) {
            entries[k] = nil
        }
        entries[key] = Entry(key: key, answer: a, message: message, target: target,
                             phase: .counting(until: now.addingTimeInterval(delay)), fromNotification: fromNotification,
                             alsoAnswers: alsoAnswers, panelRetry: panelRetry)
        return true
    }

    /// 撤销：只在倒数期间有效。
    @discardableResult
    public mutating func undo(_ key: String) -> Bool {
        guard case .counting = entries[key]?.phase else { return false }
        entries[key] = nil
        return true
    }

    /// 倒数到点的，转成「正在发」并交出去发送。每条只会交出一次。
    public mutating func takeDue(now: Date) -> [Entry] {
        var due: [Entry] = []
        for (k, e) in entries {
            if case .counting(let until) = e.phase, until <= now {
                entries[k]!.phase = .sending
                due.append(entries[k]!)
            }
        }
        return due
    }

    public mutating func finish(_ key: String, error: String?, now: Date) {
        guard case .sending = entries[key]?.phase else { return }
        entries[key]!.phase = error.map { .failed($0) } ?? .sent(at: now)
    }

    /// 发失败后重试：直接再发一次（不再倒数）。传的是被一并回答的那题时，重试覆盖它的那条记录。
    public mutating func retry(_ key: String) -> Entry? {
        guard let e = entry(key), e.isFailed else { return nil }
        entries[e.key]!.phase = .sending
        return entries[e.key]
    }

    /// 已发出超过 `linger` 秒的回答：对应的问题在面板上收起。
    public func answered(now: Date, linger: TimeInterval) -> Set<String> {
        Set(entries.values.flatMap { e -> [String] in
            if case .sent(let at) = e.phase, now.timeIntervalSince(at) >= linger { return [e.key] + e.alsoAnswers }
            return []
        })
    }
}

extension Outbox.Entry {
    public var isFailed: Bool { if case .failed = phase { return true }; return false }
}

/// 通知上的按钮。
public enum NotificationButton: Hashable, Sendable {
    /// 直接选第 index 个选项。
    case option(index: Int, title: String)
    /// 弹输入框自己写。
    case reply(title: String)
    case open
    case snooze
}

public enum NotificationPlan {
    /// 系统通知「选项」菜单里最多放几个按钮（保守取值）。
    public static let maxButtons = 5
    public static let maxLabel = 22

    /// 等你拍板：选项（推荐项加标记、过长截断）+「自己写回复」+「30 分钟后再提醒」；按钮放不下时先砍选项，「自己写回复」总在。
    /// 一个事项同时问了几个问题时不放选项（点哪个都说不清回答的是哪个），只留自己写。
    public static func needsYou(_ item: NeedsYouItem) -> [NotificationButton] {
        var buttons: [NotificationButton] = []
        if item.decisions.count == 1 {
            let room = maxButtons - 2
            for (i, o) in item.decisions[0].options.prefix(room).enumerated() {
                buttons.append(.option(index: i, title: label(o)))
            }
        }
        return buttons + [.reply(title: "自己写回复…"), .snooze]
    }

    /// 刚忙完 / 新未读：回复、在 Orca 里打开、30 分钟后再提醒。
    public static let chat: [NotificationButton] = [.reply(title: "回复…"), .open, .snooze]

    static func label(_ o: Decision.Option) -> String {
        let tail = o.recommended ? "（推荐）" : ""
        let room = maxLabel - tail.count
        let base = o.label.count > room ? String(o.label.prefix(room - 1)) + "…" : o.label
        return base + tail
    }
}

/// 通知里带着的「回复要发去哪、在回答什么」。存进通知的 userInfo，点按钮时取回。
public struct NotificationReply: Hashable, Sendable {
    public var target: SendTarget
    /// 事项标题（新回复/忙完的通知没有）。
    public var title: String?
    /// 只有一个问题时的问题原文与选项。
    public var prompt: String?
    public var options: [String]
    /// 回答记在哪个问题上（和面板卡片共用，防止两边各发一次）。
    public var answerKey: String?
    /// 这件事所有问题的回答标识（多问题事项在通知上一次写完时，全部算答过）；不是事项为空。
    public var itemKeys: [String]

    public init(target: SendTarget, title: String? = nil, prompt: String? = nil, options: [String] = [],
                answerKey: String? = nil, itemKeys: [String] = []) {
        self.target = target; self.title = title; self.prompt = prompt; self.options = options; self.answerKey = answerKey
        self.itemKeys = itemKeys
    }

    public static func forItem(_ item: NeedsYouItem) -> NotificationReply {
        let single = item.decisions.count == 1 ? item.decisions[0] : nil
        return NotificationReply(target: item.replyTarget, title: item.title,
                                 prompt: single?.prompt ?? (item.decisions.isEmpty ? item.fullText.map { Summary.oneLine($0, max: 120) } : nil),
                                 options: single?.options.map(\.label) ?? [],
                                 answerKey: item.decisions.count <= 1 ? item.answerKey(0) : nil,
                                 itemKeys: (0..<item.askCount).map(item.answerKey))
    }

    /// 真正发出去的话：回答事项时带上标题和问题；普通聊天原样发。
    public func message(for answer: String) -> String {
        guard let title else { return answer.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ReplyText.answer(title: title, prompt: prompt, answer: answer)
    }

    public func encode() -> [String: String] {
        var d = ["r.bot": target.botName, "r.env": target.host.environmentArg ?? "", "r.sid": target.sessionId ?? "",
                 "r.title": title ?? "", "r.prompt": prompt ?? "", "r.key": answerKey ?? "",
                 "r.n": String(options.count), "r.keys": itemKeys.joined(separator: Self.sep)]
        for (i, o) in options.enumerated() { d["r.o\(i)"] = o }
        return d
    }

    public static func decode(_ info: [AnyHashable: Any]) -> NotificationReply? {
        let s = { (k: String) -> String? in (info[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let bot = s("r.bot") else { return nil }
        let host: HostRef = s("r.env").map { .remote($0) } ?? .local
        let n = Int(s("r.n") ?? "") ?? 0
        return NotificationReply(target: SendTarget(botName: bot, host: host, sessionId: s("r.sid")),
                                 title: s("r.title"), prompt: s("r.prompt"),
                                 options: (0..<n).compactMap { s("r.o\($0)") }, answerKey: s("r.key"),
                                 itemKeys: s("r.keys")?.components(separatedBy: sep) ?? [])
    }

    static let sep = "\u{1F}"
}

/// 通知上点了选项或写了回复之后怎么办（纯判断，方便测试）。
public enum NotificationAnswer {
    public enum Plan: Equatable {
        /// 发：用哪个回答标识、一并算答过哪些、发什么、发给谁、面板里能不能重试。
        case send(key: String, alsoAnswers: [String], message: String, target: SendTarget, panelRetry: Bool)
        /// 不发，并用一条小通知说明原因。
        case skip(note: String)
    }

    public static let goneNote = "这个问题已经不在等你拍板里了，没有发"
    public static let notLoadedNote = "还没读到最新的等你拍板，为免重复回答，这次没有发；稍后在面板里回答"
    public static let alreadyNote = "这个问题已经回答过了，没有再发"

    /// 回答事项前先核对：问题还在当前的等你拍板里（openItems 为这台机器当前的事项；nil = 还没读到；
    /// staleBots 为这一轮没查到事项的 bot 名，它们的问题找不到也只算「还没读到」）。
    public static func plan(_ reply: NotificationReply, text: String, openItems: [NeedsYouItem]?,
                            staleBots: Set<String> = [], freshId: String) -> Plan {
        let message = reply.message(for: text)
        guard !reply.itemKeys.isEmpty else {
            return .send(key: "notif:\(freshId)", alsoAnswers: [], message: message, target: reply.target, panelRetry: false)
        }
        guard let openItems else { return .skip(note: notLoadedNote) }
        let open = Set(openItems.flatMap { it in (0..<it.askCount).map(it.answerKey) })
        let key = reply.answerKey ?? reply.itemKeys[0]
        guard open.contains(key) else {
            return .skip(note: staleBots.contains(reply.target.botName) ? notLoadedNote : goneNote)
        }
        return .send(key: key, alsoAnswers: reply.answerKey == nil ? reply.itemKeys.filter { $0 != key } : [],
                     message: message, target: reply.target, panelRetry: true)
    }

    /// 通知上发的回答没发出去时的提示：面板里有卡片才叫主人去面板重试，否则带上没发出去的原话。
    public static func failureNote(_ e: Outbox.Entry, error: String, uncertain: Bool = false) -> (title: String, body: String) {
        let title = SendErrorText.headline(bot: e.target.botName, uncertain: uncertain)
        if e.panelRetry && !uncertain { return (title, "\(error)（可以在面板里重试）") }
        return (title, "\(error)。\(uncertain ? "原话" : "没发出去的话")：「\(Summary.oneLine(e.answer, max: 60))」")
    }

    /// 通知中心里还没弹的「稍后提醒」：所属问题已经不在等你拍板里的，撤掉。只看已读到的机器（loadedHosts 为 HostRef.key），
    /// 并跳过这一轮没查到事项的 bot（staleBots 为「HostRef.key|bot 名」）。
    public static func staleReminders(pending: [(id: String, bot: String, keys: [String])], openItems: [NeedsYouItem],
                                      loadedHosts: Set<String>, staleBots: Set<String>) -> [String] {
        let open = Set(openItems.flatMap { it in (0..<it.askCount).map(it.answerKey) })
        return pending.compactMap { p in
            guard let first = p.keys.first, let host = first.split(separator: "|").first.map(String.init),
                  loadedHosts.contains(host), !staleBots.contains("\(host)|\(p.bot)") else { return nil }
            return p.keys.contains(where: open.contains) ? nil : p.id
        }
    }

    /// 答掉一些问题后要撤的「稍后提醒」：它涉及的问题全都答过了才撤（多问题事项只答一题时保留）。
    public static func remindersToDrop(pending: [(id: String, bot: String, keys: [String])], answered: Set<String>) -> [String] {
        pending.filter { !$0.keys.isEmpty && $0.keys.allSatisfy(answered.contains) }.map(\.id)
    }
}
