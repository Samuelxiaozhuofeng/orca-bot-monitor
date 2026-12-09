import AppKit
import OrcaMonitorCore

/// 刘海第二期的调试姿态（配 `--debug-state=island --debug-island=<姿态> --debug-shot=… --debug-shot-target=island`，背后画图，不上屏）：
/// - `dispatch-tab`：岛有内容时的「派活」页签（新对话 + 选了模型）；`dispatch-counting`：派活倒数中
/// - `dispatch-existing`：派活发到已有对话（两行预览）；`dispatch-dropdown`：对话下拉展开
/// - `home`：空闲主页卡；`home-reply`：主页卡里点开一条刚忙完的回复框
/// - `reply-entry`：模拟面板浮卡点「回复」进岛（未读页、输入框聚焦）
/// - `drop-zone`：刘海屏拖拽悬停大接收区；`drop-multi`：派活卡带图片 + 文件混排附件条
/// - `drop-vps`：选中 VPS 机器人带附件的琥珀提示态；`drop-vps-dropdown`：带附件时机器人下拉（VPS 行尾「无法收本机图」）
/// - `drop-external`：外接屏胶囊带截图的派活卡（配 `--debug-island-screen=external`）；`drop-counting`：带附件的 3 秒倒数条
/// 假数据、假发送器：截图过程绝不会发出任何东西（倒数设成 10 分钟，到不了点）。
extension AppDelegate {
    @MainActor
    static func dispatchPose(_ pose: String, store: MonitorStore) {
        guard let c = store.island.controller else { return }
        let m = store.quick.model
        m.chatLoader = { DispatchFixtures.chats($0) }
        c.replyUndoDelay = 600
        switch pose {
        case "home", "home-reply":
            store.debugFreeze(hosts: DispatchFixtures.idleHosts(), loaded: true)
            store.syncIsland()
            c.summonDispatch(takeKeyboard: false)
            if pose == "home-reply", let first = store.island.model.state.recent.first {
                c.toggleRecentRow(first.id)
                c.updateReplyDraft("顺手把明天那 2 篇也预整理了", for: IslandReplyTarget.forRecent(first, isJustDoneBanner: false).draftKey)
            }
        case "dispatch-tab", "dispatch-counting", "dispatch-existing", "dispatch-dropdown":
            store.debugFreeze(hosts: DispatchFixtures.withHomes(IslandFixtures.hosts("tabs-unread")), loaded: true)
            store.syncIsland()
            c.summonDispatch(takeKeyboard: true)
            Task { @MainActor in
                for _ in 0..<50 where m.chats == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
                switch pose {
                case "dispatch-tab":
                    m.cycleModel(1)
                    m.text = "把外接屏的胶囊深色样式再核对一遍"
                case "dispatch-counting":
                    m.text = "把外接屏的胶囊深色样式再核对一遍"
                    c.submitDispatch(forceNew: false)
                case "dispatch-existing":
                    m.pickDestination(2)
                case "dispatch-dropdown":
                    m.pickDestination(2)
                    m.toggleMenu(.destination)
                default: break
                }
                c.schedulePlace()
            }
        case "reply-entry":
            store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
            store.syncIsland()
            guard let a = store.island.model.state.unreadPages.first?.attention else { return }
            let pre = QuickDispatchPreselect(host: a.host, botName: a.botName, sessionId: a.replySessionId, fallbackTitle: "未读对话")
            c.openReply(a, loadedText: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。\n\n要我顺手把外接屏深色截图也补上吗？", fallback: pre)
        case "drop-zone":
            store.debugFreeze(hosts: DispatchFixtures.withHomes(IslandFixtures.hosts("tabs-unread")), loaded: true)
            store.syncIsland()
            c.loadDispatch()
            c.ui.dropPreview = IslandDropPreview(kind: .images(1))
            c.render(duration: 0)
            c.schedulePlace()
        case "drop-multi", "drop-vps", "drop-vps-dropdown", "drop-external", "drop-counting":
            store.debugFreeze(hosts: DispatchFixtures.withHomes(IslandFixtures.hosts("tabs-unread")), loaded: true)
            store.syncIsland()
            let sampleAttachments = DispatchFixtures.sampleAttachments(for: pose)
            c.dispatchState.attachments = sampleAttachments
            c.summonDispatch(takeKeyboard: true)
            Task { @MainActor in
                for _ in 0..<50 where m.chats == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
                switch pose {
                case "drop-multi":
                    m.text = ""
                case "drop-external":
                    m.text = "这个弹窗圆角偏小，顺手调成 12px"
                case "drop-vps", "drop-vps-dropdown":
                    if let vpsIdx = m.bots.firstIndex(where: { $0.host.isRemote }) { m.select(vpsIdx) }
                    m.text = "帮我看看这个界面哪里不对"
                    if pose == "drop-vps-dropdown" {
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        m.toggleMenu(.bot)
                    }
                case "drop-counting":
                    m.text = "这个弹窗圆角偏小，顺手调成 12px"
                    c.replyUndoDelay = 3
                    if let bot = m.current {
                        let composed = DropMessageFormatter.composeMessage(text: m.text, attachments: sampleAttachments)
                        let req = IslandDispatchRequest(bot: bot, destination: m.destination, helper: .itself,
                                                        text: composed, rawText: m.text, attachments: sampleAttachments,
                                                        homeChatId: m.chats?.homeId)
                        c.dispatchState.send = IslandDispatchSend(request: req, phase: .counting(until: Date().addingTimeInterval(3.8)))
                    }
                default: break
                }
                c.schedulePlace()
            }
        default: break
        }
    }

    /// `--debug-verify-island` 追加的第二期自检：主页卡呼出 / 收回、派活页签与快捷键开合，尺寸仍由手动 frame 决定。
    @MainActor
    static func verifyDispatch(_ c: NotchIslandController, store: MonitorStore) async -> (ok: Bool, log: String) {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        store.quick.model.chatLoader = { DispatchFixtures.chats($0) }
        store.debugFreeze(hosts: DispatchFixtures.idleHosts(), loaded: true)
        store.syncIsland(); await pause(0.4)
        let idleHidden = !c.isShown && c.dispatchState.hotZoneWanted == (c.ui.screen.isNotch)
        c.summonDispatch(takeKeyboard: false); await pause(0.35)
        let homeOpen = c.isShown && c.ui.home && c.frame.width >= IslandGeometry.expandedWidth && c.frame.height > 150
            && !c.dispatchState.hotZoneWanted && !(c.panel?.allowsKey ?? true)
        c.pointerExited(); await pause(0.4)
        let homeClosed = !c.isShown && !c.ui.home && !c.ui.expanded
        c.hotKeyPressed(); await pause(0.35)
        let keyOpen = c.ui.home && c.ui.hasKeyboard && c.ui.focusedDraftKey == IslandDispatchState.draftKey
        c.hotKeyPressed(); await pause(0.4)
        let keyClosed = !c.ui.expanded && !c.ui.hasKeyboard && !(c.panel?.allowsKey ?? true)
        store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
        store.syncIsland(); await pause(0.3)
        c.hotKeyPressed(); await pause(0.35)
        let tabOpen = c.ui.activeTab == .dispatch && !c.ui.home && c.ui.hasKeyboard && c.frame.height > 150
        _ = c.handleDispatchKey(.escape); await pause(0.1)
        let esc1 = c.ui.expanded && c.ui.hasKeyboard && c.ui.focusedDraftKey == nil
        c.relinquishKeyboard(); c.setExpanded(false); await pause(0.35)
        let ok = idleHidden && homeOpen && homeClosed && keyOpen && keyClosed && tabOpen && esc1
        return (ok, "idleHidden=\(idleHidden) home=\(homeOpen)/\(homeClosed) hotkey=\(keyOpen)/\(keyClosed) dispatchTab=\(tabOpen) esc=\(esc1)")
    }
}

extension IslandGeometry.Screen {
    var isNotch: Bool { if case .notch = self { return true }; return false }
}

/// 第二期截图用的全虚构示例数据。
enum DispatchFixtures {
    private static func ago(_ m: Double) -> Date { Date().addingTimeInterval(-m * 60) }

