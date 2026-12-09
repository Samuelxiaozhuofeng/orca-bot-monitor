import Foundation
import Testing
@testable import OrcaMonitorCore

/// 刘海「在忙」页实时动作：解析 worktree ps 动作字段、翻成人话防露怯、收起态隔离、在忙页加快对话信号间隔。
@Suite("刘海在忙动作：解析、人话翻译与调度间隔")
struct BusyActivityTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    // MARK: - 翻车点 3：人话翻译不露怯（绝不泄露命令全文、密钥环境变量、目录路径）

    @Test("命令类工具一律显示「运行命令」，绝不泄露原始命令或环境变量密钥")
    func commandToolsHideRawInputAndSecrets() {
        let secretCmd = #"API_KEY=sk-live-secret-999 cd "/Users/samdagreat/private/repo" && sed -n '1,80p' config.env"#
        for tool in ["Bash", "execute", "shell", "run_command", "exec_command"] {
            let text = BusyActivity.describe(LiveActivity(toolName: tool, toolInput: secretCmd))
            #expect(text == "运行命令", "工具 \(tool) 应翻成运行命令")
            #expect(!text.contains("sk-live-secret"))
            #expect(!text.contains("API_KEY"))
            #expect(!text.contains("/Users/"))
            #expect(!text.contains("sed"))
        }
        #expect(BusyActivity.activityLine(LiveActivity(toolName: "Bash", toolInput: secretCmd)) == "正在：运行命令")
    }

    @Test("读文件 / 搜索类与改文件类只取文件名，绝不泄露目录路径或敏感参数")
    func fileToolsShowOnlyFilenameWithoutDirectory() {
        let absPath = "/Users/samdagreat/secret-workspace/Sources/OrcaMonitorCore/Parsing.swift"
        let readText = BusyActivity.describe(LiveActivity(toolName: "Read", toolInput: absPath))
        #expect(readText == "查看文件 Parsing.swift")
        #expect(!readText.contains("/Users/"))
        #expect(!readText.contains("secret-workspace"))
        #expect(!readText.contains("OrcaMonitorCore"))

        let readFileJson = #"{"Path":"/Users/samdagreat/private/NotchIsland.swift","StartLine":1}"#
        #expect(BusyActivity.describe(LiveActivity(toolName: "read_file", toolInput: readFileJson)) == "查看文件 NotchIsland.swift")

        let truncatedPath = "…/orca-bot-monitor/arapaima/Tests/BusyActivityTests.swift:12-40"
        #expect(BusyActivity.describe(LiveActivity(toolName: "Grep", toolInput: truncatedPath)) == "查看文件 BusyActivityTests.swift")

        // 搜索词含密钥赋值或通配符时，不露原串，干净退成「查看文件」。
        let grepSecret = BusyActivity.describe(LiveActivity(toolName: "Grep", toolInput: "OPENAI_API_KEY=sk-123456"))
        #expect(grepSecret == "查看文件")
        #expect(!grepSecret.contains("OPENAI") && !grepSecret.contains("sk-123456"))

        let globWildcard = BusyActivity.describe(LiveActivity(toolName: "Glob", toolInput: "Sources/**/*.swift"))
        #expect(globWildcard == "查看文件")

        let editText = BusyActivity.describe(LiveActivity(toolName: "Edit", toolInput: absPath))
        #expect(editText == "修改文件 Parsing.swift")
        #expect(!editText.contains("secret-workspace"))

        let patchInput = "*** Begin Patch\n*** Update File: /Users/private/dir/Theme.swift\n@@ -1,3 +1,3 @@\n-SECRET=old\n+SECRET=new"
        let patchText = BusyActivity.describe(LiveActivity(toolName: "apply_patch", toolInput: patchInput))
        #expect(patchText == "修改文件 Theme.swift")
        #expect(!patchText.contains("SECRET") && !patchText.contains("/Users/private"))

        #expect(BusyActivity.describe(LiveActivity(toolName: "Write", toolInput: nil)) == "修改文件")
    }

    @Test("派帮手、上网、未知工具、无工具思考中、在跑帮手数与刚说一行")
    func otherCategoriesChildrenAndLastSaid() {
        #expect(BusyActivity.describe(LiveActivity(toolName: "Agent", toolInput: "侦察：工人消息算未读的来源")) == "派帮手：侦察：工人消息算未读的来源")
        #expect(BusyActivity.describe(LiveActivity(toolName: "Task", toolInput: #"{"description":"并行排查省电日志","prompt":"很长很长的底层指令"}"#)) == "派帮手：并行排查省电日志")

        let web = BusyActivity.describe(LiveActivity(toolName: "WebSearch", toolInput: "https://internal.secret.local/token=abc"))
        #expect(web == "上网查资料")
        #expect(!web.contains("internal.secret"))
        #expect(BusyActivity.describe(LiveActivity(toolName: "WebFetch", toolInput: "https://example.com")) == "上网查资料")

        let unknown = BusyActivity.describe(LiveActivity(toolName: "CustomDeployTool", toolInput: "TOKEN=super-secret /etc/shadow"))
        #expect(unknown == "使用 CustomDeployTool")
        #expect(!unknown.contains("super-secret") && !unknown.contains("/etc/shadow"))

        #expect(BusyActivity.describe(LiveActivity(toolName: nil, toolInput: nil)) == "思考中")
        #expect(BusyActivity.describe(nil) == "思考中")

        let withChildren = LiveActivity(toolName: "Bash", toolInput: "swift test", runningChildren: 2)
        #expect(BusyActivity.activityLine(withChildren) == "正在：运行命令 · 2 个帮手在跑")

        let thinkingWithChild = LiveActivity(toolName: nil, toolInput: nil, runningChildren: 1)
        #expect(BusyActivity.activityLine(thinkingWithChild) == "正在：思考中 · 1 个帮手在跑")

        let said = LiveActivity(toolName: "Bash", lastSaid: "**第一行完成**\n接下来跑一遍全套测试并核对截图效果。")
        #expect(BusyActivity.lastSaidLine(said) == "刚说：第一行完成 接下来跑一遍全套测试并核对截图效果。")
        #expect(BusyActivity.lastSaidLine(LiveActivity(toolName: "Bash", lastSaid: "   ")) == nil)
    }

    @Test("返修 1：派帮手描述含路径、变量赋值、环境变量、管道重定向或反引号时只显示「派帮手」，不露路径和密钥")
    func agentToolHidesSuspiciousDescriptions() {
        let suspicious = [
            "/Users/demo/private/report.txt",
            "读取 /Users/demo/private/report.txt",
            "~/private/secret.md",
            #"C:\Users\demo\secret.txt"#,
            "API_KEY=demo-token",
            "执行 API_KEY=demo-token 巡检",
            "检查 $OPENAI_API_KEY 状态",
            "cat log | grep err",
            "echo ok > out.txt",
            "执行 `whoami` 核对权限",
            #"{"description":"/Users/demo/private/report.txt"}"#,
            #"{"description":"API_KEY=demo-token"}"#,
        ]
        for raw in suspicious {
            let line = BusyActivity.activityLine(LiveActivity(toolName: "Agent", toolInput: raw))
            #expect(line == "正在：派帮手", "可疑描述不应显示：\(raw) → \(line)")
            #expect(!line.contains("/Users/demo"))
            #expect(!line.contains("report.txt"))
            #expect(!line.contains("demo-token"))
            #expect(!line.contains("API_KEY"))
        }
        // 正常人话描述照常显示。
        #expect(BusyActivity.activityLine(LiveActivity(toolName: "Agent", toolInput: "侦察：工人消息算未读的来源"))
                == "正在：派帮手：侦察：工人消息算未读的来源")
    }

    // MARK: - worktree ps 解析

    @Test("parsePS 读取在忙对话与工人的 toolName / toolInput / lastAssistantMessage / 在跑 children")
    func parsePSExtractsLiveActivity() throws {
        let json = """
        {
          "ok": true,
          "result": {
            "worktrees": [
              {
                "bot": "开发助手",
                "botHome": true,
                "worktreeId": "folder:dev",
                "agents": [
                  {
                    "orcaSessionId": "chat-live-1",
                    "state": "working",
                    "stateStartedAt": 1700000100000,
                    "updatedAt": 1700000200000,
                    "toolName": "Edit",
                    "toolInput": "/Users/sam/repo/Sources/NotchIsland.swift",
                    "lastAssistantMessage": "正在补齐在忙页的动作显示。",
                    "activity": {"title": "刘海动态岛改造"},
                    "children": [
                      {"description": "子任务1", "state": "running", "operation": {"toolName": "Read"}},
                      {"description": "子任务2", "state": "completed", "operation": {"toolName": "Bash"}},
                      {"description": "子任务3", "state": "working", "operation": {"toolName": "Grep"}}
                    ]
                  }
                ]
              },
              {
                "bot": "开发助手",
                "botHome": false,
                "worktreeId": "wt-1",
                "workspaceKind": "git",
                "agents": [
                  {
                    "orcaSessionId": "worker-1",
                    "state": "working",
                    "stateStartedAt": 1700000150000,
                    "updatedAt": 1700000210000,
                    "toolName": "execute",
                    "toolInput": "SECRET=123 swift test",
                    "activity": {"title": "施工：补测试"},
                    "children": []
                  }
                ]
              }
            ]
          }
        }
        """
        let ps = try OrcaParser.parsePS(Data(json.utf8), host: .local)
        let bot = try #require(ps.bots.first)
        let live = try #require(bot.workingActivities["chat-live-1"])
        #expect(live.toolName == "Edit")
        #expect(live.toolInput == "/Users/sam/repo/Sources/NotchIsland.swift")
        #expect(live.lastSaid == "正在补齐在忙页的动作显示。")
        #expect(live.runningChildren == 2, "只统计在跑的 children，已完成的不算")

        let worker = try #require(bot.workers.first)
        #expect(worker.liveActivity?.toolName == "execute")

        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: ps.bots)], takenAt: Self.t0)
        // 收起态（includeBusyActivity: false）：绝不带动作字段。
        let collapsed = NotchIsland.build(snap, now: Self.t0, includeBusyActivity: false)
        #expect(collapsed.busy.first?.activity == nil)
        #expect(collapsed.busy.first?.lastSaid == nil)
        #expect(collapsed.busy.first?.workers.first?.action == nil)

        // 展开在忙页（includeBusyActivity: true）：带人话动作、刚说与工人短动作。
        let expanded = NotchIsland.build(snap, now: Self.t0, includeBusyActivity: true)
        #expect(expanded.busy.first?.activity == "正在：修改文件 NotchIsland.swift · 2 个帮手在跑")
        #expect(expanded.busy.first?.lastSaid == "刚说：正在补齐在忙页的动作显示。")
        #expect(expanded.busy.first?.workers.first?.action == "运行命令")
    }

    @Test("机器人自己不在干、只有工人在干时：机器人行不造假「正在：思考中」，进度靠工人子行显示")
    func workerOnlyBotShowsWorkerActionOnly() {
        let w = WorkerStatus(sessionId: "w1", botName: "代码助手", host: .local, role: "施工工人", title: "跑测试",
                             isWorking: true, stateSince: Self.t0.addingTimeInterval(-120), lastSaid: nil, jump: .appOnly,
                             liveActivity: LiveActivity(toolName: "Bash", toolInput: "scripts/test.sh"))
        let bot = BotStatus(name: "代码助手", host: .local, isWorking: false, workers: [w])
        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: [bot])], takenAt: Self.t0)
        let expanded = NotchIsland.build(snap, now: Self.t0, includeBusyActivity: true)
        #expect(expanded.busy.first?.activity == nil)
        #expect(expanded.busy.first?.lastSaid == nil)
        #expect(expanded.busy.first?.workers.first?.action == "运行命令")
    }

    // MARK: - RefreshPlanner：在忙页期间加快对话库信号间隔，离开立刻恢复

    @Test("watchingBusy 只缩短对话库信号最小间隔到 3 秒，不改 windowsOpen / 定时频率 / 事项间隔，离开立刻恢复 15 秒")
    func watchingBusyShrinksOnlySessionsGapAndRestoresImmediately() {
        var p = RefreshPlanner(interval: 30)
        p.conditions.localActive = true
        p.conditions.onBattery = true
        _ = p.take(now: Self.t0)

        // 正常状态：对话库信号受 15 秒最小间隔限制。
        #expect(p.effectiveSessionsGap == 15)
        p.signal(.sessions, at: Self.at(2))
        #expect(p.nextDue(busy: .init(remote: true)) == Self.at(15))

        // 进入「在忙」页：对话库信号缩到 3 秒，windowsOpen 仍是 false，定时与事项间隔不变。
        p.conditions.watchingBusy = true
        #expect(!p.conditions.windowsOpen)
        #expect(p.localEvery == 30)
        #expect(p.remoteEvery == 60)
        #expect(p.effectiveSessionsGap == 3)
        #expect(p.nextDue(busy: .init(remote: true)) == Self.at(3.5))
        let fast = p.take(now: Self.at(3.5), busy: .init(remote: true))
        #expect(fast.local == .init(items: false, full: false, botList: false))

        // 连续每 2 秒有对话库变动，受 3 秒最小间隔与 3 秒上限约束，只读忙闲（items 仍是 false，仍受 20 秒限制）。
        p.signal(.sessions, at: Self.at(4))
        p.signal(.items, at: Self.at(4))
        p.signal(.sessions, at: Self.at(6))
        #expect(p.nextDue(busy: .init(remote: true)) == Self.at(7))
        let second = p.take(now: Self.at(7), busy: .init(remote: true))
        #expect(second.local == .init(items: false, full: false, botList: false))

        // 离开「在忙」页：下一条信号立刻恢复 15 秒间隔（7 + 15 = 22s），绝不继续 3 秒读。
        p.conditions.watchingBusy = false
        #expect(p.effectiveSessionsGap == 15)
        p.signal(.sessions, at: Self.at(9))
        // 事项信号从 t0 起满 20s（20s）先于对话库 22s；再测单独对话库信号。
        var p2 = RefreshPlanner(interval: 30)
        p2.conditions.localActive = true
        _ = p2.take(now: Self.t0)
        p2.conditions.watchingBusy = true
        p2.signal(.sessions, at: Self.at(2))
        _ = p2.take(now: Self.at(3.5), busy: .init(remote: true))
        p2.signal(.sessions, at: Self.at(5))
        #expect(p2.nextDue(busy: .init(remote: true)) == Self.at(6.5))
        // 还没到 6.5s 就离开在忙页：立刻推回 3.5 + 15 = 18.5s！
        p2.conditions.watchingBusy = false
        #expect(p2.nextDue(busy: .init(remote: true)) == Self.at(18.5))
    }

    @Test("在忙页开着但对话库没动静：不产生任何额外读取")
    func watchingBusyWithoutFileSignalsDoesNotPoll() {
        var p = RefreshPlanner(interval: 30)
        p.conditions.localActive = true
        _ = p.take(now: Self.t0)
        p.conditions.watchingBusy = true
        #expect(p.nextDue(busy: .init(remote: true)) == Self.at(30), "没有文件信号时仍按正常 30 秒，绝不空转轮询")
    }
}
