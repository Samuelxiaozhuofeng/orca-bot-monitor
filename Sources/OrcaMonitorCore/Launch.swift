import Foundation

/// 在 bot 主页里新开一段对话的完整参数（`orca agent launch`）。重放时必须用一模一样的参数。
public struct LaunchSpec: Hashable, Sendable {
    public var agent: String
    /// nil = 用这个 agent 的默认模型（「它自己」）。
    public var model: String?
    /// bot 主页的工作区选择器，如 `folder:<id>`（`worktree ps` 里 botHome 那个工作区的 worktreeId）。
    public var worktree: String
    public var prompt: String
    public init(agent: String, model: String?, worktree: String, prompt: String) {
        self.agent = agent; self.model = model; self.worktree = worktree; self.prompt = prompt
    }

    /// 不加 --focus（不抢主人的界面）。正文用 `--prompt=` 写法，免得以「-」开头的话被当成参数。
    public func args(retry: String? = nil) -> [String] {
        ["agent", "launch", "--agent", agent] + (model.map { ["--model", $0] } ?? [])
            + ["--surface", "chat", "--worktree", worktree, "--prompt=\(prompt)", "--json"]
            + (retry.map { ["--retry-launch", $0] } ?? [])
    }
}

/// 一次「没拿到确切结果」的写命令怎么原样重放：只重放那一次，绝不当新的再发。
public enum DispatchReplay: Hashable, Sendable {
    /// 新对话：同样参数 + `--retry-launch <operationId>`。
    case launch(spec: LaunchSpec, operationId: String)
    /// 已有对话：同样参数 + `--retry-request <requestId>`（主对话也记下当时解析出的对话 id，不再重查）。
    case send(sessionId: String, host: HostRef, text: String, requestId: String)
}

/// 写命令已经调用过、但没拿到确切结果：可能已经发出 / 开出来了，不能当新的再发一次。
/// 只有真的调用了写命令（agent send / agent launch）才会抛这个；发送前的查询出错是普通失败。
public struct DispatchUncertain: Error, Hashable, Sendable {
    public var launch: Bool
    /// 能原样重放的那次写命令；拿不到 id 时为 nil（只能请主人先去 Orca 看一眼）。
    public var replay: DispatchReplay?
    /// 重放被 Orca 拒绝（回执已过期 / 查不到）：结果未知，只能人工核实。
    public var expired = false
    public init(launch: Bool, replay: DispatchReplay?, expired: Bool = false) {
        self.launch = launch; self.replay = replay; self.expired = expired
    }
}

extension OrcaParser {
    /// `agent launch --json` 的回执：新对话 id 在 result.outcome.sessionId；退成终端或开场白没送到时如实记下。
    static func parseLaunch(_ data: Data, spec: LaunchSpec, replaying: String?) throws -> DispatchReceipt {
        guard let env = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            throw DispatchUncertain(launch: true, replay: replaying.map { .launch(spec: spec, operationId: $0) })
        }
        if (env["ok"] as? Bool) == false {
            let err = env["error"] as? JSON ?? [:]
            if let op = replaying {
                throw DispatchUncertain(launch: true, replay: .launch(spec: spec, operationId: op), expired: receiptGone(err))
            }
            if let op = findId("operationId", in: err) { throw DispatchUncertain(launch: true, replay: .launch(spec: spec, operationId: op)) }
            throw CLIError.orcaError(text(err["message"]) ?? "Orca 没有开出新对话")
        }
        guard let result = env["result"] as? JSON else {
            throw DispatchUncertain(launch: true, replay: replaying.map { .launch(spec: spec, operationId: $0) })
        }
        let outcome = result["outcome"] as? JSON
        let sid = text(outcome?["sessionId"]).map {
            $0.hasPrefix("orca_session_id:") ? String($0.dropFirst("orca_session_id:".count)) : $0
        }
        var warning: LaunchWarning?
        if let kind = text(outcome?["kind"]), kind == "terminal" || kind == "pty" {
            warning = .terminal
        } else if !promptDelivered(result["prompt"] as? JSON) {
            warning = .promptNotDelivered
        }
        return DispatchReceipt(chatId: sid, raw: String(decoding: data.prefix(600), as: UTF8.self), warning: warning)
    }

    /// 开场白送到了没有：回执里 prompt.outcome 是 journaled / submitted / delivered / accepted / queued 之一才算。
    static func promptDelivered(_ p: JSON?) -> Bool {
        guard let o = text(p?["outcome"])?.lowercased() else { return false }
        return ["journaled", "submitted", "delivered", "accepted", "queued", "sent"].contains(o)
    }

    /// 重放被拒时，Orca 是否明确说这次的回执过期了 / 查不到了。只有这种才算「已过期」；
    /// 服务暂时不可用、连接错误等一律不算（保留编号、之后还能原样重放，带编号的重放本身不会发两次）。
    static func receiptGone(_ any: Any?) -> Bool {
        guard let err = any as? JSON else { return false }
        let code = (text(err["code"]) ?? "").lowercased()
        if ["receipt_expired", "receipt_not_found", "replay_expired", "unknown_request", "unknown_operation"].contains(code) { return true }
        let m = (text(err["message"]) ?? "").lowercased()
        let aboutReceipt = ["receipt", "request id", "requestid", "operation", "replay"].contains { m.contains($0) }
        let gone = ["expired", "no longer", "not retained", "not found", "no receipt", "unknown"].contains { m.contains($0) }
        return aboutReceipt && gone
    }

    static func findId(_ key: String, in any: Any?, depth: Int = 0) -> String? {
        guard depth < 4 else { return nil }
        if let d = any as? JSON {
            if let v = text(d[key]) { return v }
            for (_, v) in d { if let hit = findId(key, in: v, depth: depth + 1) { return hit } }
        }
        return nil
    }
}

