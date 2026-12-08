import Foundation
import OrcaMonitorCore

/// 特殊状态的假数据（读取中 / 全空 / 本机连不上 / VPS 连不上 / 演示态）。
@MainActor
enum DebugStates {
    static func apply(_ name: String, to store: MonitorStore) {
        let vps = HostRef.remote("vps")
        let bots = [
            BotStatus(name: "示例助手", host: .local, isWorking: true, workingTitles: ["整理本周的待办"],
                      workingSince: Date().addingTimeInterval(-540)),
            BotStatus(name: "示例管家", host: .local, lastActivity: Date().addingTimeInterval(-1500),
                      lastSaid: "都处理好了，可以放心用。"),
        ]
        switch name {
        case "loading": store.debugFreeze(hosts: [], loaded: false)
        case "empty": store.debugFreeze(hosts: [HostSnapshot(host: .local, reachable: true)], loaded: true)
        case "down":
            store.debugFreeze(hosts: [.unreachable(.local, elapsed: 1, error: "连不上")], loaded: true)
        case "vps-down":
            store.debugFreeze(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots),
                                      .unreachable(vps, elapsed: 10, error: "超时")], loaded: true)
        case "vps-loading":
            store.debugFreeze(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots),
                                      HostSnapshot(host: vps, reachable: false, isLoading: true)], loaded: true)
        case "vps-down-empty":
            store.debugFreeze(hosts: [HostSnapshot(host: .local, reachable: true),
                                      .unreachable(vps, elapsed: 10, error: "超时")], loaded: true)
        case "demo": store.debugFreeze(hosts: demo(full: false), loaded: true)
        case "demo-full": store.debugFreeze(hosts: demo(full: true), loaded: true)
        case "showcase": store.debugFreeze(hosts: showcase(), loaded: true)
        default: break
        }
    }

    private static func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }

    private static func worker(_ id: String, _ role: String, _ title: String, bot: String?, minutes: Double) -> WorkerStatus {
        WorkerStatus(sessionId: id, botName: bot, host: .local, role: role, title: title, isWorking: true,
                     stateSince: ago(minutes), lastSaid: nil, jump: .appOnly)
    }

    /// 设计稿那一屏的数据。
    private static func demo(full: Bool) -> [HostSnapshot] {
        let vps = HostRef.remote("demo-vps")
        var local: [BotStatus] = [
            BotStatus(name: "代码助手", host: .local, lastActivity: ago(0.5), hasUnread: true,
                      unreadSummary: "新版已运行，请从菜单栏打开面板，帮忙确认效果。",
                      workers: [worker("w1", "施工工人", "暂缓提交，等负责人通知", bot: "代码助手", minutes: 0.5)],
                      unreadChats: [UnreadChat(sessionId: "demo-code", marker: "demo-code@1",
                                               summary: "新版已运行，请从菜单栏打开面板，帮忙确认效果。",
                                               updatedAt: ago(0.5), jump: .appOnly)]),
            BotStatus(name: "日常管家", host: .local, lastActivity: ago(10), lastSaid: "三封邮件都回了，本周待办整理成了一张清单，放在桌面上。"),
            BotStatus(name: "媒体助手", host: .local, lastActivity: ago(23),
                      lastSaid: "已经合进主分支：播放页现在支持倍速切换，快捷键和原来一样，测试全部通过。", lastTopic: "播放页加倍速切换"),
            BotStatus(name: "项目总管", host: .local, lastActivity: ago(38), lastSaid: "三个项目的周报已写好，没有需要你处理的事。",
                      lastTopic: "本周周报"),
            BotStatus(name: "系统巡检", host: .local, lastActivity: ago(111), lastSaid: "例行巡检完成：磁盘还剩 212 GB，没有发现异常。"),
            BotStatus(name: "笔记助手", host: .local, lastActivity: ago(121)),
            BotStatus(name: "运维助手", host: .local, lastActivity: ago(184), lastSaid: "备份脚本已修好，今晚会按时跑。"),
        ]
        var remote = [BotStatus(name: "云端助手", host: vps, lastActivity: ago(169),
                                lastSaid: "工人交回的改动已经审完并合并，全量测试全部通过。", lastTopic: "修复夜间同步异常")]
        var items: [NeedsYouItem] = []
        var loose: [WorkerStatus] = []
        if full {
            local[1] = BotStatus(name: "日常管家", host: .local, isWorking: true,
                                 workingTitles: ["整理本周的待办", "回复三封邮件"], workingSince: ago(9))
            local[1].workingChatIds = ["demo-home"]
            local[0].workers.append(worker("w2", "审查工人", "核对界面改动有没有漏掉的功能，逐项对照验收清单", bot: "代码助手", minutes: 42))
            local.append(BotStatus(name: "新来的帮手", host: .local, lastActivity: ago(60 * 30)))
            local.append(BotStatus(name: "文档助手", host: .local, lastActivity: ago(60 * 80)))
            remote[0] = BotStatus(name: "云端助手", host: vps, isWorking: true, workingTitles: ["排查夜间备份失败"],
                                  workingSince: ago(125))
            items = [NeedsYouItem(uid: "i1", questionKey: "q1", botName: "笔记助手", host: .local,
                                  title: "摘要卡片新增「简洁模式」后，默认用哪种？", summary: "两种排版都做好了，默认值需要你定。",
                                  updatedAt: ago(3), jump: .appOnly, chatId: "demo-chat-1",
                                  fullText: """
                                  ## 两种卡片样式对比

                                  **标准** 和 *简洁* 两种样式都已经实现并跑通测试，详见 [设计对照说明](https://example.com/layout)。当前默认展示的是 `标准` 样式，如果直接切默认值，已有列表打开后会立刻变样。

                                  > 建议：默认保持标准样式，把「简洁模式」放进偏好设置里按需切换。

                                  | 样式 | 信息密度 | 已有视图影响 |
                                  | --- | :---: | --- |
                                  | 标准（现行） | 适中 | 无变化 |
                                  | 简洁（新增） | 更紧凑 | 整体布局收紧 |

                                  你想让新建和已有视图默认用哪种？
                                  """,
                                  decisions: [Decision(prompt: "默认用哪种样式？", options: [
                                      .init(label: "默认保持标准样式，简洁模式放在设置里可选", recommended: true),
                                      .init(label: "默认改成简洁模式"), .init(label: "第一次打开时弹出来让我选")])]),
                     NeedsYouItem(uid: "i2", questionKey: "q2", botName: "媒体助手", host: .local,
                                  title: "导出缓存文件要保留多久？", summary: "缓存现在一直留着，占空间越来越大。",
                                  updatedAt: ago(5), jump: .appOnly, chatId: "demo-chat-2",
                                  fullText: "导出缓存现在一直留在电脑上，一个月大约占 2 GB。你想保留多久？告诉我天数，或者说「一直留」。")]
            loose = [worker("w3", "施工工人", "给旧项目补一遍自动检查", bot: "系统巡检", minutes: 15)]
        }
        for i in local.indices { local[i].homeWorktreeId = "folder:demo-\(i)" }
        return [HostSnapshot(host: .local, reachable: true, bots: local, looseWorkers: loose, needsYou: items),
                HostSnapshot(host: vps, reachable: true, bots: remote)]
    }

    /// 开源展示与 README 截图用的全虚构示例数据（不含任何真实机器人名、项目名或对话内容）。
    private static func showcase() -> [HostSnapshot] {
        let vps = HostRef.remote("demo-vps")
        var local: [BotStatus] = [
            BotStatus(name: "代码助手", host: .local, lastActivity: ago(1), hasUnread: true,
                      unreadSummary: "新版本已通过全部检查，可以打开看看界面和交互效果。",
                      workers: [worker("sw1", "施工工人", "补充边界场景测试并复查打包脚本", bot: "代码助手", minutes: 3)],
                      unreadChats: [UnreadChat(sessionId: "showcase-code", marker: "showcase-code@1",
                                               summary: "新版本已通过全部检查，可以打开看看界面和交互效果。",
                                               updatedAt: ago(1), jump: .appOnly)]),
            BotStatus(name: "日程管家", host: .local, isWorking: true,
                      workingTitles: ["整理本周待办与会议纪要"], workingSince: ago(8)),
            BotStatus(name: "笔记整理", host: .local, lastActivity: ago(18),
                      lastSaid: "已把本周 12 条读书笔记按主题归档，生成了目录索引。", lastTopic: "读书摘录归类"),
            BotStatus(name: "文档助手", host: .local, lastActivity: ago(42),
                      lastSaid: "安装步骤和常见问题已经补齐，格式全部检查通过。", lastTopic: "更新使用手册"),
            BotStatus(name: "系统巡检", host: .local, lastActivity: ago(95),
                      lastSaid: "例行检查完成：磁盘空间充足，本机服务运行正常。"),
        ]
        local[1].workingChatIds = ["demo-home"]
        for i in local.indices { local[i].homeWorktreeId = "folder:showcase-\(i)" }
        let remote = [BotStatus(name: "云端助手", host: vps, lastActivity: ago(125),
                                lastSaid: "远程定时任务与构建检查已完成，没有异常告警。", lastTopic: "夜间定时任务")]
        let items = [NeedsYouItem(
            uid: "showcase-i1", questionKey: "showcase-q1", botName: "文档助手", host: .local,
            title: "默认定时检查间隔设成多少秒？", summary: "三种档位都已测通，默认值等你拍板。",
            updatedAt: ago(4), jump: .appOnly, chatId: "showcase-chat-1",
            fullText: "三种定时检查档位都已验证完成，默认推荐 30 秒（兼顾省电与响应速度）。你想设成哪一档？",
            decisions: [Decision(prompt: "默认检查间隔用哪一档？", options: [
                .init(label: "每 30 秒（均衡省电）", recommended: true),
                .init(label: "每 15 秒"), .init(label: "每 60 秒"),
            ])]
        )]
        return [HostSnapshot(host: .local, reachable: true, bots: local, needsYou: items),
                HostSnapshot(host: vps, reachable: true, bots: remote)]
    }
}

