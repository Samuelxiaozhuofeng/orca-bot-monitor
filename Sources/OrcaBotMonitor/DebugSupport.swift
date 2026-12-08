import SwiftUI
import AppKit
import OrcaMonitorCore

/// 调试用启动参数（只为截图和自查，平时不生效）：
/// - `--debug-window`：同样的面板放进一个普通窗口
/// - `--debug-appearance=dark|light`：强制深色 / 浅色
/// - `--debug-open-settings`：数据到齐后自动点开调试窗口里的齿轮菜单（在窗口内模拟按一下，不动真实鼠标）
/// - `--debug-open-panel`：数据到齐后自动点开菜单栏图标（真实下拉态；你正在用别的程序时系统可能不让弹）
/// - `--debug-state=loading|empty|down|vps-down|vps-loading|vps-down-empty|demo|demo-full|showcase`：不读真实数据，直接摆出某个状态
///   （`demo` = 设计稿那一屏；`demo-full` = 各种行都出现的一屏；`showcase` = 开源展示用全虚构示例数据）
/// - `--debug-archive=<名字,名字>`：配合 `--debug-state=`，把这几个 bot 摆成已归档（不读写真实的归档记录）
/// - `--debug-hover=<名字>`：把「最近刚忙完」里这个 bot 的行摆成鼠标悬停的样子；`--debug-expand-archived`：展开「已归档」
/// - `--debug-shot=<路径.png>`：在背后把面板画成图片然后退出：不激活应用、窗口不上屏、不用截屏权限
///   （同时带 `--debug-open-panel` / `--debug-open-settings` 时例外，那两个必须上屏）
/// - `--debug-shot-target=quick|hotkey|preview`：`--debug-shot` 改存快速派活小条 / 快捷键设置小窗 / 悬停浮卡
/// - `--debug-hover-card=unread|needs-you|<bot 名>`：摆出对应卡片的悬停全文浮卡；配合 `--debug-window --debug-shot=` 会把浮卡和面板并排合成一张图
/// - `--debug-quick=<一句话>`：数据到齐后打开快速派活小条并填上这句（不发）；`--debug-quick-keys=down,right,…`：填字后再按这些键
///   （left/right/up/down/tab/enter/esc/opt<n>）；`--debug-quick-reopen`：填字后关掉再呼出（验草稿保留）；`--debug-quick-send`：（仅假数据）再按回车用假发送器发出；`--debug-hotkey`：打开快捷键设置小窗
/// - `--debug-expand-cards`：等你拍板的卡片都摆成展开的样子；`--debug-answer=<bot 名>`：（仅假数据）替你点它卡片的第一个选项
/// - `--debug-send-fail`：假发送器一律回「发送失败」
/// - `--debug-verify-expand`：全透明离屏自检（不激活、不露面）：悬停拍板浮卡 → 点「拍板」展开 → 收起 → 未读浮卡 → 快速派活展开收起，正常退出 0
/// 摆假数据（`--debug-state=`）时，发消息走假的发送器，绝不会真的发给 bot。
extension AppDelegate {
    @MainActor
    func runDebugArgs() {
        // 菜单栏图标每次重画都会走到这里，只处理一次。
        guard !debugArgsDone, let store else { return }
        debugArgsDone = true
        let args = CommandLine.arguments
        if let a = args.first(where: { $0.hasPrefix("--debug-appearance=") }) {
            NSApp.appearance = NSAppearance(named: a.hasSuffix("dark") ? .darkAqua : .aqua)
        }
        // 截图默认在背后进行：不激活应用、不把任何窗口顶到主人眼前（见 AGENTS.md）。
        let offscreen = args.contains { $0.hasPrefix("--debug-shot=") }
            && !args.contains("--debug-open-panel") && !args.contains("--debug-open-settings")
        if let a = args.first(where: { $0.hasPrefix("--debug-state=") }) {
            DebugStates.apply(String(a.dropFirst("--debug-state=".count)), to: store)
        }
        if args.contains("--debug-window") {
            // 不给固定尺寸，让窗口跟面板自己的高度走，和菜单栏下拉时一致。
            let w = NSWindow(contentViewController: NSHostingController(rootView: PanelView(store: store)))
            w.styleMask = [.titled, .closable]
            w.title = "Orca Bot 监控（调试视图）"
            w.isReleasedWhenClosed = false
            if !offscreen { w.makeKeyAndOrderFront(nil) }
            debugWindow = w
        }
        if let a = args.first(where: { $0.hasPrefix("--debug-quick=") }) {
            let text = String(a.dropFirst("--debug-quick=".count))
            let keys = args.first { $0.hasPrefix("--debug-quick-keys=") }
                .map { $0.dropFirst("--debug-quick-keys=".count).split(separator: ",").map(String.init) } ?? []
            let reopen = args.contains("--debug-quick-reopen")
            let send = args.contains("--debug-quick-send") && args.contains { $0.hasPrefix("--debug-state=") }
            afterLoaded {
                store.openQuickDispatch(offscreen: offscreen)
                try? await Task.sleep(nanoseconds: 1_200_000_000)   // 等对话一览（假的也要 0.8 秒）
                let m = store.quick.model
                // 先填字再按键（和主人先打字、再 ↓ 展开列表一样；反过来一打字列表就收起了）。
                m.text = text
                try? await Task.sleep(nanoseconds: 300_000_000)
                if reopen {
                    store.quick.close(reason: "调试模拟误关")
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    store.openQuickDispatch(offscreen: offscreen)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                for k in keys {
                    switch k {
                    case "left": _ = m.handle(.left)
                    case "right": _ = m.handle(.right)
                    case "up": _ = m.handle(.up)
                    case "down": _ = m.handle(.down)
                    case "tab": _ = m.handle(.tab(back: false))
                    case "enter": _ = m.handle(.enter)
                    case "esc": _ = m.handle(.escape)
                    case "reopen":
                        store.quick.close(reason: "调试模拟误关")
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        store.openQuickDispatch(offscreen: offscreen)
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    default: if k.hasPrefix("opt"), let n = Int(k.dropFirst(3)) { _ = m.handle(.option(n)) }
                    }
                }
                if send { store.quick.submit() }
                // 截图等它：填字、按键、假发送都做完才拍（只带一句话不带按键时也一样）。
                if send { try? await Task.sleep(nanoseconds: 100_000_000) }
                while m.isSending { try? await Task.sleep(nanoseconds: 50_000_000) }
                DebugSignals.quickDone = true
            }
        }
        if let a = args.first(where: { $0.hasPrefix("--debug-answer=") }), args.contains(where: { $0.hasPrefix("--debug-state=") }) {
            // 只在假数据下：替主人点一下这张卡的第一个选项（走同样的倒数和发送，发送器是假的）。
            let name = String(a.dropFirst("--debug-answer=".count))
            afterLoaded {
                guard let it = store.panel.attention.first(where: { $0.botName == name })?.item else { return }
                let label = it.decisions.first?.options.first?.label ?? "保留 7 天"
                store.replies.answer(key: it.answerKey(0), answer: label,
                                     message: ReplyText.answer(title: it.title, prompt: it.decisions.first?.prompt, answer: label),
                                     target: it.replyTarget)
            }
        }
        if args.contains("--debug-hotkey") {
            afterLoaded { store.recorder.show(offscreen: offscreen) }
        }
        if let a = args.first(where: { $0.hasPrefix("--debug-hover-card=") }) {
            let pick = String(a.dropFirst("--debug-hover-card=".count))
            afterLoaded { [weak self] in
                let list = store.panel.attention
                let card: PanelModel.Attention? = switch pick {
                case "unread": list.first { $0.kind == .unread }
                case "needs-you": list.first { $0.kind == .needsYou }
                default: list.first { $0.botName == pick }
                }
                if let card {
                    let panelFrame = self?.debugWindow?.frame ?? NSRect(x: 800, y: 120, width: PanelSize.width, height: 680)
                    let cardRect = NSRect(x: panelFrame.minX + Theme.gutter, y: panelFrame.maxY - 210,
                                          width: PanelSize.width - Theme.gutter * 2, height: 110)
                    store.preview.showNow(card, cardRect: cardRect, window: self?.debugWindow, offscreen: offscreen)
                    for _ in 0..<100 where !store.preview.isLoaded {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                DebugSignals.hoverDone = true
            }
        }
        if let a = args.first(where: { $0.hasPrefix("--debug-shot=") }) {
            let path = String(a.dropFirst("--debug-shot=".count))
            let target = args.first { $0.hasPrefix("--debug-shot-target=") }.map { String($0.dropFirst("--debug-shot-target=".count)) }
            // 快速派活：等填字、按键和假发送都做完再拍（最多等 15 秒）；浮卡：等全文加载完；其余等 0.7 秒画好。
            let quick = args.contains { $0.hasPrefix("--debug-quick=") }
            let hoverCard = args.contains { $0.hasPrefix("--debug-hover-card=") }
            afterLoaded { [weak self] in
                if quick {
                    for _ in 0..<300 where !DebugSignals.quickDone { try? await Task.sleep(nanoseconds: 50_000_000) }
                }
                if hoverCard {
                    for _ in 0..<300 where !DebugSignals.hoverDone { try? await Task.sleep(nanoseconds: 50_000_000) }
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
                var rep: NSBitmapImageRep?
                if target == "quick" {
                    rep = store.quick.snapshot()
                } else if target == "preview" {
                    rep = store.preview.snapshot()
                } else if hoverCard, let previewRep = store.preview.snapshot(),
                          let panelView = self?.debugWindow?.contentView {
                    panelView.layoutSubtreeIfNeeded()
                    if let panelRep = panelView.bitmapImageRepForCachingDisplay(in: panelView.bounds) {
                        panelView.cacheDisplay(in: panelView.bounds, to: panelRep)
                        rep = Self.compositeSideBySide(left: previewRep, right: panelRep, topOffset: 78)
                    }
                } else if let view = (target == "hotkey" ? NSApp.windows.first { $0.title == "快速派活快捷键" } : self?.debugWindow)?.contentView {
                    view.layoutSubtreeIfNeeded()
                    rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                    if let rep { view.cacheDisplay(in: view.bounds, to: rep) }
                }
                try? rep?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                NSApp.terminate(nil)
            }
        }
        if args.contains("--debug-open-settings") {
            afterLoaded { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                // 齿轮是纯 SwiftUI 按钮，没有可直接调用的系统控件：在窗口里它的位置上模拟按一下（不动真实鼠标）。
                guard let w = self?.debugWindow, let h = w.contentView?.bounds.height else { return }
                let at = NSPoint(x: PanelSize.width - Theme.gutter - 16, y: h - 18 - 22)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        w.sendEvent(e)
                    }
                }
            }
        }
        if args.contains("--debug-verify-expand") {
            runVerifyExpand()
            return
        }
        if args.contains("--debug-open-panel") {
            afterLoaded {
                NSApp.activate(ignoringOtherApps: true)
                for w in NSApp.windows where w.className.contains("StatusBar") {
                    Self.find(NSStatusBarButton.self, in: w.contentView)?.performClick(nil)
                }
            }
        }
    }

    /// 离屏透明自检：按真实 AppKit DisplayCycle 走一遍「悬停浮卡 → 点拍板展开 → 收起 → 未读浮卡 → 快速派活展开收起」，
    /// 使用隔离的 MonitorStore（不碰真实偏好和快捷键）、不激活应用、窗口全透明且不拦截鼠标，用于验证不会触发布局循环崩溃。
    @MainActor
    private func runVerifyExpand() {
        let suiteName = "debug.verify.\(UUID().uuidString)"
        let store = MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: suiteName)!)
        // 防止测试期间真实鼠标移动提前关掉悬停浮卡
        store.preview.closeDelay = 60
        let now = Date()
        let item = NeedsYouItem(
            uid: "verify-1", questionKey: "q1", botName: "笔记助手", host: .local,
            title: "摘要卡片默认用哪种样式？", summary: "两种排版都做好了，等你拍板。",
            updatedAt: now.addingTimeInterval(-120), jump: .appOnly, chatId: "verify-chat-1",
            fullText: "标准和简洁两种样式都已经实现并跑通测试，当前默认展示的是标准样式。\n\n你想让新建和已有视图默认用哪种？",
            decisions: [Decision(prompt: "默认用哪种样式？", options: [
                .init(label: "默认保持标准样式，简洁模式放在设置里可选", recommended: true),
                .init(label: "默认改成简洁模式"),
                .init(label: "第一次打开时弹出来让我选"),
            ])]
        )
        let unreadBot = BotStatus(
            name: "代码助手", host: .local, lastActivity: now.addingTimeInterval(-60), hasUnread: true,
            unreadSummary: "新版本已通过全部检查。",
            unreadChats: [UnreadChat(sessionId: "verify-unread", marker: "verify-unread@1",
                                     summary: "新版本已通过全部检查。", updatedAt: now.addingTimeInterval(-60),
                                     jump: .appOnly)]
        )
        var idleBot = BotStatus(name: "笔记助手", host: .local, lastActivity: now.addingTimeInterval(-600),
                                lastSaid: "等待拍板。")
        idleBot.homeWorktreeId = "folder:verify-home"
        store.debugFreeze(hosts: [HostSnapshot(host: .local, reachable: true, bots: [unreadBot, idleBot], needsYou: [item])], loaded: true)
        store.setPanelVisible(true)

        let controller = NSHostingController(rootView: PanelView(store: store))
        let panelWin = NSPanel(
            contentRect: NSRect(x: 900, y: 200, width: PanelSize.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panelWin.alphaValue = 0.001
        panelWin.ignoresMouseEvents = true
        panelWin.contentViewController = controller
        panelWin.orderBack(nil)
        debugWindow = panelWin

        Task { @MainActor in
            @MainActor func hideVisibleHelpers() {
                for w in NSApp.windows where w is AttentionPreviewPanel || w is QuickPanel {
                    w.alphaValue = 0.001
                    w.ignoresMouseEvents = true
                }
            }
            @MainActor func clickInPanel(x: CGFloat, y: CGFloat) {
                let pt = NSPoint(x: x, y: y)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(
                        with: type, location: pt, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panelWin.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1
                    ) {
                        panelWin.sendEvent(e)
                    }
                }
            }

            try? await Task.sleep(nanoseconds: 300_000_000)
            let initialH = panelWin.frame.height
            let cardRect = NSRect(x: panelWin.frame.minX + Theme.gutter, y: panelWin.frame.maxY - 210,
                                  width: PanelSize.width - Theme.gutter * 2, height: 110)

            // 1. 悬停拍板卡片，浮出悬停预览卡（透明、不抢焦点）
            if let needsCard = store.panel.attention.first(where: { $0.kind == .needsYou }) {
                store.preview.showNow(needsCard, cardRect: cardRect, window: panelWin, offscreen: false)
                hideVisibleHelpers()
            }
            try? await Task.sleep(nanoseconds: 350_000_000)

            // 2. 点击第一张拍板卡片的「拍板」按钮（触发 hideImmediately + 动画展开）
            let h1 = panelWin.contentView?.bounds.height ?? initialH
            clickInPanel(x: PanelSize.width - Theme.gutter - 45, y: h1 - 123)
            try? await Task.sleep(nanoseconds: 500_000_000)
            let expandedH = panelWin.frame.height

            // 3. 再次点击「收起」按钮
            let h2 = panelWin.contentView?.bounds.height ?? expandedH
            clickInPanel(x: PanelSize.width - Theme.gutter - 45, y: h2 - 123)
            try? await Task.sleep(nanoseconds: 450_000_000)
            let collapsedH = panelWin.frame.height

            // 4. 悬停未读卡片（会异步加载 Markdown 全文再变化高度），然后立即收起
            var previewLoadedH: CGFloat = 0
            if let unreadCard = store.panel.attention.first(where: { $0.kind == .unread }) {
                store.preview.showNow(unreadCard, cardRect: cardRect, window: panelWin, offscreen: false)
                hideVisibleHelpers()
                for _ in 0..<40 where !store.preview.isLoaded {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
                previewLoadedH = store.preview.previewFrame.height
                store.preview.hideImmediately()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            // 5. 打开快速派活小窗（离屏且不抢键盘焦点）并展开/收起对话列表
            store.openQuickDispatch(offscreen: true)
            let quickWin = NSApp.windows.first { $0 is QuickPanel }
            if let quickWin {
                quickWin.alphaValue = 0.001
                quickWin.ignoresMouseEvents = true
                quickWin.orderBack(nil)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let quickClosedH = quickWin?.frame.height ?? 0
            let quickTopBefore = quickWin?.frame.maxY ?? 0
            _ = store.quick.model.handle(.down)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let quickOpenH = quickWin?.frame.height ?? 0
            let quickTopOpen = quickWin?.frame.maxY ?? 0
            _ = store.quick.model.handle(.escape)
            try? await Task.sleep(nanoseconds: 250_000_000)
            let quickRestoredH = quickWin?.frame.height ?? 0
            store.quick.close(reason: "自检结束")
            try? await Task.sleep(nanoseconds: 200_000_000)

            let panelOk = expandedH > initialH + 80 && collapsedH < expandedH - 40
            let previewOk = previewLoadedH > 200
            let quickOk = quickOpenH > quickClosedH + 40
                && quickRestoredH < quickOpenH - 15
                && abs(quickTopOpen - quickTopBefore) < 2
            let ok = panelOk && previewOk && quickOk
            fputs("VERIFY_EXPAND panel(\(initialH)->\(expandedH)->\(collapsedH)) preview(\(previewLoadedH)) quick(\(quickClosedH)->\(quickOpenH)->\(quickRestoredH) topDelta=\(abs(quickTopOpen - quickTopBefore))) ok=\(ok)\n", stderr)
            panelWin.orderOut(nil)
            panelWin.close()
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            exit(ok ? 0 : 2)
        }
    }

    /// 等第一轮数据到了再做（最多等 15 秒）。
    @MainActor
    private func afterLoaded(_ action: @escaping @MainActor () async -> Void) {
        Task { @MainActor [weak self] in
            for _ in 0..<30 where self?.store?.lastRefresh == nil {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await action()
        }
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let hit = view as? T { return hit }
        for sub in view.subviews {
            if let hit = find(type, in: sub) { return hit }
        }
        return nil
    }

    /// 把悬停浮卡（左）与主面板（右）合成一张高分屏截图，方便验收排版与深浅色效果。
    private static func compositeSideBySide(left: NSBitmapImageRep, right: NSBitmapImageRep, topOffset: CGFloat) -> NSBitmapImageRep? {
        let scale = max(1, CGFloat(right.pixelsWide) / max(1, right.size.width))
        let pad: CGFloat = 18
        let gap: CGFloat = 10
        let leftSize = left.size
        let rightSize = right.size
        let totalW = pad * 2 + leftSize.width + gap + rightSize.width
        let totalH = pad * 2 + max(rightSize.height, topOffset + leftSize.height)
        let pixW = Int(ceil(totalW * scale))
        let pixH = Int(ceil(totalH * scale))
        guard let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixW, pixelsHigh: pixH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        canvas.size = NSSize(width: totalW, height: totalH)
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
        NSGraphicsContext.current = ctx
        let isDark = NSApp.appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = isDark ? NSColor(srgbRed: 0.09, green: 0.12, blue: 0.15, alpha: 1)
                        : NSColor(srgbRed: 0.92, green: 0.93, blue: 0.93, alpha: 1)
        bg.setFill()
        NSRect(origin: .zero, size: canvas.size).fill()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.45 : 0.16)
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        let rightRect = NSRect(x: pad + leftSize.width + gap, y: totalH - pad - rightSize.height,
                               width: rightSize.width, height: rightSize.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rightRect, xRadius: 12, yRadius: 12).addClip()
        right.draw(in: rightRect)
        NSGraphicsContext.restoreGraphicsState()

        let leftY = max(pad, totalH - pad - topOffset - leftSize.height)
        let leftRect = NSRect(x: pad, y: leftY, width: leftSize.width, height: leftSize.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: leftRect, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius).addClip()
        left.draw(in: leftRect)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        return canvas
    }
}

/// 截图用的摆拍开关（见文件顶部说明）。
enum DebugFlags {
    static let hoverBot: String? = CommandLine.arguments.first { $0.hasPrefix("--debug-hover=") }
        .map { String($0.dropFirst("--debug-hover=".count)) }
    static let expandArchived = CommandLine.arguments.contains("--debug-expand-archived")
    /// `--debug-expand-cards`：把等你拍板的卡片都摆成展开的样子。
    static let expandCards = CommandLine.arguments.contains("--debug-expand-cards")
}

/// 特殊状态的假数据（读取中 / 全空 / 本机连不上 / VPS 连不上）。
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

/// 调试流程之间的小信号（只在带调试参数启动时用）。
@MainActor
enum DebugSignals {
    /// `--debug-quick=` 的填字、按键、假发送都做完了。
    static var quickDone = false
    /// `--debug-hover-card=` 的浮卡已摆出并读完全文。
    static var hoverDone = false
}