extension MessageSender {
    /// bot 的对话一览（主对话 + 最近几段已有对话）。
    public func chatList(bot: String, host: HostRef, timeout: TimeInterval = 8) async throws -> ChatList {
        let data = try await runner.run(["bot", "chats", "--bot", bot, "--json"] + env(host), timeout: timeout)
        return try OrcaParser.parseChatList(data)
    }

    /// 快速派活的两类写操作：主对话 / 已有对话 `agent send`（排队，不打断）；新对话在 bot 主页 `agent launch --surface chat`。
    /// replay 不为空时只原样重放那一次（不看其余参数）。写命令调用之后没拿到确切结果 → DispatchUncertain；
    /// 写之前的查询（主对话 id、bot 平时的 agent）出错是普通失败，还没发，可以直接重试。
    /// homeChatId：面板刚读到的主对话编号；发到主对话时就发给它（和比对身份、发完跳转用的是同一份），没有才现查。
    public func dispatch(_ text: String, bot: BotStatus, to dest: DispatchDestination,
                         helper: DispatchHelper, homeChatId: String? = nil, replay: DispatchReplay? = nil) async throws -> DispatchReceipt {
        switch replay {
        case .launch(let spec, let op)?: return try await launch(spec, replaying: op)
        case .send(let sid, let host, let t, let rid)?: return try await write(t, sessionId: sid, host: host, replaying: rid)
        case nil: break
        }
        switch dest {
        case .home:
            let sid: String
            if let homeChatId { sid = homeChatId } else { sid = try await homeChat(bot: bot.name, host: bot.host) }
            return try await write(text, sessionId: sid, host: bot.host, replaying: nil)
        case .chat(let id, _):
            return try await write(text, sessionId: id, host: bot.host, replaying: nil)
        case .newChat:
            guard bot.canStartNewChat, let home = bot.homeWorktreeId else { throw SendError.noHome }
            let agent: String
            if let am = helper.agentAndModel { agent = am.agent } else { agent = try await botAgent(bot.name) }
            return try await launch(LaunchSpec(agent: agent, model: helper.agentAndModel?.model, worktree: home, prompt: text),
                                    replaying: nil)
        }
    }

    /// `agent send`：回执丢了但 Orca 给了 requestId → 可重放；超时 / 没有回执 → 结果未知；重放被拒 → 已过期。
    func write(_ text: String, sessionId sid: String, host: HostRef, replaying rid: String?) async throws -> DispatchReceipt {
        let args = ["agent", "send", "--id=orca_session_id:\(sid)", "--text=\(text)", "--json"] + env(host)
            + (rid.map { ["--retry-request", $0] } ?? [])
        let replayOf = { (id: String) in DispatchReplay.send(sessionId: sid, host: host, text: text, requestId: id) }
        let data: Data
        do { data = try await runner.run(args, timeout: timeout) } catch {
            if case CLIError.failed(let code, _) = error, code == -1, rid == nil { throw error }   // 根本没启动起来
            if case CLIError.notFound = error { throw error }
            throw DispatchUncertain(launch: false, replay: rid.map(replayOf))
        }
        let env = (try? JSONSerialization.jsonObject(with: data)) as? OrcaParser.JSON
        guard let env else { throw DispatchUncertain(launch: false, replay: rid.map(replayOf)) }
        if (env["ok"] as? Bool) == false {
            if let rid { throw DispatchUncertain(launch: false, replay: replayOf(rid), expired: OrcaParser.receiptGone(env["error"])) }
            if let got = OrcaParser.findId("requestId", in: env["error"]) { throw DispatchUncertain(launch: false, replay: replayOf(got)) }
        }
        try OrcaParser.parseSendAccepted(data)
        return DispatchReceipt(chatId: sid)
    }

    private func launch(_ spec: LaunchSpec, replaying op: String?) async throws -> DispatchReceipt {
        let data: Data
        do {
            data = try await runner.run(spec.args(retry: op), timeout: max(timeout, 30))
        } catch {
            if case CLIError.failed(let code, _) = error, code == -1, op == nil { throw error }
            if case CLIError.notFound = error { throw error }
            throw DispatchUncertain(launch: true, replay: op.map { .launch(spec: spec, operationId: $0) })
        }
        return try OrcaParser.parseLaunch(data, spec: spec, replaying: op)
    }

    /// bot 平时用的 agent（`bot list --json` 里的 agent）。
    func botAgent(_ name: String) async throws -> String {
        let agents = try OrcaParser.parseBotAgents(try await runner.run(["bot", "list", "--json"], timeout: timeout))
        guard let a = agents[name] else { throw SendError.noAgent }
        return a
    }
}