/// 摆假数据时用的假发送器：不碰真实 Orca，等 0.8 秒后假装 Orca 接下了消息（消息内容写进日志，方便核对）。
struct DebugSendRunner: CommandRunning {
    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        AppLog.info("【调试，未真发】orca " + args.joined(separator: " "))
        try? await Task.sleep(nanoseconds: 800_000_000)
        if args.starts(with: ["agent", "read"]) {
            let markdown = """
            ## 新版发布检查清单

            新版已运行，请从菜单栏点开面板确认效果；完整说明见 [更新日志](https://example.com/changelog)。

            - **悬停全文**：在未读或拍板卡上停 `0.4s` 浮出，移入浮卡不闪退
            - *Markdown 排版*：支持标题、列表、引用、代码块与表格
            - [x] 本机「标为已读」与「回复」入口已接通

            > 注意：「标为已读」只在本机收起，不会改动 Orca 里的对话。

            ```swift
            let full = try await reader.readLastReply(
                sessionId: sid, marker: marker, host: host
            )
            ```

            | 模块 | 状态 | 耗时 |
            | --- | :---: | ---: |
            | 单元测试 | 通过 | 4.1s |
            | 本机安装 | 已启动 | 2.0s |
            """
            let escaped = (try? JSONSerialization.data(withJSONObject: [markdown])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
            return Data(#"{"ok":true,"result":{"orcaSessionId":"demo-code","kind":"chat","agent":"claude","source":"chat","entries":[{"kind":"tool","name":"Bash","state":"completed"},{"kind":"message","role":"assistant","text":\#(escaped)}],"limited":true,"state":"done"}}"#.utf8)
        }
        if args.starts(with: ["bot", "chats"]) {
            return Data(#"{"ok":true,"result":{"chats":[{"id":"demo-home","home":true,"homeOf":"owner","lastAsked":"把本周进展整理成一页摘要","lastSaid":"好的，已按模块整理成 **一页摘要**，随时可以查看。","lastActivityAt":1796608860224},{"id":"demo-c1","title":"整理发布说明","lastActivityAt":1796570222473,"lastAsked":"写一版简洁的更新日志","lastSaid":"初稿已完成，包含 **3 项新功能** 和安装提示。"},{"id":"demo-c2","title":"排查构建缓存","lastActivityAt":1796575935733,"lastAsked":"检查为什么二次编译变慢","lastSaid":"已定位到缓存配置问题，清理后恢复正常。"}]}}"#.utf8)
        }
        if CommandLine.arguments.contains("--debug-send-fail") {
            return Data(#"{"ok":false,"error":{"message":"No agent orca_session_id:demo on this Orca."}}"#.utf8)
        }
        if args.starts(with: ["agent", "launch"]) {
            return Data(#"{"ok":true,"result":{"outcome":{"kind":"structured","sessionId":"demo-new"},"prompt":{"delivery":"submit","outcome":"journaled"},"operationId":"demo-op"}}"#.utf8)
        }
        if args.starts(with: ["bot", "list"]) {
            return Data(#"{"ok":true,"result":{"bots":[{"name":"日常管家","agent":"antigravity"},{"name":"媒体助手","agent":"claude"}]}}"#.utf8)
        }
        return Data(#"{"ok":true,"result":{"status":"accepted"}}"#.utf8)
    }
}
