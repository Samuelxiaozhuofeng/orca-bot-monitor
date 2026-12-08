import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("智能过滤（核心逻辑、客户端与判定簿）")
struct SmartFilterTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let vps = HostRef.remote("demo-vps")

    private func chat(_ sid: String, stamp: Int64, reply: String, title: String? = "Home",
                      prompt: String? = nil, bot name: String = "甲", host: HostRef = .local) -> UnreadChat {
        UnreadChat(sessionId: sid, marker: "\(sid)@\(stamp)",
                   summary: Summary.oneLine(reply, max: 80),
                   updatedAt: t0,
                   jump: .botChat(bot: name, chatId: sid, host: host, botId: "bot-\(name)"),
                   fullReply: reply, chatTitle: title, wakingPrompt: prompt)
    }

    @Test("worktree ps 解析保留完整回复原文、对话标题与 prompt，不截断成 80 字")
    func parsePSPreservesFullReplyAndPrompt() throws {
        let longReply = String(repeating: "这是一段很长的交付说明，请主人检查每一个验收点。", count: 8)
        let json = """
        {
          "ok": true,
          "result": {
            "worktrees": [
              {
                "workspaceKind": "folder-workspace",
                "worktreeId": "folder:home-1",
                "bot": "代码助手",
                "botHome": true,
                "agents": [
                  {
                    "orcaSessionId": "sid-1",
                    "state": "done",
                    "updatedAt": 1796569534574,
                    "prompt": "──── From: STRUCTWORKER_1 (worker_done) ──── 完工汇报",
                    "lastAssistantMessage": "\(longReply)",
                    "activity": {
                      "title": "智能过滤需求",
                      "status": "done",
                      "unread": true
                    }
                  }
                ]
              }
            ]
          }
        }
        """
        let ps = try OrcaParser.parsePS(Data(json.utf8), host: .local)
        let unread = try #require(ps.bots.first?.unreadChats.first)
        #expect(unread.marker == "sid-1@1796569534574")
        #expect(unread.summary?.count ?? 0 <= 81)
        #expect(unread.fullReply == longReply)
        #expect(unread.chatTitle == "智能过滤需求")
        #expect(unread.wakingPrompt == "──── From: STRUCTWORKER_1 (worker_done) ──── 完工汇报")
    }

    @Test("分类决策：前三类一律推送，后两类需置信度 >= 0.7 才过滤，拿不准就推送")
    func categoryDecisionAndConfidenceThreshold() {
        #expect(SmartFilterCategory.needsInfo.decision(confidence: 0.99) == .notify)
        #expect(SmartFilterCategory.needsDecision.decision(confidence: 0.95) == .notify)
        #expect(SmartFilterCategory.readyForReview.decision(confidence: 0.90) == .notify)

        #expect(SmartFilterCategory.progressUpdate.decision(confidence: 0.70) == .filter)
        #expect(SmartFilterCategory.progressUpdate.decision(confidence: 0.96) == .filter)
        #expect(SmartFilterCategory.progressUpdate.decision(confidence: 0.69) == .notify)

        #expect(SmartFilterCategory.internalOrFyi.decision(confidence: 0.70) == .filter)
        #expect(SmartFilterCategory.internalOrFyi.decision(confidence: 0.65) == .notify)
    }

    @Test("GeminiDecisionClient 构造的 REST 请求符合官方文档规范并解析正确")
    func clientRequestFormatAndResponseParsing() async throws {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: URLRequest?
            func set(_ req: URLRequest) { lock.withLock { value = req } }
            func get() -> URLRequest? { lock.withLock { value } }
        }
        let captured = Box()
        let client = GeminiDecisionClient(transport: { req in
            captured.set(req)
            let body = """
            {
              "answers": {
                "notify_category": {
                  "type": "choice",
                  "choice": "progress_update",
                  "probabilities": {
                    "progress_update": 0.94,
                    "internal_or_fyi": 0.04,
                    "needs_info": 0.01,
                    "needs_decision": 0.005,
                    "ready_for_review": 0.005
                  },
                  "confidence": 0.94
                }
              }
            }
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), resp)
        })

        let input = SmartFilterInput(chatTitle: "智能过滤", wakingPrompt: "开始施工", replyText: "我已派两个工人开工。")
        let verdict = try await client.classify(input, apiKey: "test-key-xyz")
        #expect(verdict.category == .progressUpdate)
        #expect(verdict.confidence == 0.94)
        #expect(verdict.decision == .filter)

        let req = try #require(captured.get())
        #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/decisions")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "test-key-xyz")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.timeoutInterval == SmartFilterPolicy.timeout)

        let bodyData = try #require(req.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["model"] as? String == "gemini-decision-1")
        let inputText = try #require(json["input"] as? String)
        #expect(inputText.contains("对话标题：智能过滤"))
        #expect(inputText.contains("开始施工"))
        #expect(inputText.contains("我已派两个工人开工。"))
        let questions = try #require(json["questions"] as? [String: Any])
        let q = try #require(questions["notify_category"] as? [String: Any])
        #expect(q["type"] as? String == "choice")
        let criteria = try #require(q["criteria"] as? [String: String])
        #expect(Set(criteria.keys) == Set(SmartFilterCategory.allCases.map(\.rawValue)))
    }

    @Test("GeminiDecisionClient 错误处理：超时、HTTP 报错与空钥匙均显式抛错且不泄露钥匙")
    func clientErrorsFailFastWithoutLeakingKey() async {
        let secret = "super-secret-api-key-123"
        let timeoutClient = GeminiDecisionClient(transport: { _ in throw URLError(.timedOut) })
        do {
            _ = try await timeoutClient.classify(SmartFilterInput(replyText: "hi"), apiKey: secret)
            Issue.record("超时应当抛错")
        } catch let err as SmartFilterError {
            #expect(err == .timedOut)
            #expect(!(err.localizedDescription.contains(secret)))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }

        let httpClient = GeminiDecisionClient(transport: { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":{"code":403,"message":"API key not valid."}}"#
            return (Data(body.utf8), resp)
        })
        do {
            _ = try await httpClient.classify(SmartFilterInput(replyText: "hi"), apiKey: secret)
            Issue.record("HTTP 403 应当抛错")
        } catch let err as SmartFilterError {
            #expect(err == .httpError(status: 403, message: "API key not valid."))
            #expect(!(err.localizedDescription.contains(secret)))
        } catch {
            Issue.record("错误类型不对：\(error)")
        }

        do {
            _ = try await httpClient.classify(SmartFilterInput(replyText: "hi"), apiKey: "   ")
            Issue.record("空钥匙应当抛错")
        } catch let err as SmartFilterError {
            #expect(err == .missingAPIKey)
        } catch {
            Issue.record("错误类型不对：\(error)")
        }
    }

    @Test("SmartFilterBook 持久化往返无损、按机器清理不误伤、并保留最近过滤列表与跳转目标")
    func bookPersistenceAndPruning() throws {
        var book = SmartFilterBook()
        let c1 = chat("c1", stamp: 100, reply: "我已派工人开工", bot: "代码助手", host: .local)
        let c2 = chat("c2", stamp: 200, reply: "巡检正常", bot: "云端助手", host: vps)
        book.record(host: .local, botName: "代码助手", chat: c1,
                    verdict: SmartFilterVerdict(category: .progressUpdate, confidence: 0.95), now: t0)
        book.record(host: vps, botName: "云端助手", chat: c2,
                    verdict: SmartFilterVerdict(category: .internalOrFyi, confidence: 0.92), now: t0.addingTimeInterval(10))

        let encoded = try #require(book.encodeData())
        let decoded = try #require(SmartFilterBook.decodeData(encoded))
        #expect(decoded == book)
        #expect(decoded.filteredMarkers == ["c1@100", "c2@200"])
        #expect(decoded.recentFiltered.map(\.botName) == ["云端助手", "代码助手"])
        #expect(decoded.recentFiltered[0].host == vps)
        #expect(decoded.recentFiltered[0].jump == .botChat(bot: "云端助手", chatId: "c2", host: vps, botId: "bot-云端助手"))

        // 本机已读掉 c1@100，VPS 仍不可达 → 只清本机旧判定，不动 VPS，也不丢最近过滤历史
        var pruned = decoded
        pruned.prune(host: HostSnapshot(host: .local, reachable: true, bots: []))
        pruned.prune(host: .unreachable(vps, elapsed: 1, error: "超时"))
        #expect(!pruned.hasJudgment(host: .local, marker: "c1@100"))
        #expect(pruned.hasJudgment(host: vps, marker: "c2@200"))
        #expect(pruned.recentFiltered.count == 2)
    }

    @Test("ChangeDetector：判定中按住通知与刚忙完；判为过滤静音；判为推送只弹一次；基线不误弹")
    func changeDetectorPendingAndFilteredSemantics() {
        var d = ChangeDetector()
        let c1 = chat("c1", stamp: 100, reply: "我已派工人开工", bot: "甲")
        let c2 = chat("c2", stamp: 200, reply: "改好了请验收", bot: "乙")
        var botAWorking = BotStatus(name: "甲", host: .local, isWorking: true, lastActivity: t0)
        botAWorking.lastSaidChatId = "c1"
        var botBWorking = BotStatus(name: "乙", host: .local, isWorking: true, lastActivity: t0)
        botBWorking.lastSaidChatId = "c2"

        // 首轮基线：丙一开始就有条未读（还在判定中）
        let cBase = chat("cb", stamp: 10, reply: "旧未读", bot: "丙")
        let botC = BotStatus(name: "丙", host: .local, lastActivity: t0, hasUnread: true, unreadChats: [cBase])
        let s1 = HostSnapshot(host: .local, reachable: true, bots: [botAWorking, botBWorking, botC])
        #expect(d.process(host: s1, pendingUnread: ["cb@10"]).isEmpty)

        // 基线的 cb@10 判定为推送 → 绝不补弹启动通知
        #expect(d.process(host: s1, pendingUnread: []).isEmpty)

        // 第二轮：甲、乙都结束干活并产生未读，两条都在判定中 → 先都不弹
        var botADone = BotStatus(name: "甲", host: .local, isWorking: false, lastActivity: t0.addingTimeInterval(5),
                                 lastSaid: "我已派工人开工", hasUnread: true, unreadChats: [c1])
        botADone.lastSaidChatId = "c1"
        var botBDone = BotStatus(name: "乙", host: .local, isWorking: false, lastActivity: t0.addingTimeInterval(5),
                                 lastSaid: "改好了请验收", hasUnread: true, unreadChats: [c2])
        botBDone.lastSaidChatId = "c2"
        let s2 = HostSnapshot(host: .local, reachable: true, bots: [botADone, botBDone, botC])
        #expect(d.process(host: s2, pendingUnread: ["c1@100", "c2@200"]).isEmpty)

        // 甲判为过滤，乙仍判定中 → 仍然 0 通知
        #expect(d.process(host: s2, pendingUnread: ["c2@200"], filteredUnread: ["c1@100"]).isEmpty)

        // 乙判为推送 → 只弹一条「刚忙完」（未读被合并，不双弹）
        let ev = d.process(host: s2, pendingUnread: [], filteredUnread: ["c1@100"])
        #expect(ev.count == 1)
        #expect(ev[0].kind == .botFinished)
        #expect(ev[0].subject == "乙")

        // 下一轮哪怕关掉智能过滤（filteredUnread 变空），已过滤的 c1@100 也不补弹
        #expect(d.process(host: s2, pendingUnread: [], filteredUnread: []).isEmpty)
    }

    @Test("复审回归 1：超过 8000 字的长回复完整发送，不截断末尾的交付或拍板问题")
    func longReplyPreservesTailQuestionWithoutTruncation() {
        let head = "开头背景说明："
        let middle = String(repeating: "这是一段详细的排查过程与日志摘录。", count: 600) // > 10,000 字
        let tail = "最后请拍板：方案 A 保留旧入口，方案 B 合并到设置页，你选哪一个？"
        let full = head + middle + "\n" + tail
        #expect(full.count > 10_000)

        let input = SmartFilterInput(chatTitle: "长回复验证", replyText: full)
        let formatted = input.formattedInput
        #expect(formatted.contains(head))
        #expect(formatted.contains(tail))
        #expect(formatted.contains(full))
    }
}
