import Foundation
import AppKit
import SwiftUI
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func spin(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

/// 刘海派活卡 / 主页卡视图：只靠 QuickDispatchModel 现有公开接口驱动，提示文案、在忙判断、限高与行数上限。
@MainActor
@Suite("刘海派活卡视图", .serialized)
struct IslandDispatchCardTests {
    private func bots() -> [BotStatus] {
        var notes = BotStatus(name: "笔记整理", host: .local, lastActivity: Date())
        notes.homeWorktreeId = "folder:notes"
        var code = BotStatus(name: "代码助手", host: .local, isWorking: true, workingTitles: ["改造"],
                             lastActivity: Date().addingTimeInterval(-60))
        code.homeWorktreeId = "folder:code"
        code.workingChatIds = ["code-home"]
        let cloud = BotStatus(name: "云端助手", host: .remote("vps"), lastActivity: Date().addingTimeInterval(-120))
        return [notes, code, cloud]
    }

    private func chats(_ bot: BotStatus) -> ChatList {
        let recent = (1...8).map { ChatSummary(id: "\(bot.name)-\($0)", title: "对话 \($0)", lastActivity: Date(),
                                                lastAsked: "交代 \($0)", lastSaid: "回复 \($0)") }
        return ChatList(home: ChatSummary(id: bot.name == "代码助手" ? "code-home" : "\(bot.name)-home", title: "主对话",
                                          lastActivity: Date(), lastAsked: "主对话交代", lastSaid: "主对话回复"),
                        recent: recent)
    }

    private func makeModel() async -> QuickDispatchModel {
        _ = NSApplication.shared
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.islandcard.\(UUID())")!, preferNewChat: true)
        m.chatLoader = { [self] in chats($0) }
        m.load(bots())
        await waitChats(m)
        return m
    }

    private func waitChats(_ m: QuickDispatchModel) async {
        let end = Date().addingTimeInterval(2)
        while m.chats == nil && Date() < end { await spin(0.01) }
    }

    private func fit<V: View>(_ v: V, width: CGFloat = 396) -> CGSize {
        let host = NSHostingView(rootView: v.frame(width: width))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test("提示行：新对话说明 / 选了模型说清谁来当 / 主对话在忙会排队（绿点）/ VPS 限制 / 已有对话不重复「它上次回」")
    func noteText() async {
        let m = await makeModel()
        #expect(m.current?.name == "笔记整理")
        #expect(m.destination == .newChat, "默认＋新对话（沿用快速派活）")
        #expect(IslandDispatchCard.note(m)?.text == "将开启一段新对话 · ⌘↵ 也可随时开新对话发")
        m.cycleModel(1)
        #expect(IslandDispatchCard.note(m)?.text.contains("Claude Opus 5.5") == true)
        m.pickDestination(2)
        #expect(m.helper == .itself, "离开新对话模型回到它自己（模型只属于新对话）")
        #expect(IslandDispatchCard.note(m) == nil, "已有对话的预览在选择行下面，提示行不重复")
        m.select(1)
        await waitChats(m)
        m.pickDestination(0)
        let busy = IslandDispatchCard.note(m)
        #expect(busy?.busy == true && busy?.text.contains("排队") == true)
        m.select(2)
        await waitChats(m)
        #expect(m.destinations.contains(.newChat) == false, "VPS 机器人没有新对话")
        #expect(IslandDispatchCard.note(m)?.text.contains("VPS") == true)
    }

    @Test("在忙判断：只看这段对话本身；新对话永远不忙")
    func busyPerChat() {
        let code = bots()[1]
        let list = chats(code)
        #expect(IslandDispatchCard.isBusy(.home, bot: code, chats: list))
        #expect(!IslandDispatchCard.isBusy(.home, bot: code, chats: nil), "对话一览没到不提示")
        #expect(!IslandDispatchCard.isBusy(.newChat, bot: code, chats: list))
        #expect(!IslandDispatchCard.isBusy(.chat(id: "代码助手-1", title: "x"), bot: code, chats: list))
        #expect(IslandDispatchCard.isBusy(.chat(id: "code-home", title: "x"), bot: code, chats: list))
    }

    @Test("占位文字与标题：全中文，新对话说清换人换对话的键")
    func placeholders() {
        let b = bots()[0]
        #expect(IslandDispatchCard.placeholder(bot: b, destination: .newChat) == "给 笔记整理 开新对话派活（←→ 换人，↑↓ 换对话）")
        #expect(IslandDispatchCard.placeholder(bot: b, destination: .chat(id: "1", title: "周末")) == "发到 笔记整理 · 周末…")
        #expect(IslandDispatchCard.placeholder(bot: nil, destination: .home) == "现在没有可以派活的机器人")
        #expect(IslandDispatchCard.title(.newChat) == "＋新对话")
    }

    @Test("下拉列表在卡片内展开、限高可滚动：再多对话卡片也只长到上限")
    func dropdownIsCapped() async {
        let m = await makeModel()
        let closed = fit(IslandDispatchCard(model: m))
        m.toggleMenu(.destination)
        #expect(m.menu == .destination)
        let open = fit(IslandDispatchCard(model: m, listMaxHeight: 156))
        #expect(open.height > closed.height + 40, "列表确实在卡片里展开")
        #expect(open.height <= closed.height + 156 + 8, "10 段对话也只占到限高")
        m.toggleMenu(.bot)
        #expect(m.menu == .bot)
        let bot = fit(IslandDispatchCard(model: m))
        #expect(bot.height > closed.height)
    }

    @Test("主页卡用精简派活（无底部键位行），完整派活页多一行键位提示与打开 Orca")
    func compactIsShorter() async {
        let m = await makeModel()
        let compact = fit(IslandDispatchCard(model: m, compact: true))
        let full = fit(IslandDispatchCard(model: m))
        #expect(full.height > compact.height)
    }

    @Test("倒数中：输入框换成「撤销」条，卡片不因此长高")
    func countingReplacesComposer() async {
        let m = await makeModel()
        let idle = fit(IslandDispatchCard(model: m))
        let counting = fit(IslandDispatchCard(model: m, status: .counting(until: Date().addingTimeInterval(3)), pendingText: "派个活"))
        #expect(counting.height <= idle.height + 1)
    }

    @Test("源码守卫：卡片视图不自己发送、不装键盘监听，只通过回调交出去")
    func viewsDoNotSend() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/OrcaBotMonitor")
        for f in ["IslandDispatchCard.swift", "NotchIslandDispatchViews.swift"] {
            let code = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
                .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for banned in [".send(", "dispatch(", "ReplyCenter", "addLocalMonitorForEvents", "addGlobalMonitorForEvents", "Timer"] {
                #expect(!code.contains(banned), "\(f) 里不该出现 \(banned)")
            }
        }
    }
}
