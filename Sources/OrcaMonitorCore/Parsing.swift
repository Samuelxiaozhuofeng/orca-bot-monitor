import Foundation

/// 把 orca CLI 的 `--json` 输出解析成模型。只读取我们需要的字段，未知字段一律忽略。
public enum OrcaParser {
    typealias JSON = [String: Any]

    /// 解开 `{ ok, result, error }` 信封。
    static func unwrap(_ data: Data) throws -> JSON {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data) } catch {
            throw CLIError.badOutput(String(data: data, encoding: .utf8) ?? "")
        }
        guard let env = obj as? JSON else { throw CLIError.badOutput("不是对象") }
        if let ok = env["ok"] as? Bool, ok == false {
            let msg = (env["error"] as? JSON)?["message"] as? String ?? "orca 返回失败"
            if msg.hasPrefix("No bot named") { throw CLIError.botNotFound(msg) }
            throw CLIError.orcaError(msg)
        }
        guard let result = env["result"] as? JSON else { throw CLIError.badOutput("缺少 result") }
        return result
    }

    static func date(_ v: Any?) -> Date? {
        guard let n = (v as? NSNumber)?.doubleValue, n > 0 else { return nil }
        return Date(timeIntervalSince1970: n / 1000)
    }

    static func text(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: - worktree ps

    public struct PSResult: Sendable {
        public var bots: [BotStatus]
        public var looseWorkers: [WorkerStatus]
        /// ps 里提到但本页没覆盖的远程环境名（来自 hostScope 的 `--environment xxx`）。
        public var remoteEnvironments: [String]
        /// 这一页没列全（行数被截断）以及总行数。
        public var truncated: Bool = false
        public var totalCount: Int = 0
    }

    /// `bot list --json`：bot 名 → id。现在的 `worktree ps` 不再带 bot id，点击跳转的 `orca://bot/<id>` 全靠它。
    public static func parseBotIds(_ data: Data) throws -> [String: String] {
        // 结构不全就算没查到（抛错，调用方沿用上次的 id），免得残表把能用的链接清掉；合法的空列表照常返回。
        guard let bots = try unwrap(data)["bots"] as? [JSON] else { throw CLIError.badOutput("bot list 缺少 bots") }
        var out: [String: String] = [:]
        // 本机的列表里也会列出已配对服务器上的 bot（带 server），那些 id 归那台机器，不能算本机的。
        for b in bots where b["server"] == nil || b["server"] is NSNull {
            guard let n = text(b["name"]), let id = text(b["id"]) else { throw CLIError.badOutput("bot list 条目缺 name/id") }
            out[n] = id
        }
        return out
    }

    public static func parsePS(_ data: Data, host: HostRef) throws -> PSResult {
        let result = try unwrap(data)
        let worktrees = result["worktrees"] as? [JSON] ?? []

        var bots: [String: BotStatus] = [:]
        var order: [String] = []
        func ensureBot(_ name: String) {
            if bots[name] == nil {
                bots[name] = BotStatus(name: name, host: host)
                order.append(name)
            }
        }
        // 所有 bot（包括本页没有工作区的）。远程 bot 由它自己那台机器的 ps 负责。
        var botIds: [String: String] = [:]
        for b in result["otherBots"] as? [JSON] ?? [] where b["server"] == nil {
            if let n = text(b["name"]) {
                ensureBot(n)
                botIds[n] = text(b["id"])
            }
        }

        var loose: [WorkerStatus] = []
        // 每个 bot 用来决定「点击跳到哪个聊天」的候选：(优先级, 时间, 聊天 id)
        var jumpPick: [String: (Int, Date, String)] = [:]
        var latestSaid: [String: (Date, String, String?, String)] = [:]
        var latestUnread: [String: (Date, String)] = [:]
        var latestWorking: [String: (Date, String)] = [:]

        for wt in worktrees {
            let botName = text(wt["bot"])
            let isHome = (wt["botHome"] as? Bool) == true
            let wtId = text(wt["worktreeId"]) ?? ""
            let isGit = (text(wt["workspaceKind"]) ?? "git") == "git"
            let repo = text(wt["repo"])
            let agents = wt["agents"] as? [JSON] ?? []

            if let name = botName {
                ensureBot(name)
                if isHome, !wtId.isEmpty { bots[name]!.homeWorktreeId = wtId }
                if let d = date(wt["lastActivityAt"]) { bump(&bots[name]!.lastActivity, d) }
            }

            for a in agents {
                guard let sid = text(a["orcaSessionId"]) else { continue }
                let activity = a["activity"] as? JSON ?? [:]
                let state = (text(a["state"]) ?? text(activity["status"]) ?? "").lowercased()
                let working = state == "working"
                let since = date(a["stateStartedAt"])
                let updated = date(a["updatedAt"]) ?? since ?? .distantPast
                let said = text(a["lastAssistantMessage"])
                let wakingPrompt = text(a["prompt"])
                let chatTitle = text(activity["title"]) ?? text(a["taskTitle"]) ?? text(a["displayName"])
                let unread = (activity["unread"] as? Bool) == true
                let liveActivity: LiveActivity? = working ? Self.parseLiveActivity(a, lastSaid: said) : nil

                if isHome, let name = botName {
                    // bot 主页里的每个 agent 都是这个 bot 自己的一个聊天。
                    var bot = bots[name]!
                    bump(&bot.lastActivity, updated)
                    if working {
                        let friendly = friendlyChatTitle(chatTitle)
                        if (since ?? updated) >= (latestWorking[name]?.0 ?? .distantPast) {
                            latestWorking[name] = (since ?? updated, sid)
                        }
                        bot.isWorking = true
                        bot.workingChatIds.insert(sid)
                        bot.workingChatTitles[sid] = friendly
                        if let liveActivity { bot.workingActivities[sid] = liveActivity }
                        bot.workingTitles.append(friendly)
                        if let s = since { bot.workingSince = min(bot.workingSince ?? s, s) }
                    }
                    if let said, updated >= (latestSaid[name]?.0 ?? .distantPast) {
                        latestSaid[name] = (updated, said, topic(chatTitle), sid)
                    }
                    if unread && !working {
                        bot.hasUnread = true
                        let stamp = (a["updatedAt"] as? NSNumber)?.int64Value ?? 0
                        bot.unreadChats.append(UnreadChat(
                            sessionId: sid, marker: "\(sid)@\(stamp)",
                            summary: (said ?? chatTitle).map { Summary.oneLine($0, max: 80) }, updatedAt: updated,
                            jump: .botChat(bot: name, chatId: sid, host: host, botId: botIds[name]),
                            fullReply: said, chatTitle: chatTitle, wakingPrompt: wakingPrompt))
                        if updated >= (latestUnread[name]?.0 ?? .distantPast) {
                            latestUnread[name] = (updated, said ?? friendlyChatTitle(chatTitle))
                        }
                    }
                    let prio = (unread && !working) ? 2 : (working ? 1 : 0)
                    if let cur = jumpPick[name], (cur.0, cur.1) >= (prio, updated) {} else {
                        jumpPick[name] = (prio, updated, sid)
                    }
                    bots[name] = bot
                } else {
                    let (role, task) = describeWorker(title: chatTitle, repo: repo)
                    let jump: JumpTarget = isGit && !wtId.isEmpty ? .worktree(id: wtId, host: host)
                        : (botName.map { .botChat(bot: $0, chatId: sid, host: host, botId: botIds[$0]) } ?? .appOnly)
                    let w = WorkerStatus(sessionId: sid, botName: botName, host: host, role: role, title: task,
                                         isWorking: working, stateSince: since, lastSaid: said, jump: jump,
                                         liveActivity: liveActivity)
                    if let name = botName {
                        bots[name]!.workers.append(w)
                        bump(&bots[name]!.lastActivity, updated)
                    } else {
                        loose.append(w)
                    }
                }
            }
        }

        for name in order {
            if let s = latestSaid[name] { bots[name]!.lastSaid = s.1; bots[name]!.lastTopic = s.2; bots[name]!.lastSaidChatId = s.3 }
            if let u = latestUnread[name] { bots[name]!.unreadSummary = u.1 }
            bots[name]!.unreadChats.sort { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            if let w = latestWorking[name] {
                bots[name]!.workingJump = .botChat(bot: name, chatId: w.1, host: host, botId: botIds[name])
            }
            if let j = jumpPick[name] {
                bots[name]!.jump = .botChat(bot: name, chatId: j.2, host: host, botId: botIds[name])
            } else if let id = botIds[name] {
                bots[name]!.jump = .botChat(bot: name, chatId: "", host: host, botId: id)
            }
        }

        var remotes: [String] = []
        if let scope = result["hostScope"] as? JSON {
            for sel in scope["omittedHostSelectors"] as? [JSON] ?? [] {
                if let s = text(sel["selector"]), let env = environmentName(fromSelector: s) { remotes.append(env) }
            }
        }
        return PSResult(bots: order.compactMap { bots[$0] }, looseWorkers: loose, remoteEnvironments: remotes,
                        truncated: (result["truncated"] as? Bool) == true,
                        totalCount: (result["totalCount"] as? NSNumber)?.intValue ?? worktrees.count)
    }

    static func bump(_ slot: inout Date?, _ d: Date) {
        if d > (slot ?? .distantPast) { slot = d }
    }

    /// `--environment my-vps` → `my-vps`
    static func environmentName(fromSelector s: String) -> String? {
        let parts = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let i = parts.firstIndex(of: "--environment"), i + 1 < parts.count else { return nil }
        let name = parts[(i + 1)...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return name.isEmpty ? nil : name
    }

    /// 聊天的名字；主聊天（Home）不算名字。
    static func topic(_ t: String?) -> String? {
        guard let t, !t.isEmpty, t != "Home" else { return nil }
        return Summary.oneLine(t, max: 40)
    }

    static func friendlyChatTitle(_ t: String?) -> String {
        guard let t, !t.isEmpty else { return "主聊天" }
        if t == "Home" { return "主聊天" }
        return Summary.oneLine(t, max: 40)
    }

    /// 从工人任务标题里认出角色（完整称呼：施工工人/审查工人/工人），并去掉「角色：…」「不派工人」这类套话，留下在做什么。
    public static func describeWorker(title: String?, repo: String?) -> (role: String, task: String) {
        let t = title ?? ""
        let role: String
        if t.contains("审查") || t.contains("审阅") { role = "审查工人" }
        else if t.contains("施工") { role = "施工工人" }
        else { role = "工人" }
        let boiler = ["角色", "派工人", "只读", "不改代码", "不再派"]
        let segments = t.replacingOccurrences(of: "\n", with: "。")
            .split(whereSeparator: { "。；;".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { seg in !seg.isEmpty && !boiler.contains(where: { seg.contains($0) }) }
        var task = segments.joined(separator: "，")
        if task.isEmpty { task = repo.map { "项目 \($0)" } ?? "（没写任务说明）" }
        return (role, Summary.oneLine(task, max: 60))
    }

    // MARK: - bot item list

    public static func parseNeedsYou(_ data: Data, host: HostRef) throws -> [NeedsYouItem] {
        try parseNeedsYouPage(data, host: host).items
    }

    /// 一页事项，以及下一页的游标（没有下一页为 nil）。
    public static func parseNeedsYouPage(_ data: Data, host: HostRef) throws -> (items: [NeedsYouItem], nextCursor: String?) {
        let result = try unwrap(data)
        let fallbackBot = text(result["botName"]) ?? "未知"
        var list: [NeedsYouItem] = []
        for it in result["items"] as? [JSON] ?? [] {
            guard text(it["status"]) == "needs_you", let uid = text(it["uid"]) else { continue }
            let owner = text((it["owner"] as? JSON)?["name"]) ?? fallbackBot
            let ownerId = text((it["owner"] as? JSON)?["botId"]) ?? text(result["botId"])
            let number = (it["number"] as? NSNumber)?.intValue
            let q = it["question"] as? JSON
            let questionKey = "\(uid)#\(text(q?["eventId"]) ?? text(it["lastEventId"]) ?? "")"
            let summary = text(q?["gist"]) ?? text(q?["text"]) ?? text(it["description"])
            let title = text(it["title"]) ?? "（无标题）"
            let chatId = text((it["chat"] as? JSON)?["id"])
            let jump: JumpTarget = chatId
                .map { .botChat(bot: owner, chatId: $0, host: host, botId: ownerId, itemNumber: number) } ?? .appOnly
            list.append(NeedsYouItem(uid: uid, questionKey: questionKey, botName: owner, host: host, title: title,
                                     summary: summary.map { Summary.oneLine($0, max: 80) },
                                     updatedAt: date(it["updatedAt"]), jump: jump,
                                     chatId: chatId, fullText: text(q?["text"]) ?? text(q?["gist"]),
                                     decisions: decisions(q)))
        }
        return (list, text(result["nextCursor"]))
    }

    /// 问题结构：`question.decisions[{question, replies[{label, recommended}]}]`；
    /// 也认事项动态里的 `ask.questions[{prompt, options[{label}], recommended: 下标}]` 写法。
    static func decisions(_ q: JSON?) -> [Decision] {
        guard let q else { return [] }
        if let list = q["decisions"] as? [JSON] {
            return list.compactMap { d in
                guard let prompt = text(d["question"]) ?? text(d["prompt"]) else { return nil }
                let opts = (d["replies"] as? [JSON] ?? []).compactMap { r -> Decision.Option? in
                    text(r["label"]).map { Decision.Option(label: $0, recommended: (r["recommended"] as? Bool) == true) }
                }
                return Decision(prompt: prompt, options: opts)
            }
        }
        if let list = q["questions"] as? [JSON] {
            return list.compactMap { d in
                guard let prompt = text(d["prompt"]) ?? text(d["question"]) else { return nil }
                let rec = (d["recommended"] as? NSNumber)?.intValue
                let opts = (d["options"] as? [JSON] ?? []).enumerated().compactMap { i, r -> Decision.Option? in
                    text(r["label"]).map { Decision.Option(label: $0, recommended: i == rec) }
                }
                return Decision(prompt: prompt, options: opts)
            }
        }
        return []
    }

    // MARK: - 发消息

    /// `bot chats --bot X --json` 里 bot 的主聊天（主人的 Home Chat）。
    public static func parseHomeChat(_ data: Data) throws -> String? {
        let result = try unwrap(data)
        let chats = (result["chats"] as? [JSON] ?? []).filter { ($0["home"] as? Bool) == true && ($0["closed"] as? Bool) != true }
        let pick = chats.first { text($0["homeOf"]) == "owner" } ?? chats.first
        return pick.flatMap { text($0["id"]) }
    }

    /// `agent send --json` 的结果：Orca 接下这条消息才算发出（忙时排队也算接下）。
    public static func parseSendAccepted(_ data: Data) throws {
        let result = try unwrap(data)
        let status = text(result["status"]) ?? text((result["receipt"] as? JSON)?["delivery"])
        if let status, status.lowercased().contains("reject") || status.lowercased().contains("refus") {
            throw CLIError.orcaError("Orca 没有接收这条消息（\(status)）")
        }
    }
}

public enum Summary {
    /// 压成一行、去掉 markdown 记号、截断到 max 个字符。
    public static func oneLine(_ s: String, max: Int) -> String {
        // [文字](链接) → 文字
        var t = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\n", with: " ")
        for mark in ["**", "`", "##", "# ", "- "] { t = t.replacingOccurrences(of: mark, with: mark == "- " ? " " : "") }
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.count > max { t = String(t.prefix(max)) + "…" }
        return t
    }
}

extension OrcaParser.PSResult {
    /// 给还没带 bot id 的跳转目标补上 id（来自 `bot list`），让点击能用 `orca://bot/<id>` 把本机 Orca 切到那个 bot。
    /// VPS 上的 bot 也一样：本机 Orca 认得配对服务器上的 bot id，而 `bot chats open --environment` 只会切 VPS 那边的窗口。
    public mutating func fillBotIds(_ ids: [String: String]) {
        guard !ids.isEmpty else { return }
        func fill(_ j: JumpTarget, _ owner: BotStatus? = nil) -> JumpTarget {
            switch j {
            case .botChat(let bot, let chat, let host, nil, let item):
                return .botChat(bot: bot, chatId: chat, host: host, botId: ids[bot], itemNumber: item)
            case .appOnly:
                guard let owner, let id = ids[owner.name] else { return j }
                return .botChat(bot: owner.name, chatId: "", host: owner.host, botId: id)
            default:
                return j
            }
        }
        for i in bots.indices {
            bots[i].jump = fill(bots[i].jump, bots[i])
            bots[i].workingJump = bots[i].workingJump.map { fill($0) }
            for k in bots[i].unreadChats.indices { bots[i].unreadChats[k].jump = fill(bots[i].unreadChats[k].jump) }
            for k in bots[i].workers.indices { bots[i].workers[k].jump = fill(bots[i].workers[k].jump) }
        }
        for k in looseWorkers.indices { looseWorkers[k].jump = fill(looseWorkers[k].jump) }
    }
}
