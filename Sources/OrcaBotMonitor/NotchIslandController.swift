import SwiftUI
import AppKit
import Combine
import OrcaMonitorCore

/// 刘海动态岛窗口与交互：显隐、定位、悬停展开收起（150 / 280ms）、轻页签、拍板与直接回复。
/// 省电：不起任何常驻定时器；只有悬停进出、刚忙完收回、展开倒数等一次性等待。
@MainActor
final class NotchIslandController: NSObject, NSWindowDelegate {
    let model: NotchIslandModel
    let ui = IslandUIState()
    let replies: ReplyCenter
    let reader: FullMessageReader
    let dispatcher: SharedDispatcher
    /// 派活卡（与快速派活小窗共用同一个 model）、岛上派活的倒数进度与空闲热区。
    let dispatchState: IslandDispatchState
    let drop = IslandDropRuntime()
    var actions = IslandActions()
    /// 自由文本回复的发送执行器（默认走 ReplyCenter.dispatch；单测可替换）。
    var replyDispatch: ((DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure>)?
    var replyUndoDelay: TimeInterval
    var replyLinger: TimeInterval = 1.2

    var hoverInDelay: TimeInterval = 0.15
    var hoverOutDelay: TimeInterval = 0.28
    /// 调试 / 单测：不用真实屏幕，用这份假刘海几何。
    var screenOverride: IslandGeometry.Screen?
    /// 自检：真上屏走一遍 AppKit 显示周期，但全透明、不接鼠标、不拿键盘。
    var debugTransparent = false
    var quiet: Bool { offscreen || debugTransparent }

    private(set) var offscreen = false
    private(set) var isShown = false
    private(set) var hovering = false
    private(set) var paused = false
    private(set) var panel: NotchIslandPanel?
    private var host: FirstMouseHostingView<NotchIslandRoot>?
    private var measuredHeight: CGFloat = 0
    private var placeScheduled = false
    private var placing = false
    private var pendingDuration: TimeInterval?
    private var showGeneration = 0
    var heldDecisionPage: NotchIsland.Page?
    var lastDecisionIndex = 0
    var heldUnreadPage: NotchIsland.Page?
    var lastUnreadIndex = 0
    private var expandTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    var loadTask: Task<Void, Never>?
    var recentLoadTask: Task<Void, Never>?
    var recentLoadKey: String?
    var replyTasks: [String: Task<Void, Never>] = [:]
    var keyMonitor: Any?
    private var outboxSink: AnyCancellable?
    private var lingerTask: Task<Void, Never>?
    private var wheelMonitor: Any?
    private var wheelAccum: CGFloat = 0
    var reportedWatchingBusy = false
    var suppressCollapseOnStateChange = false
    /// 调试 / 单测可注入的窗口可见性覆盖；nil 时走真实窗口可见性判断。
    var visibilityOverride: Bool?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(model: NotchIslandModel, replies: ReplyCenter, reader: FullMessageReader, dispatcher: SharedDispatcher? = nil,
         quickModel: QuickDispatchModel? = nil) {
        self.model = model; self.replies = replies; self.reader = reader
        let shared = dispatcher ?? quickModel?.dispatcher ?? SharedDispatcher()
        self.dispatcher = shared
        self.dispatchState = IslandDispatchState(model: quickModel ?? QuickDispatchModel(
            defaults: UserDefaults(suiteName: "local.orca-bot-monitor.island-standalone") ?? .standard,
            preferNewChat: true, dispatcher: shared))
        self.replyUndoDelay = replies.undoDelay
        super.init()
        setUpDropHooks()
    }

    // MARK: - 生命周期

    func start(offscreen: Bool) {
        self.offscreen = offscreen
        panel = makePanel()
        refreshScreen()
        guard !offscreen else { return }
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.willSleepNotification) { $0.setPaused(true) }
        observe(ws, NSWorkspace.didWakeNotification) { $0.setPaused(false) }
        observe(ws, NSWorkspace.activeSpaceDidChangeNotification) { $0.syncWatchingBusy() }
        let dist = DistributedNotificationCenter.default()
        observe(dist, Notification.Name("com.apple.screenIsLocked")) { $0.setPaused(true) }
        observe(dist, Notification.Name("com.apple.screenIsUnlocked")) { $0.setPaused(false) }
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) {
            $0.refreshScreen(); $0.render(duration: 0)
        }
    }

    /// 开关关掉：收窗口、停一切等待与监听。
    func teardown() {
        for (c, t) in observers { c.removeObserver(t) }
        observers = []
        cancelHoverTasks()
        teardownDrop()
        cancelAcceptLoads()
        for (_, t) in replyTasks { t.cancel() }
        replyTasks = [:]
        removeKeyMonitor()
        stopExpandedHelpers()
        dispatchState.cancelAll()
        if let p = panel { p.delegate = nil; p.quickLook = nil; p.allowsKey = false; p.orderOut(nil); p.close() }
        panel = nil; host = nil
        isShown = false
        syncWatchingBusy()
    }

    private func observe(_ c: NotificationCenter, _ name: Notification.Name, _ f: @escaping (NotchIslandController) -> Void) {
        let t = c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
        observers.append((c, t))
    }

    func setPaused(_ p: Bool) {
        guard paused != p else { return }
        paused = p
        if p && isDropActive { cancelDropZone() }
        syncDropRegistration()
        render(duration: 0)
    }

    /// 有刘海的内建屏优先；没有就用带菜单栏的主屏顶部正中。
    func refreshScreen() {
        defer { syncDropRegistration() }
        if let o = screenOverride { ui.screen = o; return }
        let screens = NSScreen.screens
        if let s = screens.first(where: { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }) {
            ui.screen = IslandGeometry.screen(frame: s.frame, safeTop: s.safeAreaInsets.top,
                                              leftAreaWidth: s.auxiliaryTopLeftArea?.width,
                                              rightAreaWidth: s.auxiliaryTopRightArea?.width)
        } else {
            ui.screen = .external(screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        }
    }

    // MARK: - 状态变化

    func stateChanged(from old: NotchIsland) {
        let wasMode = ui.mode
        resolvePage()
        dispatchStateChanged()
        let duration: TimeInterval
        if old.mode == .hidden { duration = 0.22 }
        else if ui.mode == .decision && wasMode != .decision { duration = 0.26 }
        else { duration = 0.22 }
        if !Self.expandable(ui.mode) && ui.expanded && !ui.home { setExpanded(false) }
        render(duration: duration)
        // 「已发给…」停留结束后的这次刷新，也要让移开了鼠标的展开卡收起来。
        if !suppressCollapseOnStateChange { scheduleCollapseIfFree() }
    }

    static func expandable(_ m: NotchIsland.Mode) -> Bool { m != .hidden }

    /// 按当前状态摆好窗口（显示 / 隐藏 / 改尺寸）。
    func render(duration: TimeInterval) {
        defer { updateHotZone(); syncWatchingBusy() }
        resolvePage()
        if (ui.mode == .hidden && !ui.home && !isDropActive) || paused {
            if ui.expanded { setExpanded(false) }
            hide()
            return
        }
        let nextWidth = targetSize().width
        if ui.contentWidth != nextWidth { ui.contentWidth = nextWidth }
        loadExpandedContentIfNeeded(retryFailedRecent: false)
        if !isShown { show() } else { place(duration: duration) }
    }
    /// 这一页拍板要不要扣住：输入框开着，或它的回答正在倒数 / 发送 / 刚发出（「已发给…」还在显示）。
    func isHolding(_ id: String) -> Bool {
        if ui.inputOpen && ui.decisionResolved.page?.id == id { return true }
        guard let e = replies.entry(id) else { return false }
        switch e.phase {
        case .counting, .sending: return true
        case .sent(let at): return Date().timeIntervalSince(at) < replies.linger
        case .failed: return false
        }
    }

    var isHeldOpen: Bool {
        if isHeldByDropOrMedia { return true }
        if let pid = ui.decisionResolved.page?.id, isHolding(pid) { return true }
        return isHoldingAnyReply || isHoldingDispatch
    }

    func cancelHoverTasksForDrop() { cancelHoverTasks() }

    // MARK: - 悬停

    func pointerEntered() {
        hovering = true
        collapseTask?.cancel(); collapseTask = nil
        if ui.mode == .justDone { actions.pauseJustDone() }
        guard !ui.expanded, Self.expandable(ui.mode) else { return }
        expandTask?.cancel()
        let d = hoverInDelay
        expandTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            guard !Task.isCancelled, let self, self.hovering else { return }
            self.expandTask = nil
            self.setExpanded(true)
        }
    }

    func pointerExited() {
        hovering = false
        expandTask?.cancel(); expandTask = nil
        if !ui.expanded && ui.mode == .justDone {
            scheduleJustDoneDismiss()
        } else {
            scheduleCollapseIfFree()
        }
    }

    private func scheduleJustDoneDismiss() {
        guard collapseTask == nil else { return }
        let d = hoverOutDelay
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.collapseTask = nil
            guard !self.hovering, !self.ui.expanded, self.ui.mode == .justDone else { return }
            self.actions.clearJustDone()
        }
    }

    func scheduleCollapseIfFree() {
        guard ui.expanded, !hovering, !isHeldOpen, collapseTask == nil else { return }
        let d = hoverOutDelay
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.collapseTask = nil
            guard !self.hovering, !self.isHeldOpen else { return }
            self.setExpanded(false)
        }
    }

    private func cancelHoverTasks() {
        expandTask?.cancel(); expandTask = nil
        collapseTask?.cancel(); collapseTask = nil
    }

    func setExpanded(_ on: Bool) {
        guard ui.expanded != on else { return }
        if on && !Self.expandable(ui.mode) && !ui.home { return }
        let wasJustDone = ui.mode == .justDone
        ui.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ui.expanded = on
        if on {
            ui.activeTab = model.state.defaultTab ?? ui.activeTab
            ui.expandedBusyId = nil
            ui.expandedRecentId = nil
            startExpandedHelpers()
        } else {
            if ui.inputOpen { ui.inputOpen = false }
            ui.expandedBusyId = nil
            ui.expandedRecentId = nil
            if ui.hasKeyboard || ui.focusedDraftKey != nil || panel?.allowsKey == true { relinquishKeyboard() }
            stopExpandedHelpers()
            cancelAcceptLoads()
            quickLook.close()
            if wasJustDone && !isHeldOpen { actions.clearJustDone() }
            dispatchDidCollapse()
        }
        measuredHeight = 0
        resolvePage()
        syncWatchingBusy()
        let nextWidth = targetSize().width
        if ui.contentWidth != nextWidth { ui.contentWidth = nextWidth }
        loadExpandedContentIfNeeded(retryFailedRecent: true)
        // 先在布局周期之外把新内容量一遍（视图把高度报回 contentHeightChanged），再一次性设好窗口尺寸。
        if isShown { host?.layoutSubtreeIfNeeded() }
        pendingDuration = on ? 0.22 : 0.18
        place(duration: pendingDuration!)
        if on { schedulePlace() } else if ui.mode == .hidden { render(duration: 0.18) }
    }

    /// 只在展开期间：跟着回答进度更新（倒数完 → 发送 → 已发给 → 下一件）、滚轮翻页。
    private func startExpandedHelpers() {
        outboxSink = replies.$outbox.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.ui.expanded else { return }
                self.recheckAfterInteraction()
                self.scheduleLingerRecheck()
            }
        }
        guard !quiet, wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleWheel(e) ? nil : e
        }
    }

    /// 一次交互结束（撤销、收起输入框、发完）：按最新状态重摆，鼠标不在岛上就收起。
    func recheckAfterInteraction() {
        render(duration: 0.18)
        scheduleCollapseIfFree()
    }

    /// 「已发给…」只停留一会儿，之后没有任何回答进度变化来提醒：到点自己再看一次（一次性等待）。
    private func scheduleLingerRecheck() {
        guard let id = ui.page?.id, case .sent(let at)? = replies.entry(id)?.phase else { return }
        let wait = max(0, replies.linger - Date().timeIntervalSince(at)) + 0.05
        lingerTask?.cancel()
        lingerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.lingerTask = nil
            self.recheckAfterInteraction()
        }
    }

    private func stopExpandedHelpers() {
        lingerTask?.cancel(); lingerTask = nil
        outboxSink = nil
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        wheelAccum = 0
    }

    /// 滚轮翻页：横向随时翻；纵向在未读页留给全文滚动。动量滚动不翻。
    private func handleWheel(_ e: NSEvent) -> Bool {
        guard ui.resolved.total > 1, e.momentumPhase.isEmpty else { return false }
        let horizontal = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY)
        if !horizontal && ui.page?.isDecision == false { return false }
        wheelAccum += horizontal ? e.scrollingDeltaX : e.scrollingDeltaY
        if e.phase == .ended || e.phase == .cancelled { wheelAccum = 0 }
        guard abs(wheelAccum) > 24 else { return true }
        wheelAccum < 0 ? next() : previous()
        wheelAccum = 0
        return true
    }

    // MARK: - 窗口

    func targetSize() -> CGSize {
        let layout = IslandGeometry.collapsedLayout(ui.mode, busy: model.state.busy, screen: ui.screen)
        if let s = dropTargetSize(measuredHeight: measuredHeight) { return s }
        guard ui.expanded else { return layout.size }
        let w = IslandGeometry.expandedWidth(ui.mode, busy: model.state.busy, screen: ui.screen)
        let h = measuredHeight > 0 ? measuredHeight : layout.size.height + 60
        return CGSize(width: w, height: ceil(h))
    }

    func targetFrame() -> CGRect {
        let layout = IslandGeometry.collapsedLayout(ui.mode, busy: model.state.busy, screen: ui.screen)
        let size = targetSize()
        return IslandGeometry.frame(size: size, leftWing: (ui.expanded || isDropActive) ? nil : layout.leftWing, screen: ui.screen)
    }

    var frame: NSRect { panel?.frame ?? .zero }

    func contentHeightChanged(_ h: CGFloat) {
        guard abs(measuredHeight - h) >= 0.5 else { return }
        measuredHeight = h
        if ui.expanded || isDropActive { schedulePlace() }
    }

    private func show() {
        guard let p = panel else { return }
        isShown = true
        showGeneration += 1
        let f = targetFrame()
        if offscreen { p.setFrame(f, display: true); return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var start = f
        if !reduce, case .notch(let n, _) = ui.screen {
            start = NSRect(x: n.midX - n.width / 2, y: f.minY, width: n.width, height: f.height)
        }
        p.setFrame(start, display: false)
        p.alphaValue = 0
        p.ignoresMouseEvents = debugTransparent
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.15 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            p.animator().alphaValue = debugTransparent ? 0.001 : 1
            if start != f { p.animator().setFrame(f, display: true) }
        } completionHandler: { [weak p] in p?.invalidateShadow() }
    }

    private func hide() {
        guard isShown, let p = panel else { return }
        isShown = false
        cancelHoverTasks()
        if ui.inputOpen { closeInput() }
        showGeneration += 1
        let gen = showGeneration
        if offscreen { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.15 : 0.22
            p.animator().alphaValue = 0
        } completionHandler: { [weak self, weak p] in
            MainActor.assumeIsolated {
                guard let self, self.showGeneration == gen else { return }
                p?.orderOut(nil)
            }
        }
    }

    /// 改尺寸挪到下一轮主循环，避免在 AppKit 布局期间同步改窗口（出过布局循环闪退）。
    func schedulePlace() {
        guard isShown, !placeScheduled else { return }
        placeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.placeScheduled = false
            self.place(duration: self.pendingDuration ?? 0.18)
        }
    }

    /// 手动定位：尺寸一律由这里设 frame，NSHostingView 不许自己改窗口。
    func place(duration: TimeInterval) {
        guard isShown, let p = panel, !placing else { return }
        placing = true
        defer { placing = false; pendingDuration = nil }
        let f = targetFrame()
        if ui.contentWidth != f.width { ui.contentWidth = f.width }
        guard f != p.frame else { return }
        if offscreen || duration <= 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            p.setFrame(f, display: true)
            p.invalidateShadow()
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            p.animator().setFrame(f, display: true)
        } completionHandler: { [weak p] in p?.invalidateShadow() }
    }

    private func makePanel() -> NotchIslandPanel {
        let p = NotchIslandPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 32),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isFloatingPanel = true
        // 菜单栏那一条是 mainMenu 层（实测 Window Server「Menubar」窗口 layer 24）；高一层才盖得住，再高没必要。
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.delegate = self
        p.quickLook = quickLook
        p.appearance = IslandTheme.current.windowAppearance
        let root = NotchIslandRoot(model: model, ui: ui, replies: replies, act: IslandViewActions(self), dispatch: dispatchState)
        let host = FirstMouseHostingView(rootView: root)
        // 照抄悬停浮卡：关掉自动调窗 + 普通 NSView 容器，窗口尺寸只由 place() 手动设。
        host.sizingOptions = []
        host.onHoverChanged = { [weak self] inside in inside ? self?.pointerEntered() : self?.pointerExited() }
        p.contentView = makeDropContainer(hosting: host)
        self.host = host
        return p
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let p = panel, notification.object as? NSWindow === p else { return }
        removeKeyMonitor()
        p.allowsKey = false
        ui.hasKeyboard = false
        ui.keyboardSummoned = false
        if ui.focusedDraftKey != nil { ui.focusedDraftKey = nil }
        scheduleCollapseIfFree()
    }

    /// 宿主视图的自动调窗选项（单测断言已关闭）。
    var hostingSizingOptions: NSHostingSizingOptions? { host?.sizingOptions }
    var isHostingDetachedFromWindowRoot: Bool {
        guard let p = panel, let host else { return false }
        return p.contentView !== host && host.superview === p.contentView
    }

    /// 调试截图：在背后把岛画成图片（等未读 / 刚忙完按需读全文读完）。
    func snapshot() -> NSBitmapImageRep? {
        guard let p = panel, let view = p.contentView, isShown else { return nil }
        for _ in 0..<150 {
            if loadTask != nil || recentLoadTask != nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02)); continue
            }
            break
        }
        for _ in 0..<6 {
            place(duration: 0)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
}
