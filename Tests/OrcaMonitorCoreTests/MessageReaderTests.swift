import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("悬停按需读取完整回复")
struct MessageReaderTests {
    @Test("解析脱敏后的真实 agent read 样例：跳过工具调用和旧消息，取最后一条助手回复并保留 Markdown 换行")
    func parseFixture() throws {
        let parsed = try OrcaParser.parseLastAssistantMessage(Fixture.data("agent_read_ok"))
        let text = try #require(parsed)
        #expect(text.hasPrefix("## 新版已安装完成"))
        #expect(text.contains("| 单元测试 | 通过 |"))
        #expect(!text.contains("正在打包安装"))
    }

    @Test("没有助手消息时返回 nil；Orca 报错时抛出错误")
    func emptyAndError() throws {
        let onlyTools = Data(#"{"ok":true,"result":{"entries":[{"kind":"tool","name":"Bash"},{"kind":"message","role":"user","text":"hi"}]}}"#.utf8)
        #expect(try OrcaParser.parseLastAssistantMessage(onlyTools) == nil)

        let err = Data(#"{"ok":false,"error":{"code":"agent_unknown","message":"No agent"}}"#.utf8)
        #expect(throws: CLIError.self) {
            _ = try OrcaParser.parseLastAssistantMessage(err)
        }
    }

    @Test("按机器 + marker 缓存：同一条只起一次子进程；marker 变了才重读；VPS 带 --environment")
    func cachingAndRemoteArgs() async throws {
        let runner = ScriptedRunner { args in
            if args.contains("--environment") {
                return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"VPS 完整回复"}]}}"#.utf8)
            }
            return Fixture.data("agent_read_ok")
        }
        let reader = FullMessageReader(runner: runner, limit: 15)

        let t1 = try await reader.readLastReply(sessionId: "sid-1", marker: "sid-1@100", host: .local)
        let t2 = try await reader.readLastReply(sessionId: "sid-1", marker: "sid-1@100", host: .local)
        #expect(t1 == t2)
        #expect(runner.calls.count == 1)
        #expect(runner.calls[0] == ["agent", "read", "--id=orca_session_id:sid-1", "--limit", "15", "--json"])

        // 已有前缀的 sessionId 不会重复拼前缀；marker 变了会重新读取
        _ = try await reader.readLastReply(sessionId: "orca_session_id:sid-1", marker: "sid-1@200", host: .local)
        #expect(runner.calls.count == 2)
        #expect(runner.calls[1] == ["agent", "read", "--id=orca_session_id:sid-1", "--limit", "15", "--json"])

        // 远程机器使用相同的 marker 也不会撞本机缓存，并附带 --environment
        let vpsText = try await reader.readLastReply(sessionId: "sid-1", marker: "sid-1@100", host: .remote("demo-vps"))
        #expect(vpsText == "VPS 完整回复")
        #expect(runner.calls.count == 3)
        #expect(runner.calls[2] == ["agent", "read", "--id=orca_session_id:sid-1", "--limit", "15", "--json", "--environment", "demo-vps"])
    }

    @Test("同一时刻最多只飞一个 agent read：同 marker 合并请求，不同 marker 串行排队且取消时不白跑")
    func singleInFlight() async throws {
        final class Tracker: @unchecked Sendable {
            private let lock = NSLock()
            private var current = 0
            private var maxSeen = 0
            func enter() { lock.lock(); current += 1; maxSeen = max(maxSeen, current); lock.unlock() }
            func leave() { lock.lock(); current -= 1; lock.unlock() }
            var peak: Int { lock.lock(); defer { lock.unlock() }; return maxSeen }
        }
        let tracker = Tracker()
        let runner = ScriptedRunner { args in
            tracker.enter()
            defer { tracker.leave() }
            try await Task.sleep(nanoseconds: 80_000_000)
            let id = args.first { $0.hasPrefix("--id=") } ?? ""
            return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"正文 \#(id)"}]}}"#.utf8)
        }
        let reader = FullMessageReader(runner: runner)

        // 同一条同时发起 3 次：只跑 1 个子进程，都拿到同一份结果
        async let a1 = reader.readLastReply(sessionId: "s1", marker: "s1@1", host: .local)
        async let a2 = reader.readLastReply(sessionId: "s1", marker: "s1@1", host: .local)
        async let a3 = reader.readLastReply(sessionId: "s1", marker: "s1@1", host: .local)
        let results = try await [a1, a2, a3]
        #expect(Set(results).count == 1)
        #expect(runner.calls.count == 1)
        #expect(tracker.peak == 1)

        // 不同 marker 同时发起：最大并发仍为 1；排队期间取消的不白起子进程
        let tA = Task { try await reader.readLastReply(sessionId: "s2", marker: "s2@1", host: .local) }
        try await Task.sleep(nanoseconds: 15_000_000)
        let tCanceled = Task { try await reader.readLastReply(sessionId: "s3", marker: "s3@1", host: .local) }
        try await Task.sleep(nanoseconds: 10_000_000)
        tCanceled.cancel()
        let tB = Task { try await reader.readLastReply(sessionId: "s4", marker: "s4@1", host: .local) }

        _ = try await tA.value
        _ = try await tB.value
        _ = try? await tCanceled.value
        #expect(tracker.peak == 1)
        #expect(!runner.calls.flatMap { $0 }.contains("--id=orca_session_id:s3"))
    }

    @Test("读取失败不缓存：之后重试可成功")
    func failureIsNotCached() async throws {
        final class Flaky: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
        }
        let flaky = Flaky()
        let runner = ScriptedRunner { _ in
            if flaky.next() == 1 { throw CLIError.timedOut(10) }
            return Fixture.data("agent_read_ok")
        }
        let reader = FullMessageReader(runner: runner)

        do {
            _ = try await reader.readLastReply(sessionId: "s1", marker: "s1@1", host: .local)
            Issue.record("第一次应失败")
        } catch {
            #expect("\(error)".contains("没有回应"))
        }
        let ok = try await reader.readLastReply(sessionId: "s1", marker: "s1@1", host: .local)
        #expect(ok.contains("新版已安装完成"))
        #expect(runner.calls.count == 2)
    }
}
