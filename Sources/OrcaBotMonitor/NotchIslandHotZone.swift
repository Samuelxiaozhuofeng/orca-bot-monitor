import AppKit
import OrcaMonitorCore

/// 刘海动态岛「空闲热区」：岛空闲时整块窗口是收掉的（orderOut），感知不到鼠标；
/// 这个只在空闲时存在的透明小窗口盖在物理刘海上（没刘海就盖在主屏菜单栏正中 140×22），
/// 鼠标进来停够 180ms 回调一次 onSummon（呼出主页卡），停不够就离开不算。
///
/// 省电红线（见 AGENTS.md「省电」）：
/// - 鼠标进出只靠窗口自己的 NSTrackingArea（系统派发），不装全局鼠标监听、不起任何 Timer / 轮询；
/// - 180ms 停留用一次性延迟任务，离开 / stop 立即取消；
/// - 不算「窗口开着」（调度只认菜单栏面板和快速派活小窗），显示它不改变读取节奏。
///
/// 接线约定（由调用方负责，本零件不自己判断）：岛空闲时 start()，岛有内容 / 展开、锁屏睡眠、刘海开关关掉时 stop()。
/// 点击：窗口必须显式接收鼠标才能收到进出事件，所以热区范围内的点击会被它接住、不会穿透给下面的菜单栏；
/// 为了不让点击白白丢掉，热区里点一下等同于「立即呼出」（onSummon，不等 180ms）。
@MainActor
final class NotchIslandHotZone {
    /// 停留多久才算「想呼出」（原型定稿 180ms）。
    static let defaultDwell: TimeInterval = 0.18
    /// 没有刘海的屏：菜单栏正中这么大一块。
    static let externalSize = CGSize(width: 140, height: 22)

    /// 停够时间（或在热区里点了一下）时回调；每次进入最多一次，离开再进来才会有下一次。
    var onSummon: (() -> Void)?
    /// 刘海屏拖放回调（仅在刘海屏启用；热区窗口尺寸不变，绝不放大吃掉菜单栏点击）。
    var onDragEntered: ((NSPasteboard) -> Bool)?
    var onDragUpdated: ((NSPasteboard) -> Bool)?
    var onDragExited: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onPerformDrop: ((NSPasteboard) -> Bool)?
    var dwell: TimeInterval = NotchIslandHotZone.defaultDwell
    /// 停留等待用的一次性睡眠（默认真实时间；单测注入假钟精确推进）。被取消时立刻返回。
    var sleep: @Sendable (TimeInterval) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
    /// 调试 / 测试用：指定屏幕参数，不读真实 NSScreen。
    var screenOverride: IslandGeometry.Screen?

    private(set) var isRunning = false
    private(set) var dropEnabled = false
    private(set) var panel: NotchIslandHotZonePanel?
    /// 当前热区在屏幕上的位置（屏幕坐标，左下角原点）。
    private(set) var frame: CGRect = .zero
    private var dwellTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var pointerInside = false
    private var firedThisVisit = false

    /// 有没有挂着的一次性停留任务（测试用：stop 之后必须为 false）。
    var hasPendingDwell: Bool { dwellTask != nil }
    /// 有没有挂着的屏幕变化监听（测试用：stop 之后必须为 false）。
    var isObservingScreens: Bool { screenObserver != nil }

    init() {}

    // MARK: - 位置

    /// 热区位置：刘海屏正好盖住物理刘海；没刘海的屏在顶部正中 140×22（贴着顶边，落在菜单栏里）。
    static func frame(for screen: IslandGeometry.Screen) -> CGRect {
        switch screen {
        case .notch(let r, _):
            return r.integral
        case .external(let s):
            let w = externalSize.width, h = externalSize.height
            return CGRect(x: (s.midX - w / 2).rounded(), y: s.maxY - h, width: w, height: h)
        }
    }

