import SwiftUI
import AppKit
import Combine
import OrcaMonitorCore

/// 岛窗口：不抢焦点的浮窗；只有主人点了「自己写回复…」才临时允许成为键盘窗口。
/// 不加 fullScreenAuxiliary（第一版不盖在全屏应用上）；不让系统把它挤出菜单栏那一条。
final class NotchIslandPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// 岛上按钮要走的现有路径（跳转、本机标已读、打开快速派活回复）。
struct IslandActions {
    var jump: (JumpTarget) -> Void = { _ in }
    var markRead: (PanelModel.Attention) -> Void = { _ in }
    var reply: (PanelModel.Attention, String?) -> Void = { _, _ in }
}

/// 岛上「看得见的交互状态」：展开没有、眼前是哪一页、输入框、草稿、未读全文。
@MainActor
final class IslandUIState: ObservableObject {
    @Published var expanded = false
    @Published var resolved = IslandPager.Resolved(page: nil, index: nil, total: 0)
    @Published var inputOpen = false
    /// 草稿按页记（属于哪一件就只发给哪一件）。
    @Published var drafts: [String: String] = [:]
    @Published var unreadContent: [String: AttentionPreviewModel.Content] = [:]
    /// 眼前显示的状态（正扣着一页时以那一页为准）。
    @Published var mode: NotchIsland.Mode = .hidden
    @Published var screen: IslandGeometry.Screen = .external(.zero)
    @Published var contentWidth: CGFloat = 0
    @Published var reduceMotion = false
    /// 每次打开输入框加一，让输入框重新拿焦点。
    @Published var focusToken = 0

    var page: NotchIsland.Page? { resolved.page }

    /// 未读全文的键：机器 + 未读 marker（同一机器人换了对话或有新回复，marker 就变，当新内容重读）。
    static func unreadKey(_ p: NotchIsland.Page) -> String {
        FullMessageReader.cacheKey(host: p.attention.host, marker: p.attention.unreadMarkers.first ?? p.id)
    }
    var isExternal: Bool { if case .external = screen { return true }; return false }
}

/// 刘海动态岛窗口与交互：显隐、定位、悬停展开收起（150 / 280ms）、翻页、拍板发送（共用面板的回答标识与 3 秒撤销）。
/// 省电：不起任何常驻定时器；只有悬停进出、刚忙完收回、展开时的倒数（由视图里的 TimelineView 每秒变一次）几种一次性等待。
@MainActor
final class NotchIslandController: NSObject {
    let model: NotchIslandModel
    let ui = IslandUIState()
    let replies: ReplyCenter
    let reader: FullMessageReader
    var actions = IslandActions()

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
    var heldPage: NotchIsland.Page?
    var lastIndex = 0
    private var expandTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    var loadTask: Task<Void, Never>?
    private var outboxSink: AnyCancellable?
    private var lingerTask: Task<Void, Never>?
    private var wheelMonitor: Any?
    private var wheelAccum: CGFloat = 0
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(model: NotchIslandModel, replies: ReplyCenter, reader: FullMessageReader) {
        self.model = model; self.replies = replies; self.reader = reader
        super.init()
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
        loadTask?.cancel(); loadTask = nil
        stopExpandedHelpers()
        if let p = panel { p.allowsKey = false; p.orderOut(nil); p.close() }
        panel = nil; host = nil
        isShown = false
    }

    private func observe(_ c: NotificationCenter, _ name: Notification.Name, _ f: @escaping (NotchIslandController) -> Void) {
        let t = c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
        observers.append((c, t))
    }

    private func setPaused(_ p: Bool) {
        guard paused != p else { return }
        paused = p
        render(duration: 0)
    }

    /// 有刘海的内建屏优先；没有就用带菜单栏的主屏顶部正中。
    func refreshScreen() {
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
        let duration: TimeInterval
        if old.mode == .hidden { duration = 0.22 }
        else if ui.mode == .decision && wasMode != .decision { duration = 0.26 }
        else { duration = 0.22 }
        if !Self.expandable(ui.mode) && ui.expanded { setExpanded(false) }
        render(duration: duration)
        // 「已发给…」停留结束后的这次刷新，也要让移开了鼠标的展开卡收起来。
        scheduleCollapseIfFree()
    }

    static func expandable(_ m: NotchIsland.Mode) -> Bool { m == .busy || m == .decision || m == .unread }

    /// 按当前状态摆好窗口（显示 / 隐藏 / 改尺寸）。
    func render(duration: TimeInterval) {
        resolvePage()
        if ui.mode == .hidden || paused {
            if ui.expanded { setExpanded(false) }
            hide()
            return
        }
        let nextWidth = targetSize().width
        if ui.contentWidth != nextWidth { ui.contentWidth = nextWidth }
        if ui.expanded, let p = ui.page, !p.isDecision { loadUnread(p) }
        if !isShown { show() } else { place(duration: duration) }
    }

