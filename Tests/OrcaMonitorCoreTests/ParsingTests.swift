import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("解析真实 CLI 样本")
struct ParsingTests {
    let local = try! OrcaParser.parsePS(Fixture.data("ps_local"), host: .local)
    let vpsResult = try! OrcaParser.parsePS(Fixture.data("ps_vps"), host: .remote("demo-vps"))

    func bot(_ name: String, in r: OrcaParser.PSResult) -> BotStatus { r.bots.first { $0.name == name }! }

    @Test("本机列出全部 7 个 bot，包括没有工作区活动的")
    func allLocalBots() {
        #expect(Set(local.bots.map(\.name)) == ["系统巡检", "运维助手", "代码助手", "项目总管", "笔记助手", "媒体助手", "日常管家"])
        #expect(local.bots.allSatisfy { $0.host == .local })
    }

    @Test("bot 忙闲：主页里有聊天在干活就算忙，并给出在忙的聊天标题")
    func botWorkingState() {
        let boss = bot("项目总管", in: local)
        #expect(boss.isWorking)
        #expect(boss.workingTitles == ["示例任务5"])
        #expect(boss.workingSince == ms(1796569532796))
        let coder = bot("代码助手", in: local)
        #expect(coder.isWorking)
        #expect(coder.workingTitles.contains("主聊天"))
        #expect(bot("日常管家", in: local).isWorking)
        #expect(!bot("系统巡检", in: local).isWorking)
        #expect(!bot("媒体助手", in: local).isWorking)
    }

    @Test("工人归属到所属 bot，带角色、活跃起点和跳转位置")
    func workersBelongToBots() {
        let coder = bot("代码助手", in: local)
        let w = coder.workingWorkers.first!
        #expect(w.sessionId == "00000000-0000-4000-8000-000000000039")
        #expect(w.role == "施工工人")
        #expect(w.botName == "代码助手")
        #expect(w.stateSince == ms(1796569513509))
        #expect(w.title == "项目 demo-project")
        if case .worktree(let id, .local) = w.jump { #expect(id.hasSuffix("sample-monitor/wt-1")) }
        else { Issue.record("工人应跳到它的工作区") }

        let video = bot("媒体助手", in: local)
        #expect(video.workers.count == 4)
        #expect(video.workers.filter { $0.role == "审查工人" }.count == 2)
        #expect(video.workingWorkers.isEmpty)
        #expect(!video.isBusy)
    }

    @Test("未读：bot 主页里有没看的回复")
    func unread() {
        let video = bot("媒体助手", in: local)
        #expect(video.hasUnread)
        #expect(video.unreadSummary?.hasPrefix("示例回复") == true)
        if case .botChat(let b, let chat, .local, let id, nil) = video.jump {
            #expect(b == "媒体助手"); #expect(chat == "00000000-0000-4000-8000-000000000035")
            #expect(id == "00000000-0000-4000-8000-000000000077")
        } else { Issue.record("应跳到 bot 的聊天") }
        #expect(!bot("系统巡检", in: local).hasUnread)
    }

    @Test("最后活跃时间和最后一句话")
    func lastActivity() {
        let keeper = bot("系统巡检", in: local)
        #expect(keeper.lastActivity == ms(1796568536505))
        #expect(keeper.lastSaid == nil) // 样本里它最后一句是空的
        #expect(bot("笔记助手", in: local).lastSaid?.hasPrefix("示例回复") == true)
        // 主页工作区时间戳为 0 时退回用聊天的更新时间
        #expect(bot("笔记助手", in: local).lastActivity == ms(1796567947575))
    }

    @Test("从本机结果里发现远程环境 demo-vps")
    func discoverRemote() {
        #expect(local.remoteEnvironments == ["demo-vps"])
    }

    @Test("VPS：远程 bot 带远程标记，不归属 bot 的会话单独列出")
    func vps() {
        #expect(vpsResult.bots.map(\.name) == ["云端助手"])
        let foreman = vpsResult.bots[0]
        #expect(foreman.host == .remote("demo-vps"))
        #expect(foreman.host.badge == "VPS")
        #expect(!foreman.isBusy)
        #expect(foreman.lastSaid != nil)
        if case .botChat(_, _, .remote("demo-vps"), "00000000-0000-4000-8000-000000000005", _) = foreman.jump {} else { Issue.record("远程 bot 跳转要带环境") }
        #expect(vpsResult.looseWorkers.count == 1)
        #expect(vpsResult.remoteEnvironments.isEmpty)
    }

    @Test("等你拍板：只取 needs_you，带摘要和所在聊天")
    func needsYou() throws {
        let items = try OrcaParser.parseNeedsYou(Fixture.data("items_needs_you"), host: .local)
        #expect(items.count == 2)
        #expect(items.map(\.title) == ["示例任务24", "示例任务20"])
        let it = items[0]
        #expect(it.botName == "媒体助手")
        #expect(it.questionKey.hasSuffix("#e275"))
        #expect(it.summary?.hasPrefix("示例摘要") == true)
        if case .botChat(_, let chat, _, let id, let num) = it.jump {
            #expect(chat == "00000000-0000-4000-8000-000000000035")
            #expect(id == "00000000-0000-4000-8000-000000000077")
            #expect(num == 22)
        } else { Issue.record("事项应跳到它所在的 bot") }
        #expect(try OrcaParser.parseNeedsYou(Fixture.data("items_none"), host: .local).isEmpty)
    }

    @Test("orca 返回失败信封时报错，而不是当成空")
    func errorEnvelope() {
        #expect(throws: CLIError.self) { try OrcaParser.parseNeedsYou(Fixture.data("error_no_bot"), host: .local) }
        #expect(throws: CLIError.self) { try OrcaParser.parsePS(Data("not json".utf8), host: .local) }
    }

    @Test("工人任务标题去掉套话")
    func describeWorker() {
        let r = OrcaParser.describeWorker(title: "角色：独立审查员，只读，不改代码，不派工人。项目 sample-media。", repo: nil)
        #expect(r.role == "审查工人")
        #expect(r.task == "项目 sample-media")
        let empty = OrcaParser.describeWorker(title: "角色：施工工人。不再派工人。", repo: "orca-bot-monitor")
        #expect(empty.role == "施工工人")
        #expect(empty.task == "项目 orca-bot-monitor")
    }
}