    /// 当前屏幕参数：与岛同一算法（有刘海的内建屏优先；没有就用带菜单栏的主屏）。
    static func currentScreen() -> IslandGeometry.Screen {
        let screens = NSScreen.screens
        if let s = screens.first(where: { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }) {
            return IslandGeometry.screen(frame: s.frame, safeTop: s.safeAreaInsets.top,
                                         leftAreaWidth: s.auxiliaryTopLeftArea?.width,
                                         rightAreaWidth: s.auxiliaryTopRightArea?.width)
        }
        return .external(screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
    }

    // MARK: - 开关

    /// 岛进入空闲时调用：摆好透明热区窗口并开始感知鼠标（重复调用无副作用，只重新定位）。
    func start() {
        let p = panel ?? makePanel()
        panel = p
        reposition()
        if !isRunning {
            isRunning = true
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reposition() }
            }
        }
        p.orderFrontRegardless()
    }

    /// 岛不再空闲 / 锁屏 / 关刘海时调用：收掉窗口、取消挂着的停留任务和屏幕监听，什么都不留。
    func stop() {
        cancelDwell()
        pointerInside = false
        firedThisVisit = false
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        screenObserver = nil
        isRunning = false
        if let p = panel {
            p.orderOut(nil)
            p.close()
        }
        panel = nil
    }

    /// 屏幕参数变了（接上 / 拔掉显示器、改分辨率）：重新算位置。
    func reposition() {
        frame = Self.frame(for: screenOverride ?? Self.currentScreen())
        panel?.setFrame(frame, display: false)
    }

    func setDropEnabled(_ enabled: Bool) {
        dropEnabled = enabled
        (panel?.contentView as? NotchIslandHotZoneView)?.setDropEnabled(enabled)
    }

    // MARK: - 鼠标（由窗口的 NSTrackingArea 派发；测试直接调用）

    func pointerEntered() {
        guard isRunning else { return }
        pointerInside = true
        guard !firedThisVisit, dwellTask == nil else { return }
        let wait = dwell, sleep = sleep
        dwellTask = Task { [weak self] in
            await sleep(wait)
            guard !Task.isCancelled else { return }
            self?.dwellElapsed()
        }
    }

    func pointerExited() {
        pointerInside = false
        firedThisVisit = false
        cancelDwell()
    }

    /// 热区里点了一下：点击本来就会被热区接住，干脆立即呼出，不让这一下白点。
    func clicked() {
        guard isRunning, !firedThisVisit else { return }
        cancelDwell()
        fire()
    }

    private func dwellElapsed() {
        dwellTask = nil
        guard isRunning, pointerInside, !firedThisVisit else { return }
        fire()
    }

    private func fire() {
        firedThisVisit = true
        onSummon?()
    }

    private func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
    }

    private func makePanel() -> NotchIslandHotZonePanel {
        let p = NotchIslandHotZonePanel(contentRect: NSRect(origin: .zero, size: Self.externalSize),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .statusBar
        // 不加 fullScreenAuxiliary：全屏应用之上不出现（与岛一致）。
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.alphaValue = 1
        // 全透明窗口默认会把鼠标让给下面；必须显式接收才收得到进出事件（代价：热区里的点击也被接住）。
        p.ignoresMouseEvents = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.animationBehavior = .none
        p.becomesKeyOnlyIfNeeded = true
        let v = NotchIslandHotZoneView(frame: NSRect(origin: .zero, size: Self.externalSize))
        v.autoresizingMask = [.width, .height]
        v.zone = self
        v.setDropEnabled(dropEnabled)
        p.contentView = v
        return p
    }
}

/// 热区窗口：永远不成为键盘 / 主窗口，不抢焦点。
final class NotchIslandHotZonePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 热区内容：什么都不画，只挂一块跟着尺寸走的 NSTrackingArea，并在刘海屏启用拖放接收。
final class NotchIslandHotZoneView: NSView {
    weak var zone: NotchIslandHotZone?
    private var area: NSTrackingArea?
    private(set) var dropEnabled = false

    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setDropEnabled(_ enabled: Bool) {
        guard dropEnabled != enabled else { return }
        dropEnabled = enabled
        if enabled {
            registerForDraggedTypes(IslandDropPasteboard.acceptedTypes)
        } else {
            unregisterDraggedTypes()
        }
    }

    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
        super.updateTrackingAreas()
    }

    var trackingAreaCount: Int { trackingAreas.count }

    override func mouseEntered(with event: NSEvent) {
        zone?.pointerEntered()
    }

    override func mouseExited(with event: NSEvent) {
        zone?.pointerExited()
    }

    override func mouseDown(with event: NSEvent) {
        zone?.clicked()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard dropEnabled, zone?.onDragEntered?(sender.draggingPasteboard) == true else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard dropEnabled, (zone?.onDragUpdated ?? zone?.onDragEntered)?(sender.draggingPasteboard) == true else { return [] }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard dropEnabled else { return }
        zone?.onDragExited?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        guard dropEnabled else { return }
        zone?.onDragEnded?()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard dropEnabled else { return false }
        return zone?.onPerformDrop?(sender.draggingPasteboard) ?? false
    }
}
