import Foundation
import Testing
@testable import OrcaMonitorCore

/// 快速派活的发送参数、谁来干的两种含义、开新对话不重发、对话一览。全部用假执行器，不碰真实 Orca。
@Suite("快速派活发送")
struct DispatchTests {
    let vps = HostRef.remote("demo-vps")
    let home = "folder:00000000-0000-4000-8000-000000000002"

    private func zawu(_ host: HostRef = .local) -> BotStatus {
        var b = BotStatus(name: "日常管家", host: host)
        b.homeWorktreeId = host.isRemote ? nil : home
        return b
    }

    private func runner(launch: @escaping @Sendable () throws -> Data = { Fixture.data("launch_ok") }) -> ScriptedRunner {
        ScriptedRunner { args in
            if args.starts(with: ["bot", "chats"]) { return Fixture.data("chats_home") }
            if args.starts(with: ["bot", "list"]) { return Fixture.data("bot_list_local") }
            if args.starts(with: ["agent", "launch"]) { return try launch() }
            return Fixture.data("send_accepted")
        }
    }

    /// 快速派活只许两类写操作：给已有对话发消息（agent send）、在 bot 主页开新对话（agent launch）；其余只读。
    private func onlyAllowedCommands(_ calls: [[String]]) -> Bool {
        calls.allSatisfy { c in
            c.starts(with: ["agent", "send"]) || c.starts(with: ["agent", "launch"])
                || c.starts(with: ["bot", "chats"]) || c.starts(with: ["bot", "list"])
        } && !calls.flatMap { $0 }.contains { ["--now", "--focus", "--interrupt"].contains($0) }
    }