    /// 眼前这一页：认页的标识，倒数 / 发送中 / 有草稿时扣住原来那一件不换人。
    func resolvePage() {
        var selected = ui.page?.id
        let holding = selected.map(isHolding) ?? false
        if !ui.expanded && !holding { selected = nil; lastIndex = 0 }
        let r = IslandPager.resolve(pages: model.state.pages, selected: selected, held: heldPage,
                                    holding: holding, lastIndex: lastIndex)
        heldPage = r.page
        if let i = r.index { lastIndex = i }
        if r != ui.resolved { ui.resolved = r }
        // 正扣着的那一页已不在队列里（倒数 / 发送中 / 输入框开着）：按那一页继续显示，交互结束再按新状态来。
        let mode: NotchIsland.Mode = r.orphaned ? (r.page?.isDecision == true ? .decision : .unread) : model.state.mode
        if ui.mode != mode { ui.mode = mode }
    }

    /// 这一页要不要扣住：输入框开着，或它的回答正在倒数 / 发送 / 刚发出（「已发给…」还在显示）。
    func isHolding(_ id: String) -> Bool {
        if ui.inputOpen && ui.page?.id == id { return true }
        guard let e = replies.entry(id) else { return false }
        switch e.phase {
        case .counting, .sending: return true
        case .sent(let at): return Date().timeIntervalSince(at) < replies.linger
        case .failed: return false
        }
    }

    var isHeldOpen: Bool { ui.page.map { isHolding($0.id) } ?? false }

    // MARK: - 悬停

    func pointerEntered() {
        hovering = true
        collapseTask?.cancel(); collapseTask = nil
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
        scheduleCollapseIfFree()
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
        if on && !Self.expandable(ui.mode) { return }
        ui.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ui.expanded = on
        if on {
            startExpandedHelpers()
        } else {
            if ui.inputOpen { closeInput() }
            stopExpandedHelpers()
            loadTask?.cancel(); loadTask = nil
        }
        measuredHeight = 0
        resolvePage()
        let nextWidth = targetSize().width
        if ui.contentWidth != nextWidth { ui.contentWidth = nextWidth }
        if on, let p = ui.page, !p.isDecision { loadUnread(p) }
        // 先在布局周期之外把新内容量一遍（视图把高度报回 contentHeightChanged），再一次性设好窗口尺寸。
        if isShown { host?.layoutSubtreeIfNeeded() }
        pendingDuration = on ? 0.22 : 0.18
        place(duration: pendingDuration!)
        if on { schedulePlace() }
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
        guard ui.expanded else { return layout.size }
        let w = IslandGeometry.expandedWidth(ui.mode, busy: model.state.busy, screen: ui.screen)
        let h = measuredHeight > 0 ? measuredHeight : layout.size.height + 60
        return CGSize(width: w, height: ceil(h))
    }

    func targetFrame() -> CGRect {
        let layout = IslandGeometry.collapsedLayout(ui.mode, busy: model.state.busy, screen: ui.screen)
        let size = targetSize()
        return IslandGeometry.frame(size: size, leftWing: ui.expanded ? nil : layout.leftWing, screen: ui.screen)
    }

    var frame: NSRect { panel?.frame ?? .zero }

    func contentHeightChanged(_ h: CGFloat) {
        guard abs(measuredHeight - h) >= 0.5 else { return }
        measuredHeight = h
        if ui.expanded { schedulePlace() }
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
        let root = NotchIslandRoot(model: model, ui: ui, replies: replies, act: IslandViewActions(self))
        let host = FirstMouseHostingView(rootView: root)
        // 照抄悬停浮卡：关掉自动调窗 + 普通 NSView 容器，窗口尺寸只由 place() 手动设。
        host.sizingOptions = []
        host.onHoverChanged = { [weak self] inside in inside ? self?.pointerEntered() : self?.pointerExited() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        p.contentView = container
        self.host = host
        return p
    }

    /// 宿主视图的自动调窗选项（单测断言已关闭）。
    var hostingSizingOptions: NSHostingSizingOptions? { host?.sizingOptions }
    var isHostingDetachedFromWindowRoot: Bool {
        guard let p = panel, let host else { return false }
        return p.contentView !== host && host.superview === p.contentView
    }

    /// 调试截图：在背后把岛画成图片（等未读全文读完）。
    func snapshot() -> NSBitmapImageRep? {
        guard let p = panel, let view = p.contentView, isShown else { return nil }
        for _ in 0..<150 {
            if let p = ui.page, ui.expanded, case .loading = ui.unreadContent[IslandUIState.unreadKey(p)] {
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
