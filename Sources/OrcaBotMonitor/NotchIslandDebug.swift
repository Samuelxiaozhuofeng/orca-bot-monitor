import SwiftUI
import AppKit
import OrcaMonitorCore

/// 刘海动态岛的调试入口（只在带调试参数启动时用，说明见 DebugSupport.swift 顶部）：
/// - `--debug-island=idle|busy-one|busy-multi|busy-six|busy-expanded|decision|decision-expanded|countdown|unread-expanded|just-done`：摆姿态
/// - `--debug-island-screen=external`：外接屏胶囊；`--debug-island-notch=185x32`：假刘海宽高（默认按本机 16 寸 185×32）
/// - 配 `--debug-state=island --debug-shot=<路径> --debug-shot-target=island`：在背后画成图片（垫一条假菜单栏和假刘海），不上屏、不激活
/// - `--debug-verify-island`：全透明、不接鼠标，反复展开收起 / 翻页 / 倒数撤销 / 开关输入框，正常退出 0
extension AppDelegate {
    @MainActor
    func runIslandDebug(store: MonitorStore) {
        let args = CommandLine.arguments
        if args.contains("--debug-verify-island") { runVerifyIsland(); return }
        guard let pose = args.first(where: { $0.hasPrefix("--debug-island=") }).map({ String($0.dropFirst("--debug-island=".count)) })
        else { return }
        // 带 `--debug-state=island`（推荐：不读真实 Orca、发送器是假的）或不带假数据时，用岛自己的示例数据。
        let state = args.first { $0.hasPrefix("--debug-state=") }
        if state == nil || state == "--debug-state=island" {
            store.debugFreeze(hosts: IslandFixtures.hosts(pose), loaded: true)
        }
        // `--debug-island-theme=warm|pixel|classic`：只在这次运行里换主题，不写入设置。
        if let t = args.first(where: { $0.hasPrefix("--debug-island-theme=") })
            .flatMap({ IslandTheme(rawValue: String($0.dropFirst("--debug-island-theme=".count))) }) {
            IslandTheme.current = t
        }
        Self.startIslandOffscreen(store)
        let c = store.island.controller
        c?.applyTheme()
        switch pose {
        case "just-done": store.island.justDoneDuration = 600; store.island.flashJustDone("笔记整理")
        case "busy-expanded", "decision-expanded", "unread-expanded", "decision-snooze":
            c?.setExpanded(true)
        case "tabs-unread":
            c?.setExpanded(true)
            c?.selectTab(.unread)
        case "unread-countdown":
            c?.setExpanded(true)
            c?.selectTab(.unread)
            if let p = c?.ui.unreadResolved.page {
                let target = IslandReplyTarget.forUnread(p)
                c?.replyUndoDelay = 3
                c?.updateReplyDraft("好的，我等会儿打开看看效果", for: target.draftKey)
                _ = c?.submitReply(target)
            }
        case "busy-reply":
            c?.setExpanded(true)
            c?.selectTab(.busy)
            if let first = store.island.model.state.busy.first {
                c?.toggleBusyRow(first.id)
                let target = IslandReplyTarget.forBusy(first)
                c?.updateReplyDraft("顺手把外接屏深色也看一眼", for: target.draftKey)
            }
        case "recent-tab":
            c?.setExpanded(true)
            c?.selectTab(.recent)
        case "recent-long":
            c?.setExpanded(true)
            c?.selectTab(.recent)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak c] in
            if let c, let r = c.model.state.recent.first {
                c.toggleRecentRow(r.id)
                c.recentLoadTask?.cancel(); c.recentLoadTask = nil
                let long = (1...14).map { "\($0). 第 \($0) 段交付说明：已完成刘海动态岛的视觉精修、深浅色对比测试与外接屏胶囊降级态检查。" }.joined(separator: "\n\n")
                c.ui.recentContent[IslandUIState.recentKey(r)] = .loaded("## 交付报告\n\n" + long)
                c.schedulePlace()
            }
            }
        case "unread-failed":
            c?.setExpanded(true)
            c?.selectTab(.unread)
            if let p = c?.ui.unreadResolved.page {
                let target = IslandReplyTarget.forUnread(p)
                c?.updateReplyDraft("帮我再跑一遍打包检查", for: target.draftKey)
                c?.ui.replySends[target.draftKey] = IslandSendEntry(
                    target: target, text: "帮我再跑一遍打包检查",
                    phase: .failed(why: "没发：Orca 没有回应（Orca 开着吗？）", canRetry: true, uncertain: false)
                )
            }
        case "unread-uncertain":
            c?.setExpanded(true)
            c?.selectTab(.unread)
            if let p = c?.ui.unreadResolved.page {
                let target = IslandReplyTarget.forUnread(p)
                c?.updateReplyDraft("帮我再跑一遍打包检查", for: target.draftKey)
                c?.ui.replySends[target.draftKey] = IslandSendEntry(
                    target: target, text: "帮我再跑一遍打包检查",
                    phase: .failed(why: "结果不明，可能已发出，先去 Orca 看一眼", canRetry: false, uncertain: true)
                )
            }
        case "countdown":
            c?.setExpanded(true)
            if let label = c?.ui.page?.decision?.options.first?.label { c?.choose(label) }
        case "accept-unread-one", "accept-unread-multi", "accept-missing",
             "accept-recent-loading", "accept-rework", "accept-countdown", "accept-long":
            Self.acceptPose(pose, store: store)
        default: Self.dispatchPose(pose, store: store)
        }
    }

    @MainActor
    static func startIslandOffscreen(_ store: MonitorStore, transparent: Bool = false) {
        let screen = Self.debugIslandScreen()
        let make = store.island.makeController
        store.island.makeController = {
            let c = make?() ?? NotchIslandController(model: store.island.model, replies: store.replies, reader: store.preview.reader)
            c.screenOverride = screen
            c.debugTransparent = transparent
            return c
        }
        store.island.start(offscreen: !transparent)
    }

    static func debugIslandScreen() -> IslandGeometry.Screen {
        let args = CommandLine.arguments
        let desk = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        if args.contains("--debug-island-screen=external") { return .external(desk) }
        var w: CGFloat = 185, h: CGFloat = 32
        if let a = args.first(where: { $0.hasPrefix("--debug-island-notch=") }) {
            let parts = a.dropFirst("--debug-island-notch=".count).split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { w = parts[0]; h = parts[1] }
        }
        let side = (desk.width - w) / 2
        return IslandGeometry.screen(frame: desk, safeTop: h, leftAreaWidth: side, rightAreaWidth: side)
    }

    /// 把岛垫在假菜单栏 + 假刘海上画成一张图（深浅色跟随 `--debug-appearance=`）。
    @MainActor
    static func islandShot(_ store: MonitorStore) -> NSBitmapImageRep? {
        guard let c = store.island.controller else { return nil }
        let island = c.snapshot()
        let size = island?.size ?? NSSize(width: 0, height: 0)
        let scale: CGFloat = 2
        let w: CGFloat
        if case .notch(let n, _) = c.ui.screen {
            let maxSide = max(n.minX - c.frame.minX, c.frame.maxX - n.maxX)
            w = max(560, n.width + maxSide * 2 + 140)
        } else {
            w = max(560, size.width + 140)
        }
        let h = max(120, size.height + 70)
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        canvas.size = NSSize(width: w, height: h)
        guard let ctx = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            Theme.nsIslandShotDesk.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            let external: Bool
            if case .external = c.ui.screen { external = true } else { external = false }
            let barH: CGFloat = external ? 24 : IslandGeometry.wingsHeight(c.ui.screen)
            Theme.nsIslandShotMenubar.setFill(); NSRect(x: 0, y: h - barH, width: w, height: barH).fill()
            let drawNotch = {
                if case .notch(let n, _) = c.ui.screen {
                    Theme.nsIslandShotNotch.setFill()
                    let r = NSRect(x: (w - n.width) / 2, y: h - n.height, width: n.width, height: n.height)
                    NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                    NSRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2).fill()
                }
            }
            drawNotch()
            if let island {
                let top: CGFloat = external ? IslandGeometry.capsuleTopGap : 0
                let x: CGFloat
                if case .notch(let n, _) = c.ui.screen {
                    x = (w - n.width) / 2 + (c.frame.minX - n.minX)
                } else {
                    x = (w - size.width) / 2
                }
                let r = NSRect(x: x, y: h - top - size.height, width: size.width, height: size.height)
                // 截图时透明的圆角会被画成白色：按岛的外形裁一下。
                let shape = IslandShape(external: external, expanded: c.ui.expanded,
                                        banner: store.island.model.state.mode == .decision && !c.ui.expanded)
                let path = shape.path(in: CGRect(origin: .zero, size: r.size))
                NSGraphicsContext.saveGraphicsState()
                let flip = NSAffineTransform(); flip.translateX(by: r.minX, yBy: r.maxY); flip.scaleX(by: 1, yBy: -1)
                let clip = NSBezierPath(cgPath: path.cgPath); clip.transform(using: flip as AffineTransform); clip.addClip()
                island.draw(in: r)
                NSGraphicsContext.restoreGraphicsState()
            }
            // 真机上硬件刘海永远盖在岛上面：浅色岛体的主题要把假刘海再画一遍才像真的。
            drawNotch()
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas
    }

    /// 离屏透明自检：按真实 AppKit 显示周期反复展开收起，验证不会布局循环闪退、尺寸正确、倒数与输入中不收。
    @MainActor
    private func runVerifyIsland() {
        let suite = "debug.verify.island.\(UUID().uuidString)"
        let store = MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: suite)!)
        store.debugFreeze(hosts: IslandFixtures.hosts("decision"), loaded: true)
        Self.startIslandOffscreen(store, transparent: true)
        guard let c = store.island.controller else { exit(3) }
        c.hoverOutDelay = 0.05
        Task { @MainActor in
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            var ok = true
            var log: [String] = []
            await pause(0.4)   // 等出现动画走完
            let collapsed = c.frame
            for i in 0..<12 {
                c.setExpanded(true); await pause(0.3)
                let open = c.frame
                if i % 3 == 1 { c.next(); await pause(0.2) }
                c.setExpanded(false); await pause(0.25)
                if abs(open.width - IslandGeometry.expandedWidth(.decision, busy: store.island.model.state.busy, screen: c.ui.screen)) > 0.5
                    || open.height < collapsed.height + 60 || abs(c.frame.width - collapsed.width) > 0.5 { ok = false }
                log.append("\(Int(open.width))x\(Int(open.height))→\(Int(c.frame.width))x\(Int(c.frame.height))")
            }
            // 再验多忙（左翼非对称）展开与收起尺寸回到原位。
            store.debugFreeze(hosts: IslandFixtures.hosts("busy-six"), loaded: true)
            await pause(0.3)
            let busySixCollapsed = c.frame
            let expectedSix = IslandGeometry.collapsedSize(.busy, busy: store.island.model.state.busy, screen: c.ui.screen)
            c.setExpanded(true); await pause(0.3)
            let busySixOpen = c.frame
            c.setExpanded(false); await pause(0.25)
            let busySixOk = abs(busySixCollapsed.width - expectedSix.width) <= 0.5
                && abs(busySixOpen.width - IslandGeometry.expandedWidth(.busy, busy: store.island.model.state.busy, screen: c.ui.screen)) <= 0.5
                && abs(c.frame.width - expectedSix.width) <= 0.5
            ok = ok && busySixOk
            // 验证四类页签切换 + 行内输入框展开与 Esc 逐级收起（尺寸仍由手动 frame 决定、无布局循环）。
            store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
            await pause(0.25)
            c.setExpanded(true); await pause(0.25)
            var tabHeights: [CGFloat] = []
            for tab in [NotchIsland.Tab.decision, .unread, .busy, .recent] {
                c.selectTab(tab); await pause(0.2)
                tabHeights.append(c.frame.height)
            }
            c.selectTab(.busy); await pause(0.15)
            if let firstBusy = store.island.model.state.busy.first {
                c.toggleBusyRow(firstBusy.id); await pause(0.2)
            }
            let busyInputKey = c.panel?.allowsKey == true
            _ = c.handleKey(.escape); await pause(0.15)
            let esc1Ok = c.ui.expanded && c.panel?.allowsKey == false
            _ = c.handleKey(.escape); await pause(0.2)
            let esc2Ok = !c.ui.expanded && c.panel?.allowsKey == false
            let tabsOk = tabHeights.allSatisfy { $0 > 120 } && busyInputKey && esc1Ok && esc2Ok
            ok = ok && tabsOk
            // 回到拍板态验倒数与输入框扣住。
            store.debugFreeze(hosts: IslandFixtures.hosts("decision"), loaded: true)
            await pause(0.3)
            // 倒数中、输入框开着时，鼠标移开也不收。
            c.setExpanded(true); await pause(0.3)
            if let label = c.ui.page?.decision?.options.first?.label { c.choose(label) }
            c.pointerExited(); await pause(0.4)
            let heldCounting = c.ui.expanded
            c.undo(); c.openInput(); c.pointerExited(); await pause(0.4)
            let heldInput = c.ui.expanded && (c.panel?.allowsKey ?? false)
            c.closeInput(); await pause(0.4)
            let released = !c.ui.expanded && !(c.panel?.allowsKey ?? true)
            ok = ok && heldCounting && heldInput && released
            let phase2 = await Self.verifyDispatch(c, store: store)
            ok = ok && phase2.ok
            fputs("VERIFY_DISPATCH \(phase2.log)\n", stderr)
            fputs("VERIFY_ISLAND collapsed=\(Int(collapsed.width))x\(Int(collapsed.height)) cycles=\(log.joined(separator: ",")) "
                  + "heldCounting=\(heldCounting) heldInput=\(heldInput) released=\(released) ok=\(ok)\n", stderr)
            store.island.setEnabled(false)
            UserDefaults.standard.removePersistentDomain(forName: suite)
            exit(ok ? 0 : 2)
        }
    }
}

