import Foundation
import Testing
@testable import OrcaMonitorCore

/// 防重发（发送层）：只有写命令调用过才算「可能已发出」；回执丢了带 id 的只原样重放；重放被拒算过期；
/// 开新对话退成终端 / 开场白没送到如实报。全部用假执行器，不碰真实 Orca。
@Suite("快速派活防重发：发送层")
struct DispatchReplayTests {
    let home = "folder:00000000-0000-4000-8000-000000000002"
    let homeChat = "00000000-0000-4000-8000-000000000028"

    private func zawu() -> BotStatus {
        var b = BotStatus(name: "日常管家", host: .local)
        b.homeWorktreeId = home
        return b
    }

    private func runner(send: @escaping @Sendable () throws -> Data = { Fixture.data("send_accepted") },
                        launch: @escaping @Sendable () throws -> Data = { Fixture.data("launch_ok") },
                        query: @escaping @Sendable () throws -> Data? = { nil }) -> ScriptedRunner {
        ScriptedRunner { args in
            if args.starts(with: ["bot", "chats"]) { return try query() ?? Fixture.data("chats_home") }
            if args.starts(with: ["bot", "list"]) { return try query() ?? Fixture.data("bot_list_local") }
            if args.starts(with: ["agent", "launch"]) { return try launch() }
            return try send()
        }
    }

    private func uncertain(_ f: () async throws -> DispatchReceipt) async -> DispatchUncertain? {
        do { _ = try await f(); return nil } catch let u as DispatchUncertain { return u } catch { return nil }
    }

