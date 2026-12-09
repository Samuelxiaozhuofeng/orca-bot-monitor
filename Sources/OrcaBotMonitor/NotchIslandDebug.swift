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
        Self.startIslandOffscreen(store)
        let c = store.island.controller
        switch pose {
        case "just-done": store.island.justDoneDuration = 600; store.island.flashJustDone("笔记整理")
        case "busy-expanded", "decision-expanded", "unread-expanded": c?.setExpanded(true)
        case "countdown":
            c?.setExpanded(true)
            if let label = c?.ui.page?.decision?.options.first?.label { c?.choose(label) }
        default: break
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
            if case .notch(let n, _) = c.ui.screen {
                Theme.nsIslandShotNotch.setFill()
                let r = NSRect(x: (w - n.width) / 2, y: h - n.height, width: n.width, height: n.height)
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                NSRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2).fill()
            }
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
                                 workingSince: ago(8.4))
        calendar.workingChatIds = ["demo-home"]
        let coder = BotStatus(name: "代码助手", host: .local, lastActivity: ago(1),
                              workers: [WorkerStatus(sessionId: "iw1", botName: "代码助手", host: .local, role: "施工工人",
                                                     title: "补充边界场景测试并复查打包脚本", isWorking: true,
                                                     stateSince: ago(3.2), lastSaid: nil, jump: .appOnly)])
        let unread = BotStatus(name: "代码助手", host: .local, lastActivity: ago(0.5), hasUnread: true,
                               unreadSummary: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。",
                               unreadChats: [UnreadChat(sessionId: "demo-code", marker: "demo-code@1",
                                                        summary: "新版本已通过全部检查，打包脚本和省电守卫测试全部绿灯。",
                                                        updatedAt: ago(0.5), jump: .appOnly)])
        func item(_ uid: String, _ bot: String, _ host: HostRef, _ title: String, _ q: String, _ ctx: String,
                  _ opts: [String], minutes: Double) -> NeedsYouItem {
            NeedsYouItem(uid: uid, questionKey: "q-\(uid)", botName: bot, host: host, title: title, summary: ctx,
                         updatedAt: ago(minutes), jump: .appOnly, chatId: "chat-\(uid)", fullText: "\(ctx)\n\n\(q)",
                         decisions: [Decision(prompt: q, options: opts.enumerated().map { .init(label: $1, recommended: $0 == 0) })])
        }
        switch pose {
        case "idle", "just-done":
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
