import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("系统唤醒静默轮过滤（核心）")
struct SilentTurnTests {
    private func agentReadJSON(entries: [[String: Any]]) -> Data {
        let obj: [String: Any] = ["ok": true, "result": ["entries": entries]]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    private func msg(_ role: String, _ text: String?) -> [String: Any] {
        var d: [String: Any] = ["kind": "message", "role": role]
        if let text { d["text"] = text }
        return d
    }

    private func tool(_ name: String = "execute") -> [String: Any] {
        ["kind": "tool", "name": name]
    }

    @Test("isSystemMessage 覆盖工人、机器人来信、事项通知、子代理通知与 [SYSTEM NOTIFICATION，不误伤主人话")
    func systemMessagePrefixes() {
        #expect(ChatPreview.isSystemMessage("──── From: STRUCTWORKER_1 (structworker_1) (worker_done) ────\n完工"))
        #expect(ChatPreview.isSystemMessage("  \n  From: ORCA_SESSION_ID:123 (question)"))
        #expect(ChatPreview.isSystemMessage("[Agent mail] status"))
        #expect(ChatPreview.isSystemMessage("<task-notification><id>1</id></task-notification>"))
        #expect(ChatPreview.isSystemMessage("[SYSTEM NOTIFICATION] subagent finished"))
        #expect(ChatPreview.isSystemMessage("  \n[SYSTEM NOTIFICATION] done"))

        #expect(!ChatPreview.isSystemMessage(nil))
        #expect(!ChatPreview.isSystemMessage(""))
        #expect(!ChatPreview.isSystemMessage("   \n  "))
        #expect(!ChatPreview.isSystemMessage("帮我看下这个报错"))
        #expect(!ChatPreview.isSystemMessage("回复里提到了 [SYSTEM NOTIFICATION] 不是系统消息"))
    }

    @Test("parseLatestTurnReply：覆盖上一轮旧话、中途说话末句 NO_REPLY、空白变形、提及 NO_REPLY、短真话与 20 条全工具")
    func parseLatestTurnReplyCases() throws {
        // 1. 上一轮说过正经话，这一轮被系统消息唤醒且只有 NO_REPLY → 静默
        let prevSpokeNowSilent = agentReadJSON(entries: [
            msg("user", "上一轮主人说"),
            msg("assistant", "上一轮的正经话，不能误当成这一轮说的"),
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────\n交活"),
            tool(),
            msg("assistant", "NO_REPLY"),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(prevSpokeNowSilent) == .silent)

        // 2. 这一轮中途说过话，最后以 NO_REPLY 收尾 → 静默
        let spokeMidwayThenSilent = agentReadJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────\n交活"),
            msg("assistant", "先看一眼结果"),
            tool("read_file"),
            msg("assistant", "NO_REPLY"),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(spokeMidwayThenSilent) == .silent)

        // 3. NO_REPLY 前后带空白和换行、纯空白、或本轮没有 assistant 消息 → 全部判静默
        let paddedNoReply = agentReadJSON(entries: [
            msg("user", "──── From: ORCA:ITEMS (status) ────"),
            msg("assistant", "  \n\t NO_REPLY \r\n  "),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(paddedNoReply) == .silent)

        let whitespaceOnly = agentReadJSON(entries: [
            msg("user", "──── From: ORCA:ITEMS (status) ────"),
            msg("assistant", "   \n  "),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(whitespaceOnly) == .silent)

        let noAssistantAfterUser = agentReadJSON(entries: [
            msg("assistant", "上一轮说的话"),
            msg("user", "──── From: STRUCTWORKER_2 (worker_done) ────"),
            tool("execute"),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(noAssistantAfterUser) == .silent)

        // 4. 正文里只是提到「NO_REPLY」这个词，不能当成静默
        let mentionsNoReply = agentReadJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"),
            msg("assistant", "我检查了日志，主机器人没有回 NO_REPLY，而是给了最终汇报。"),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(mentionsNoReply)
                == .spoken("我检查了日志，主机器人没有回 NO_REPLY，而是给了最终汇报。"))

        // 5. 工人唤醒后说了很短的正经话 → 照常算未读
        let shortRealReply = agentReadJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"),
            msg("assistant", "好"),
        ])
        #expect(try OrcaParser.parseLatestTurnReply(shortRealReply) == .spoken("好"))

        // 6. 工具很多：20 条里全是工具，既没有 user 也没有 assistant → indeterminate（照常算未读）
        let twentyTools = agentReadJSON(entries: Array(repeating: tool("execute"), count: 20))
        #expect(try OrcaParser.parseLatestTurnReply(twentyTools) == .indeterminate)

        // 7. 20 条里没有 user，但末尾出现了 assistant（必然属于本轮）→ 按末尾判
        let toolsThenNoReply = agentReadJSON(entries: Array(repeating: tool(), count: 19) + [msg("assistant", "NO_REPLY")])
        #expect(try OrcaParser.parseLatestTurnReply(toolsThenNoReply) == .silent)

        let toolsThenSpoken = agentReadJSON(entries: Array(repeating: tool(), count: 19) + [msg("assistant", "全部装好了")])
        #expect(try OrcaParser.parseLatestTurnReply(toolsThenSpoken) == .spoken("全部装好了"))

        // 8. CLI 返回 ok=false → 抛错（由调用方按未读放行）
        let err = Data(#"{"ok":false,"error":{"message":"No agent"}}"#.utf8)
        #expect(throws: CLIError.self) {
            _ = try OrcaParser.parseLatestTurnReply(err)
        }
    }

    @Test("FullMessageReader：checkTurnReply 按机器+marker 缓存并复用全文缓存；VPS 慢或卡住不阻塞本机")
    func readerTurnReplyCacheAndVpsIndependence() async throws {
        let spokenData = agentReadJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_1 (worker_done) ────"),
            msg("assistant", "新主页已经合并，也装到你电脑上了。"),
        ])
        let silentData = agentReadJSON(entries: [
            msg("user", "──── From: STRUCTWORKER_2 (worker_done) ────"),
            msg("assistant", "NO_REPLY"),
        ])

        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<Void, Never>?
            private var released = false
            func wait() async {
                await withCheckedContinuation { c in
                    lock.lock()
                    if released {
                        lock.unlock()
                        c.resume()
                    } else {
                        cont = c
                        lock.unlock()
                    }
                }
            }
            func release() {
                lock.lock()
                released = true
                let c = cont
                cont = nil
                lock.unlock()
                c?.resume()
            }
        }
        let vpsGate = Gate()
        let runner = ScriptedRunner { args in
            if args.contains("--environment") {
                await vpsGate.wait()
                return silentData
            }
            return spokenData
        }
        let reader = FullMessageReader(runner: runner, limit: 20)

        // 先发起一个卡住的 VPS 读取
        let vpsTask = Task {
            try await reader.checkTurnReply(sessionId: "vps-s1", marker: "vps-s1@100", host: .remote("demo-vps"))
        }
        try await Task.sleep(nanoseconds: 25_000_000)

        // VPS 卡住期间，本机 checkTurnReply 必须立刻完成，不被阻塞
        let localStatus = try await reader.checkTurnReply(sessionId: "loc-s1", marker: "loc-s1@100", host: .local)
        #expect(localStatus == .spoken("新主页已经合并，也装到你电脑上了。"))

        // 同一 marker 再次 checkTurnReply 和悬停 readLastReply 都命中内存缓存，零新增子进程
        let callsBeforeCacheHit = runner.calls.count
        #expect(try await reader.checkTurnReply(sessionId: "loc-s1", marker: "loc-s1@100", host: .local) == localStatus)
        #expect(try await reader.readLastReply(sessionId: "loc-s1", marker: "loc-s1@100", host: .local) == "新主页已经合并，也装到你电脑上了。")
        #expect(runner.calls.count == callsBeforeCacheHit)

        // 放行 VPS，确认带了 --environment 且返回 .silent
        vpsGate.release()
        let vpsStatus = try await vpsTask.value
        #expect(vpsStatus == .silent)
        #expect(runner.calls.contains { $0 == ["agent", "read", "--id=orca_session_id:vps-s1", "--limit", "20", "--json", "--environment", "demo-vps"] })
    }

    @Test("ChangeDetector：bot 刚忙完的对话若无 lastSaidChatId 匹配（如首次静默），按 workingChatIds 仍按住并静音「刚忙完」")
    func changeDetectorHoldsAndSuppressesByWorkingChatIds() {
        var detector = ChangeDetector()
        var workingBot = BotStatus(name: "设计师", host: .local, isWorking: true, workingTitles: ["出稿"],
                                   workingSince: Date().addingTimeInterval(-30), lastActivity: Date().addingTimeInterval(-30))
        workingBot.workingChatIds = ["c-silent"]
        _ = detector.process(host: HostSnapshot(host: .local, reachable: true, bots: [workingBot]))

        let chat = UnreadChat(sessionId: "c-silent", marker: "c-silent@200", summary: "出稿",
                              updatedAt: Date(), jump: .botChat(bot: "设计师", chatId: "c-silent", host: .local),
                              fullReply: nil, chatTitle: "出稿",
                              wakingPrompt: "──── From: ORCA_SESSION_ID:1 (question) ────")
        var doneBot = BotStatus(name: "设计师", host: .local, isWorking: false, lastActivity: Date(),
                                lastSaid: "另一段旧对话的话", hasUnread: true, unreadSummary: "出稿",
                                jump: chat.jump, unreadChats: [chat])
        doneBot.lastSaidChatId = "c-other-old"

        let pendingEvents = detector.process(
            host: HostSnapshot(host: .local, reachable: true, bots: [doneBot]),
            pendingUnread: ["c-silent@200"],
            filteredUnread: []
        )
        #expect(pendingEvents.isEmpty, "待定期间不应提前弹「刚忙完」")

        let silentEvents = detector.process(
            host: HostSnapshot(host: .local, reachable: true, bots: [doneBot]),
            pendingUnread: [],
            filteredUnread: ["c-silent@200"]
        )
        #expect(silentEvents.isEmpty, "判为静默后不应弹「刚忙完」或未读")
    }

    @Test("ChangeDetector：bot 有旧静默未读，同时主人发起的另一段对话忙完 → 立刻弹「刚忙完」，不被旧静默拖累")
    func changeDetectorOwnerChatFinishesAlongsideOldSilentUnread() {
        var detector = ChangeDetector()
        let oldSilent = UnreadChat(sessionId: "c-silent", marker: "c-silent@100", summary: "旧话",
                                   updatedAt: Date().addingTimeInterval(-600),
                                   jump: .botChat(bot: "甲", chatId: "c-silent", host: .local),
                                   wakingPrompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        var working = BotStatus(name: "甲", host: .local, isWorking: true, workingTitles: ["主人问的事"],
                                workingSince: Date().addingTimeInterval(-20), lastActivity: Date().addingTimeInterval(-20),
                                hasUnread: true, unreadChats: [oldSilent])
        working.workingChatIds = ["c-owner"]
        _ = detector.process(host: HostSnapshot(host: .local, reachable: true, bots: [working]),
                             pendingUnread: [], filteredUnread: ["c-silent@100"])

        let ownerUnread = UnreadChat(sessionId: "c-owner", marker: "c-owner@200", summary: "回答主人",
                                     updatedAt: Date(), jump: .botChat(bot: "甲", chatId: "c-owner", host: .local),
                                     fullReply: "回答主人", wakingPrompt: "主人亲口问的")
        var done = BotStatus(name: "甲", host: .local, isWorking: false, lastActivity: Date(),
                             lastSaid: "回答主人", hasUnread: true, unreadChats: [ownerUnread, oldSilent])
        done.lastSaidChatId = "c-owner"

        let events = detector.process(host: HostSnapshot(host: .local, reachable: true, bots: [done]),
                                      pendingUnread: [], filteredUnread: ["c-silent@100"])
        #expect(events.map(\.kind) == [.botFinished])
        #expect(events[0].title == "「甲」刚忙完")
    }

    @Test("返修：两段对话同轮结束，静默段更新时间更晚并残留旧话 → 刚忙完正文、跳转与回复目标仍落到主人那段真回复")
    func changeDetectorBotFinishedPicksConfirmedChatOverNewerSilentChat() {
        var detector = ChangeDetector()
        let t0 = Date(timeIntervalSince1970: 1_796_826_000)
        var working = BotStatus(name: "甲", host: .local, isWorking: true, workingTitles: ["主人问的事", "工人交活"],
                                workingSince: t0, lastActivity: t0)
        working.workingChatIds = ["c-owner", "c-silent"]
        _ = detector.process(host: HostSnapshot(host: .local, reachable: true, bots: [working]))

        let ownerJump = JumpTarget.botChat(bot: "甲", chatId: "c-owner", host: .local, botId: "id-a")
        let silentJump = JumpTarget.botChat(bot: "甲", chatId: "c-silent", host: .local, botId: "id-a")
        let ownerChat = UnreadChat(sessionId: "c-owner", marker: "c-owner@100", summary: "主人要的真回复",
                                   updatedAt: t0.addingTimeInterval(10), jump: ownerJump,
                                   fullReply: "主人要的真回复", chatTitle: "主人对话", wakingPrompt: "主人亲口问的")
        let silentChat = UnreadChat(sessionId: "c-silent", marker: "c-silent@200", summary: "上一轮残留旧话",
                                    updatedAt: t0.addingTimeInterval(15), jump: silentJump,
                                    fullReply: "上一轮残留旧话", chatTitle: "Home",
                                    wakingPrompt: "──── From: STRUCTWORKER_1 (worker_done) ────")
        // 静默段更新更晚，导致 worktree ps 解析出的 bot.lastSaid / lastSaidChatId / jump 落到静默段残留旧话上
        var done = BotStatus(name: "甲", host: .local, isWorking: false, lastActivity: t0.addingTimeInterval(15),
                             lastSaid: "上一轮残留旧话", hasUnread: true, unreadSummary: "上一轮残留旧话",
                             jump: silentJump, unreadChats: [silentChat, ownerChat])
        done.lastSaidChatId = "c-silent"

        let events = detector.process(host: HostSnapshot(host: .local, reachable: true, bots: [done]),
                                      pendingUnread: [], filteredUnread: ["c-silent@200"])
        #expect(events.map(\.kind) == [.botFinished])
        #expect(events[0].body == "主人要的真回复")
        #expect(events[0].jump == ownerJump)
        #expect(events[0].reply?.target == SendTarget(botName: "甲", host: .local, sessionId: "c-owner"))
    }
}