    static func lost(_ key: String, _ id: String) -> Data {
        Data(#"{"ok":false,"error":{"code":"reply_lost","message":"lost","data":{"\#(key)":"\#(id)"}}}"#.utf8)
    }

    @Test("开新对话超时：可能已开出、没有可重放的 id，只启动过一次")
    func launchTimeout() async {
        let r = runner(launch: { throw CLIError.timedOut(30) })
        let u = await uncertain { try await MessageSender(runner: r).dispatch("x", bot: zawu(), to: .newChat, helper: .haiku) }
        #expect(u == DispatchUncertain(launch: true, replay: nil))
        #expect(SendErrorText.describe(u!).contains("可能已经开出来了"))
        #expect(r.calls(containing: "agent launch") == 1)
    }

    @Test("开新对话回执丢了带 operationId：重放参数一模一样、只多 --retry-launch")
    func launchReplay() async throws {
        let r = runner(launch: { Self.lost("operationId", "op-1") })
        let s = MessageSender(runner: r)
        let u = await uncertain { try await s.dispatch("x", bot: zawu(), to: .newChat, helper: .haiku) }
        guard case .launch(_, "op-1")? = u?.replay else { Issue.record("应拿到可重放的启动：\(String(describing: u))"); return }
        r.setHandler { _ in Fixture.data("launch_ok") }
        let got = try await s.dispatch("x", bot: zawu(), to: .newChat, helper: .haiku, replay: u!.replay)
        #expect(r.calls.count == 2 && r.calls[1] == r.calls[0] + ["--retry-launch", "op-1"])
        #expect(got.chatId == "00000000-0000-4000-8000-000000000073" && got.warning == nil)
    }

    @Test("规则 3：往已有对话发，命令已被接受但回执丢了带 requestId：不当普通失败，按原请求 --retry-request 重放")
    func sendReplay() async throws {
        let r = runner(send: { Self.lost("requestId", "req-7") })
        let s = MessageSender(runner: r)
        let u = await uncertain { try await s.dispatch("整理桌面", bot: zawu(), to: .home, helper: .itself) }
        #expect(u?.replay == .send(sessionId: homeChat, host: .local, text: "整理桌面", requestId: "req-7"))
        guard let u else { return }
        r.setHandler { _ in Fixture.data("send_accepted") }
        let got = try await s.dispatch("整理桌面", bot: zawu(), to: .home, helper: .itself, replay: u.replay)
        let sends = r.calls.filter { $0.starts(with: ["agent", "send"]) }
        #expect(sends.count == 2 && sends[1] == sends[0] + ["--retry-request", "req-7"])
        #expect(r.calls(containing: "bot chats") == 1)        // 重放不再重查主对话
        #expect(got.chatId == homeChat)
    }

    @Test("往已有对话发超时：可能已发出（写命令调用过），没有 id")
    func sendTimeout() async {
        let r = runner(send: { throw CLIError.timedOut(20) })
        let u = await uncertain { try await MessageSender(runner: r).dispatch("x", bot: zawu(), to: .chat(id: "c", title: "t"), helper: .itself) }
        #expect(u == DispatchUncertain(launch: false, replay: nil))
    }

    @Test("规则 4：重放返回已过期 / 查不到：仍是「结果未知」并保留原请求，不会退成重新启动或重新发送")
    func replayExpired() async {
        let spec = LaunchSpec(agent: "claude", model: "claude-haiku-5-5", worktree: home, prompt: "x")
        let expired = orcaErrorData("Receipt for operation op-1 is no longer retained")
        let r = runner(send: { expired }, launch: { expired })
        let s = MessageSender(runner: r)
        let u1 = await uncertain { try await s.dispatch("x", bot: zawu(), to: .newChat, helper: .haiku,
                                                        replay: .launch(spec: spec, operationId: "op-1")) }
        #expect(u1 == DispatchUncertain(launch: true, replay: .launch(spec: spec, operationId: "op-1"), expired: true))
        let send = DispatchReplay.send(sessionId: "c", host: .local, text: "x", requestId: "req-1")
        let u2 = await uncertain { try await s.dispatch("x", bot: zawu(), to: .home, helper: .itself, replay: send) }
        #expect(u2 == DispatchUncertain(launch: false, replay: send, expired: true))
        #expect(SendErrorText.describe(u2!).contains("先去 Orca 看一眼"))
        #expect(r.calls.allSatisfy { $0.contains("--retry-launch") || $0.contains("--retry-request") })   // 没有新发
        // 重放本身又超时：保留原来的重放 id。
        r.setHandler { _ in throw CLIError.timedOut(30) }
        let u3 = await uncertain { try await s.dispatch("x", bot: zawu(), to: .newChat, helper: .haiku,
                                                        replay: .launch(spec: spec, operationId: "op-1")) }
        #expect(u3?.replay == .launch(spec: spec, operationId: "op-1") && u3?.expired == false)
    }

    @Test("规则 5：发送前的查询（主对话 id / bot 平时的 agent）超时：还没发，是普通失败，不算可能已发出")
    func preWriteQueryTimeout() async {
        for (dest, helper) in [(DispatchDestination.home, DispatchHelper.itself), (.newChat, .itself)] {
            let r = runner(query: { throw CLIError.timedOut(20) })
            do {
                _ = try await MessageSender(runner: r).dispatch("x", bot: zawu(), to: dest, helper: helper)
                Issue.record("应失败")
            } catch { #expect(!(error is DispatchUncertain)) }
            #expect(r.calls.allSatisfy { !$0.starts(with: ["agent"]) })
        }
    }

    @Test("第 11 条：开新对话退成了终端、或开场白没送到：回执里如实带出来")
    func launchWarnings() async throws {
        let terminal = Data(#"{"ok":true,"result":{"outcome":{"kind":"terminal","handle":"t-1"},"prompt":{"outcome":"journaled"}}}"#.utf8)
        let r1 = runner(launch: { terminal })
        #expect(try await MessageSender(runner: r1).dispatch("x", bot: zawu(), to: .newChat, helper: .haiku).warning == .terminal)
        let noPrompt = Data(#"{"ok":true,"result":{"outcome":{"kind":"structured","sessionId":"s"},"prompt":{"outcome":"failed"}}}"#.utf8)
        let r2 = runner(launch: { noPrompt })
        #expect(try await MessageSender(runner: r2).dispatch("x", bot: zawu(), to: .newChat, helper: .haiku).warning == .promptNotDelivered)
    }

    @Test("开新对话被 Orca 明确拒绝（没有 operationId）：普通失败，原因看得到")
    func launchRefused() async {
        let r = runner(launch: { orcaErrorData("Unknown TUI agent \"x\"") })
        do { _ = try await MessageSender(runner: r).dispatch("x", bot: zawu(), to: .newChat, helper: .haiku); Issue.record("应失败") }
        catch { #expect(!(error is DispatchUncertain) && SendErrorText.describe(error).contains("Unknown TUI agent")) }
    }

    @Test("第 4 条：重放时服务暂时不可用 / 连接错误：保留原编号、不算过期，之后还能原样重放；只有明确说回执过期才算过期")
    func replayTransientKeepsId() async {
        let spec = LaunchSpec(agent: "claude", model: nil, worktree: home, prompt: "x")
        let send = DispatchReplay.send(sessionId: "c", host: .local, text: "x", requestId: "req-1")
        for msg in ["Orca runtime is temporarily unavailable", "connection reset by peer", "ECONNREFUSED"] {
            let r = runner(send: { orcaErrorData(msg) }, launch: { orcaErrorData(msg) })
            let s = MessageSender(runner: r)
            let u1 = await uncertain { try await s.dispatch("x", bot: zawu(), to: .newChat, helper: .itself,
                                                            replay: .launch(spec: spec, operationId: "op-1")) }
            #expect(u1 == DispatchUncertain(launch: true, replay: .launch(spec: spec, operationId: "op-1"), expired: false))
            let u2 = await uncertain { try await s.dispatch("x", bot: zawu(), to: .home, helper: .itself, replay: send) }
            #expect(u2 == DispatchUncertain(launch: false, replay: send, expired: false))
        }
        #expect(OrcaParser.receiptGone(["code": "receipt_expired", "message": "x"]))
        #expect(OrcaParser.receiptGone(["message": "No receipt found for request req-1"]))
        #expect(!OrcaParser.receiptGone(["message": "Service unavailable"]))
    }

    @Test("第 2 条：发到主对话时用面板给的主对话编号，不再另查")
    func homeUsesGivenId() async throws {
        let r = runner()
        let got = try await MessageSender(runner: r).dispatch("x", bot: zawu(), to: .home, helper: .itself, homeChatId: "home-B")
        #expect(r.calls == [["agent", "send", "--id=orca_session_id:home-B", "--text=x", "--json"]])
        #expect(got.chatId == "home-B")
    }
}