/// 岛截图用的全虚构示例数据（对齐定稿原型的语境）。
enum IslandFixtures {
    private static func ago(_ m: Double) -> Date { Date().addingTimeInterval(-m * 60) }

    static func hosts(_ pose: String) -> [HostSnapshot] {
        let vps = HostRef.remote("demo-vps")
        var calendar = BotStatus(name: "日程管家", host: .local, isWorking: true, workingTitles: ["整理本周待办与会议纪要"],
                                 workingSince: ago(8.4), workingJump: .botChat(bot: "日程管家", chatId: "demo-home", host: .local))
        calendar.workingChatIds = ["demo-home"]
        calendar.workingActivities["demo-home"] = LiveActivity(
            toolName: "Edit",
            toolInput: "/Users/demo/workspace/Sources/WeeklyDigest.swift",
            lastSaid: "已整理完上午的 4 场会议纪要，正在把待办项写进周报。",
            runningChildren: 1
        )
        let coder = BotStatus(name: "代码助手", host: .local, lastActivity: ago(1),
                              workers: [WorkerStatus(sessionId: "iw1", botName: "代码助手", host: .local, role: "施工工人",
                                                     title: "补充边界场景测试并复查打包脚本", isWorking: true,
                                                     stateSince: ago(3.2), lastSaid: nil, jump: .appOnly,
                                                     liveActivity: LiveActivity(toolName: "Bash", toolInput: "swift test"))])
        var unread = BotStatus(name: "代码助手", host: .local, lastActivity: ago(0.5),
                               lastSaid: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。",
                               hasUnread: true,
                               unreadSummary: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。",
                               unreadChats: [UnreadChat(sessionId: "demo-code", marker: "demo-code@1",
                                                        summary: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。",
                                                        updatedAt: ago(0.5), jump: .appOnly, chatTitle: "刘海直接回复改造")],
                               lastTopic: "刘海直接回复改造")
        unread.lastSaidChatId = "demo-code"
        var noteRecent = BotStatus(name: "笔记整理", host: .local, lastActivity: ago(3),
                                   lastSaid: "今天的 6 篇阅读摘录已按主题归好类，提炼出 3 条待回顾问题。", lastTopic: "主对话")
        noteRecent.lastSaidChatId = "demo-note-1"
        var mediaRecent = BotStatus(name: "媒体助手", host: .local, lastActivity: ago(18),
                                    lastSaid: "播放页倍速切换已合并并通过全部检查，可以直接验收。", lastTopic: "播放页改造")
        mediaRecent.lastSaidChatId = "demo-media-1"
        var vpsRecent = BotStatus(name: "云端助手", host: vps, lastActivity: ago(65),
                                  lastSaid: "夜间构建缓存已巡检完成，当前磁盘剩余 42 GB。", lastTopic: "夜间日志归档")
        vpsRecent.lastSaidChatId = "demo-vps-1"
        func item(_ uid: String, _ bot: String, _ host: HostRef, _ title: String, _ q: String, _ ctx: String,
                  _ opts: [String], minutes: Double) -> NeedsYouItem {
            NeedsYouItem(uid: uid, questionKey: "q-\(uid)", botName: bot, host: host, title: title, summary: ctx,
                         updatedAt: ago(minutes), jump: .appOnly, chatId: "chat-\(uid)", fullText: "\(ctx)\n\n\(q)",
                         decisions: [Decision(prompt: q, options: opts.enumerated().map { .init(label: $1, recommended: $0 == 0) })])
        }
        switch pose {
        case "just-done":
            return [HostSnapshot(host: .local, reachable: true, bots: [noteRecent])]
        case "idle":
            return [HostSnapshot(host: .local, reachable: true, bots: [])]
        case "busy-one":
            return [HostSnapshot(host: .local, reachable: true, bots: [calendar])]
        case "busy-multi", "busy-expanded":
            return [HostSnapshot(host: .local, reachable: true, bots: [calendar, coder])]
        case "busy-six":
            let extras = ["文档助手", "笔记整理", "云端助手", "测试助手"].enumerated().map { idx, name in
                BotStatus(name: name, host: .local, isWorking: true, workingTitles: ["处理第 \(idx + 3) 项任务"],
                          workingSince: ago(Double(7 - idx)))
            }
            let coderPlain = BotStatus(name: "代码助手", host: .local, isWorking: true, workingTitles: ["补充边界场景测试"],
                                       workingSince: ago(7.5))
            return [HostSnapshot(host: .local, reachable: true, bots: [calendar, coderPlain] + extras)]
        case "unread-expanded":
            return [HostSnapshot(host: .local, reachable: true, bots: [unread])]
        case "tabs-unread", "unread-countdown", "busy-reply", "recent-tab", "recent-long", "decision-snooze", "unread-failed", "unread-uncertain":
            let items = [
                item("d1", "文档助手", .local, "调整默认定时检查间隔", "默认定时检查间隔设成多少秒？",
                     "三种档位都已测通，默认值等你拍板。", ["30 秒", "15 秒", "60 秒"], minutes: 6),
                item("d2", "代码助手", .local, "外接显示器胶囊位置确认", "外接显示器没有刘海时，胶囊放屏幕顶部正中可以吗？",
                     "已避开左侧应用菜单和右侧系统图标。", ["放顶部正中", "仅在刘海屏显示"], minutes: 4),
            ]
            var vpsUnread = BotStatus(name: "云端助手", host: vps, lastActivity: ago(2), hasUnread: true,
                                      unreadSummary: "夜间构建缓存已巡检完成，磁盘剩余 42 GB。",
                                      unreadChats: [UnreadChat(sessionId: "demo-vps-u1", marker: "demo-vps-u1@1",
                                                               summary: "夜间构建缓存已巡检完成，磁盘剩余 42 GB。",
                                                               updatedAt: ago(2), jump: .appOnly, chatTitle: "主对话")])
            vpsUnread.lastSaid = vpsRecent.lastSaid
            vpsUnread.lastTopic = vpsRecent.lastTopic
            vpsUnread.lastSaidChatId = vpsRecent.lastSaidChatId
            return [
                HostSnapshot(host: .local, reachable: true, bots: [calendar, coder, unread, noteRecent, mediaRecent], needsYou: items),
                HostSnapshot(host: vps, reachable: true, bots: [vpsUnread])
            ]
        default:
            let items = [
                item("d1", "文档助手", .local, "调整默认定时检查间隔", "默认定时检查间隔设成多少秒？",
                     "三种档位都已测通，默认值等你拍板。", ["30 秒", "15 秒", "60 秒"], minutes: 6),
                item("d2", "代码助手", .local, "刘海动态岛降级样式确认", "外接显示器没有刘海时，胶囊放屏幕顶部正中可以吗？",
                     "已避开左侧应用菜单和右侧系统图标。", ["放顶部正中", "仅在刘海屏显示"], minutes: 4),
            ]
            let remote = [item("d3", "云端助手", vps, "VPS 夜间巡检清理策略", "超过 14 天的构建缓存要自动清理吗？",
                               "当前已占用 6.4 GB，清理不影响正在跑的任务。", ["自动清理", "先保留"], minutes: 2)]
            return [HostSnapshot(host: .local, reachable: true, bots: [calendar, coder], needsYou: items),
                    HostSnapshot(host: vps, reachable: true, bots: [BotStatus(name: "云端助手", host: vps)], needsYou: remote)]
        }
    }
}

