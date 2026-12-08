import Foundation
@testable import OrcaMonitorCore

enum Fixture {
    static func data(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try! Data(contentsOf: url)
    }
}

/// 样本采集时刻附近（毫秒时间戳 1796569540000）。
let fixtureNow = Date(timeIntervalSince1970: 1_796_569_540)

func ms(_ v: Double) -> Date { Date(timeIntervalSince1970: v / 1000) }

/// 假的命令执行器：按参数返回样本，可模拟慢和失败。不碰真实 Orca。
struct FakeRunner: CommandRunning {
    var delays: [String: TimeInterval] = [:]       // 参数里含某个词就延迟
    var failures: Set<String> = []                  // 参数里含某个词就失败
    var responder: @Sendable ([String]) -> Data

    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        let joined = args.joined(separator: " ")
        for (word, d) in delays where joined.contains(word) {
            if d > timeout {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                throw CLIError.timedOut(timeout)
            }
            try? await Task.sleep(nanoseconds: UInt64(d * 1e9))
        }
        if failures.contains(where: { joined.contains($0) }) { throw CLIError.failed(code: 1, stderr: "模拟失败") }
        return responder(args)
    }
}

/// 造测试用的单机快照。
func hostSnap(_ host: HostRef = .local, reachable: Bool = true,
              bots: [BotStatus] = [], needs: [NeedsYouItem] = []) -> HostSnapshot {
    HostSnapshot(host: host, reachable: reachable, bots: bots, needsYou: needs)
}

/// unreadChats：每段未读聊天的 (会话 id, 最后回复标识)；unread: true 等于一段默认未读聊天。
func bot(_ name: String, host: HostRef = .local, working: Bool = false, unread: Bool = false,
         unreadChats: [(String, String)] = [],
         workers: [WorkerStatus] = [], last: Date = fixtureNow, said: String? = "做完了") -> BotStatus {
    let chats = unreadChats.isEmpty && unread ? [("u-\(name)", "1")] : unreadChats
    return BotStatus(name: name, host: host, isWorking: working, workingTitles: working ? ["主聊天"] : [],
              workingSince: working ? last : nil, lastActivity: last, lastSaid: said,
              hasUnread: !chats.isEmpty, unreadSummary: chats.isEmpty ? nil : said, workers: workers,
              jump: .botChat(bot: name, chatId: "chat-\(name)", host: host),
              unreadChats: chats.map { sid, mark in
                  UnreadChat(sessionId: sid, marker: "\(sid)@\(mark)", summary: "回复\(mark)", updatedAt: fixtureNow,
                             jump: .botChat(bot: name, chatId: sid, host: host))
              })
}

func worker(_ sid: String, bot: String, working: Bool, host: HostRef = .local) -> WorkerStatus {
    WorkerStatus(sessionId: sid, botName: bot, host: host, role: "施工工人", title: "做功能",
                 isWorking: working, stateSince: fixtureNow, lastSaid: "施工完成", jump: .worktree(id: "wt-\(sid)", host: host))
}

func needs(_ uid: String, bot: String, event: String = "e1", host: HostRef = .local) -> NeedsYouItem {
    NeedsYouItem(uid: uid, questionKey: "\(uid)#\(event)", botName: bot, host: host, title: "要不要推送",
                 summary: "可以推送吗", updatedAt: fixtureNow, jump: .botChat(bot: bot, chatId: "c", host: host))
}

/// 可按轮切换行为、记录每次调用的假执行器。
final class ScriptedRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _handler: @Sendable ([String]) async throws -> Data

    init(_ handler: @escaping @Sendable ([String]) async throws -> Data) { _handler = handler }

    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }
    func calls(containing word: String) -> Int { calls.filter { $0.joined(separator: " ").contains(word) }.count }
    func setHandler(_ h: @escaping @Sendable ([String]) async throws -> Data) { lock.lock(); _handler = h; lock.unlock() }

    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        lock.lock(); _calls.append(args); let h = _handler; lock.unlock()
        return try await h(args)
    }
}

/// 真实样本的默认应答：本机/VPS 的 ps，媒体助手有 2 条等你拍板，其余没有。
@Sendable func fixtureResponder(_ args: [String]) -> Data {
    let j = args.joined(separator: " ")
    if j.contains("worktree ps") { return Fixture.data(j.contains("demo-vps") ? "ps_vps" : "ps_local") }
    if j.contains("--bot 媒体助手") { return Fixture.data("items_needs_you") }
    return Fixture.data("items_none")
}

func sleep(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

/// 造一页 `bot item list --json` 输出。
func itemsPage(bot: String, botId: String = "bot-id", items: [(uid: String, number: Int)], next: String? = nil) -> Data {
    let list: [[String: Any]] = items.map { it in
        ["uid": it.uid, "number": it.number, "status": "needs_you", "title": "事项\(it.number)",
         "owner": ["botId": botId, "name": bot], "chat": ["id": "chat-\(it.uid)"],
         "question": ["eventId": "e\(it.number)", "gist": "摘要\(it.number)"], "updatedAt": 1796569000000 + it.number]
    }
    var result: [String: Any] = ["botId": botId, "botName": bot, "items": list]
    if let next { result["nextCursor"] = next }
    return try! JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
}

func orcaErrorData(_ message: String) -> Data {
    try! JSONSerialization.data(withJSONObject: ["ok": false, "error": ["code": "invalid_argument", "message": message]])
}