    /// 本机机器人补上主页（才有「＋新对话」）。
    static func withHomes(_ hosts: [HostSnapshot]) -> [HostSnapshot] {
        hosts.map { h in
            var h = h
            if !h.host.isRemote {
                h.bots = h.bots.map { var b = $0; b.homeWorktreeId = "folder:demo-\(b.name)"; return b }
            }
            return h
        }
    }

    /// 空闲：没人干活、没有拍板 / 未读，最近 24 小时内有三个刚忙完。
    static func idleHosts() -> [HostSnapshot] {
        var notes = BotStatus(name: "笔记整理", host: .local, lastActivity: ago(1),
                              lastSaid: "今天的 6 篇阅读摘录已按主题归好类，提炼出 3 条待回顾问题。要顺手预整理明天那 2 篇吗？",
                              lastTopic: "主对话")
        notes.lastSaidChatId = "demo-note-home"
        var coder = BotStatus(name: "代码助手", host: .local, lastActivity: ago(12),
                              lastSaid: "已把打包脚本和省电守卫全部跑绿，可以验收。", lastTopic: "刘海直接回复改造")
        coder.lastSaidChatId = "demo-code-1"
        var cloud = BotStatus(name: "云端助手", host: .remote("demo-vps"), lastActivity: ago(60),
                              lastSaid: "上周日志已打包归档，释放空间 1.8 GB。", lastTopic: "夜间日志归档")
        cloud.lastSaidChatId = "demo-vps-1"
        return withHomes([HostSnapshot(host: .local, reachable: true, bots: [notes, coder]),
                          HostSnapshot(host: .remote("demo-vps"), reachable: true, bots: [cloud])])
    }