extension AppDelegate {
    /// 交付就地验收截图姿态（背后画图、不上屏、假图只落在临时目录）。
    @MainActor
    static func acceptPose(_ pose: String, store: MonitorStore) {
        let shots = AcceptDebugImages.ensureSampleFiles()
        if pose == "accept-recent-loading" {
            store.debugFreeze(hosts: IslandFixtures.hosts("just-done"), loaded: true)
            store.island.justDoneDuration = 600
            store.island.flashJustDone("笔记整理")
            guard let c = store.island.controller else { return }
            c.setExpanded(true)
            c.selectTab(.recent)
            if let jd = store.island.model.state.justDoneDetail {
                c.recentLoadTask?.cancel()
                c.recentLoadTask = nil
                c.ui.recentContent[IslandUIState.recentKey(jd)] = .loading(
                    fallback: "刚刚忙完：已把刘海动态岛视觉精修与深浅色对比图整理好，详情如下…"
                )
                c.schedulePlace()
            }
            return
        }

        store.debugFreeze(hosts: IslandFixtures.hosts("tabs-unread"), loaded: true)
        store.syncIsland()
        guard let c = store.island.controller else { return }
        c.setExpanded(true)
        c.selectTab(.unread)
        guard let page = c.ui.unreadResolved.page else { return }
        c.loadTask?.cancel()
        c.loadTask = nil
        let key = IslandUIState.unreadKey(page)

        switch pose {
        case "accept-unread-one":
            c.ui.unreadContent[key] = .loaded("""
            刘海动态岛的浅色、深色以及外接屏胶囊降级态都调好了，单张宽幅预览图如下：\n![图1](\(shots[0]))
            """)
        case "accept-unread-multi":
            c.ui.unreadContent[key] = .loaded("""
            刘海动态岛的浅色、深色以及外接屏胶囊降级态都调好了，五张对比截图附在下面：\n`\(shots[0])` `\(shots[1])` `\(shots[2])` `\(shots[3])` `\(shots[4])`
            """)
        case "accept-long":
            let long = (1...14).map { "\($0). 第 \($0) 段交付说明：已完成刘海动态岛的视觉精修、深浅色对比测试与外接屏胶囊降级态检查。" }.joined(separator: "\n\n")
            c.ui.unreadContent[key] = .loaded("## 交付报告\n\n" + long)
            if CommandLine.arguments.contains("--debug-reader") {
                IslandReaderWindow.shared.show(title: "\(page.attention.botName) · \(page.attention.displayChatTitle)",
                                               markdown: "## 交付报告\n\n" + long, offscreen: true)
            }
        case "accept-missing":
            let missing1 = "/tmp/orca-accept-missing-\(UUID().uuidString)-1.png"
            let missing2 = "/tmp/orca-accept-missing-\(UUID().uuidString)-2.png"
            c.ui.unreadContent[key] = .loaded("""
            截图目录部分文件已被临时清理，第一张仍可点开快速查看：\n`\(shots[0])` `\(missing1)` `\(missing2)`
            """)
        case "accept-rework":
            c.ui.unreadContent[key] = .loaded("""
            刘海动态岛的浅色、深色以及外接屏胶囊降级态都调好了，截图附在下面：
            \(shots[0])
            \(shots[1])
            \(shots[2])
            """)
            let target = IslandReplyTarget.forUnread(page)
            c.setAcceptMode(.rework, for: target)
            c.updateReplyDraft("第 2 张暗色卡片描边再柔和一点", for: target.draftKey)
        case "accept-countdown":
            c.ui.unreadContent[key] = .loaded("""
            全部检查已通过，打包脚本和省电守卫测试全部绿灯：\(shots[0])
            """)
            c.replyUndoDelay = 3
            let target = IslandReplyTarget.forUnread(page)
            _ = c.submitAcceptQuick(target, text: "通过")
        default:
            break
        }
        c.schedulePlace()
    }
}