    @Test("主对话：查到主对话后用 agent send 排队发，不打断")
    func toHome() async throws {
        let r = runner()
        let got = try await MessageSender(runner: r).dispatch("整理桌面", bot: zawu(), to: .home, helper: .itself)
        #expect(r.calls.last == ["agent", "send", "--id=orca_session_id:00000000-0000-4000-8000-000000000028",
                                 "--text=整理桌面", "--json"])
        #expect(got.chatId == "00000000-0000-4000-8000-000000000028")
        #expect(onlyAllowedCommands(r.calls))
    }

    @Test("接着聊：直接发到那段对话，不查主对话")
    func toExisting() async throws {
        let r = runner()
        let got = try await MessageSender(runner: r).dispatch("继续", bot: zawu(), to: .chat(id: "c-9", title: "旧话题"), helper: .haiku)
        #expect(r.calls == [["agent", "send", "--id=orca_session_id:c-9", "--text=继续", "--json"]])
        #expect(got.chatId == "c-9")
    }

    @Test("新对话 + 它自己：在 bot 主页 agent launch，用 bot 平时的 agent、不带 --model、不加 --focus；新对话 id 取回执 outcome.sessionId")
    func newChatItself() async throws {
        let r = runner()
        let got = try await MessageSender(runner: r).dispatch("-请只回答 1+1", bot: zawu(), to: .newChat, helper: .itself)
        let launch = r.calls.first { $0.starts(with: ["agent", "launch"]) }!
        let agent = try OrcaParser.parseBotAgents(Fixture.data("bot_list_local"))["日常管家"]
        #expect(agent != nil)
        #expect(launch == ["agent", "launch", "--agent", agent!, "--surface", "chat", "--worktree", home,
                           "--prompt=-请只回答 1+1", "--json"])
        #expect(got.chatId == "00000000-0000-4000-8000-000000000073")
        #expect(onlyAllowedCommands(r.calls))
    }

    @Test("新对话 + 指定模型：直接用对应 agent + 模型启动，开场白是原话、不附「派帮手」那句")
    func newChatModel() async throws {
        let r = runner()
        _ = try await MessageSender(runner: r).dispatch("1+1 等于几", bot: zawu(), to: .newChat, helper: .haiku)
        #expect(r.calls == [["agent", "launch", "--agent", "claude", "--model", "claude-haiku-5-5", "--surface", "chat",
                             "--worktree", home, "--prompt=1+1 等于几", "--json"]])
        for (h, a, m) in [(DispatchHelper.opus, "claude", "claude-opus-5-5"), (.gemini, "antigravity", "gemini-4-neon"),
                          (.astra, "codex", "gpt-6.2-astra")] {
            #expect(h.agentAndModel! == (a, m))
        }
    }

    @Test("发到已有对话：原话原样 agent send，不附任何话、不换大脑（模型只属于新对话）")
    func existingChatSendsAsIs() async throws {
        let r = runner()
        _ = try await MessageSender(runner: r).dispatch("1+1 等于几", bot: zawu(), to: .chat(id: "c", title: "t"), helper: .haiku)
        #expect(r.calls == [["agent", "send", "--id=orca_session_id:c", "--text=1+1 等于几", "--json"]])
        #expect(onlyAllowedCommands(r.calls))
    }

    @Test("VPS 上的 bot / 不知道主页的 bot：不开新对话，一条命令都不跑")
    func noNewChatOnVps() async {
        for b in [zawu(vps), BotStatus(name: "无主页", host: .local)] {
            let r = runner()
            #expect(!b.canStartNewChat)
            do { _ = try await MessageSender(runner: r).dispatch("x", bot: b, to: .newChat, helper: .haiku); Issue.record("应拒绝") }
            catch { #expect(SendErrorText.describe(error).contains("开不了新对话")) }
            #expect(r.calls.isEmpty)
        }
    }

    @Test("VPS 上的 bot：主对话照旧带 --environment")
    func remoteHome() async throws {
        let r = runner()
        _ = try await MessageSender(runner: r).dispatch("看看备份", bot: zawu(vps), to: .home, helper: .itself)
        #expect(r.calls.contains(["bot", "chats", "--bot", "日常管家", "--json", "--environment", "demo-vps"]))
        #expect(r.calls.last!.suffix(2) == ["--environment", "demo-vps"])
    }

    @Test("worktree ps：记下每个 bot 主页的工作区选择器")
    func homeWorktree() throws {
        let ps = try OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
        #expect(ps.bots.first { $0.name == "日常管家" }?.homeWorktreeId == home)
    }

    @Test("对话一览：主对话单列，其余去掉已关闭的、按最近活动排、最多几条、标题截断")
    func chatList() throws {
        let l = try OrcaParser.parseChatList(Fixture.data("chats_home"))
        #expect(l.homeId == "00000000-0000-4000-8000-000000000028")
        #expect(l.recent.map(\.id) == ["00000000-0000-4000-8000-000000000031"])
        let many = (0..<8).map { i in
            #"{"id":"c\#(i)","title":"\#(String(repeating: "长", count: 40))\#(i)","lastActivityAt":\#(1000 + i)}"#
        }.joined(separator: ",")
        let l2 = try OrcaParser.parseChatList(Data(#"{"ok":true,"result":{"chats":[\#(many)]}}"#.utf8))
        #expect(l2.recent.map(\.id) == ["c7", "c6", "c5", "c4"])
        #expect(l2.recent.allSatisfy { $0.title.count <= 23 })
    }

    @Test("发完点开：本机精确到对话（含新开的）；VPS 只到 bot；没 id 时退到打开 bot")
    func openTarget() {
        let j = JumpTarget.botChat(bot: "甲", chatId: "x", host: .local, botId: "B1")
        let local = BotStatus(name: "甲", host: .local, jump: j)
        #expect(local.dispatchedChatTarget(chatId: "new") == .botChat(bot: "甲", chatId: "new", host: .local, botId: "B1"))
        #expect(local.dispatchedChatTarget(chatId: nil) == .botChat(bot: "甲", chatId: "", host: .local, botId: "B1"))
        let remote = BotStatus(name: "工头", host: vps, jump: .botChat(bot: "工头", chatId: "x", host: vps, botId: "B2"))
        #expect(remote.dispatchedChatTarget(chatId: "new") == .botChat(bot: "工头", chatId: "", host: vps, botId: "B2"))
        #expect(BotStatus(name: "丙", host: .local).dispatchedChatTarget(chatId: nil) == .appOnly)
    }
}