    static func chats(_ bot: BotStatus) -> ChatList? {
        let now = Date()
        let home = ChatSummary(id: "\(bot.name)-home", title: "主对话", lastActivity: now.addingTimeInterval(-90),
                               lastAsked: "把今天的事情按优先级排一下", lastSaid: "排好了，最急的两件放在最上面。")
        return ChatList(home: home, recent: [
            ChatSummary(id: "\(bot.name)-1", title: "外接屏胶囊样式", lastActivity: now.addingTimeInterval(-1800),
                        lastAsked: "外接屏没有刘海时胶囊放哪", lastSaid: "放在主屏顶部正中，已避开左侧菜单和右侧图标。"),
            ChatSummary(id: "\(bot.name)-2", title: "周末读书清单", lastActivity: now.addingTimeInterval(-7200),
                        lastAsked: "挑三本适合周末读的书", lastSaid: "挑了三本，都在两百页以内。"),
        ])
    }

    /// 调试截图用的临时示例附件（全存在系统临时目录，绝不碰本机真实附件目录）。
    @MainActor
    static func sampleAttachments(for pose: String) -> [DispatchAttachment] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orca-debug-drop-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img1 = writeSampleCardPNG(to: dir.appendingPathComponent("shot-light.png"), dark: false)
        let img2 = writeSampleCardPNG(to: dir.appendingPathComponent("shot-dark.png"), dark: true)
        let logFile = dir.appendingPathComponent("crash.log")
        let logText = String(repeating: "[INFO] Orca bot monitor debug sample log line\n", count: 400)
        try? logText.write(to: logFile, atomically: true, encoding: .utf8)

        let a1 = DispatchAttachment(path: img1.path, kind: .image, displayName: "截图 1.png", fileSize: 42_100, isManaged: true)
        let a2 = DispatchAttachment(path: img2.path, kind: .image, displayName: "深色态.png", fileSize: 38_900, isManaged: true)
        let f1 = DispatchAttachment(path: logFile.path, kind: .file, displayName: "crash.log", fileSize: 18_432, isManaged: false)
        switch pose {
        case "drop-multi": return [a1, a2, f1]
        case "drop-vps", "drop-vps-dropdown": return [a1, a2]
        default: return [a1]
        }
    }

    @MainActor
    private static func writeSampleCardPNG(to url: URL, dark: Bool) -> URL {
        let size = NSSize(width: 176, height: 176)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor(srgbRed: 0.11, green: 0.14, blue: 0.18, alpha: 1)
              : NSColor(srgbRed: 0.90, green: 0.93, blue: 0.94, alpha: 1)).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        // 顶部小黑岛
        NSColor.black.setFill()
        NSBezierPath(roundedRect: NSRect(x: 24, y: 84, width: 128, height: 78), xRadius: 14, yRadius: 14).fill()
        // 内卡
        (dark ? NSColor(srgbRed: 0.17, green: 0.20, blue: 0.24, alpha: 1)
              : NSColor(srgbRed: 0.97, green: 0.96, blue: 0.94, alpha: 1)).setFill()
        NSBezierPath(roundedRect: NSRect(x: 32, y: 92, width: 112, height: 54), xRadius: 9, yRadius: 9).fill()
        // 深青主按钮
        NSColor(srgbRed: 0.13, green: 0.31, blue: 0.36, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 42, y: 126, width: 52, height: 10), xRadius: 5, yRadius: 5).fill()
        // 绿色点缀条
        NSColor(srgbRed: 0.20, green: 0.56, blue: 0.40, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: NSRect(x: 42, y: 102, width: 88, height: 14), xRadius: 5, yRadius: 5).fill()
        // 底部卡片块
        (dark ? NSColor(srgbRed: 0.16, green: 0.19, blue: 0.23, alpha: 0.9)
              : NSColor.white.withAlphaComponent(0.88)).setFill()
        NSBezierPath(roundedRect: NSRect(x: 20, y: 20, width: 136, height: 48), xRadius: 10, yRadius: 10).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
        return url
    }
}