private enum AcceptDebugImages {
    static func ensureSampleFiles() -> [String] {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orca-accept-debug-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let specs: [(name: String, bg: NSColor, card: NSColor, accent: NSColor)] = [
            ("shot-1.png", NSColor(srgbRed: 0.89, green: 0.93, blue: 0.95, alpha: 1), .white, NSColor(srgbRed: 0.13, green: 0.31, blue: 0.36, alpha: 1)),
            ("shot-2.png", NSColor(srgbRed: 0.10, green: 0.12, blue: 0.15, alpha: 1), NSColor(srgbRed: 0.15, green: 0.17, blue: 0.21, alpha: 1), NSColor(srgbRed: 0.45, green: 0.76, blue: 0.84, alpha: 1)),
            ("shot-3.png", NSColor(srgbRed: 0.93, green: 0.91, blue: 0.88, alpha: 1), .white, NSColor(srgbRed: 0.20, green: 0.50, blue: 0.37, alpha: 1)),
            ("shot-4.png", NSColor(srgbRed: 0.14, green: 0.16, blue: 0.19, alpha: 1), NSColor(srgbRed: 0.20, green: 0.22, blue: 0.26, alpha: 1), NSColor(srgbRed: 0.72, green: 0.29, blue: 0.23, alpha: 1)),
            ("shot-5.png", NSColor(srgbRed: 0.87, green: 0.90, blue: 0.92, alpha: 1), .white, NSColor(srgbRed: 0.62, green: 0.40, blue: 0.09, alpha: 1)),
        ]
        return specs.map { spec in
            let url = dir.appendingPathComponent(spec.name)
            if !FileManager.default.fileExists(atPath: url.path) {
                writePNG(to: url, bg: spec.bg, card: spec.card, accent: spec.accent)
            }
            return url.path
        }
    }

    private static func writePNG(to url: URL, bg: NSColor, card: NSColor, accent: NSColor) {
        let w = 320, h = 200
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        bg.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        NSColor.black.setFill(); NSBezierPath(roundedRect: NSRect(x: 68, y: 88, width: 184, height: 112), xRadius: 14, yRadius: 14).fill()
        card.setFill(); NSBezierPath(roundedRect: NSRect(x: 76, y: 96, width: 168, height: 86), xRadius: 10, yRadius: 10).fill()
        accent.setFill(); NSBezierPath(roundedRect: NSRect(x: 88, y: 158, width: 84, height: 10), xRadius: 5, yRadius: 5).fill()
        accent.withAlphaComponent(0.22).setFill(); NSBezierPath(roundedRect: NSRect(x: 88, y: 110, width: 64, height: 20), xRadius: 6, yRadius: 6).fill()
        accent.setFill(); NSBezierPath(roundedRect: NSRect(x: 158, y: 110, width: 74, height: 20), xRadius: 6, yRadius: 6).fill()
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}
