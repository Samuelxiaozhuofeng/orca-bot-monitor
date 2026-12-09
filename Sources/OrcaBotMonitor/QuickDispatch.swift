import SwiftUI
import AppKit
import OrcaMonitorCore

/// 快速派活面板里能按的键（由小窗的按键监听翻译过来，方便单独测试键位）。
enum QuickKey: Equatable {
    case left, right, up, down
    case tab(back: Bool)
    /// ⌥1~⌥9：直达第 n 个 bot（从 1 数）。
    case option(Int)
    case enter
    /// ⌘↵：不管选了什么都开新对话发出。
    case commandEnter
    case escape
}

/// 按键之后面板要做什么。
enum QuickKeyResult: Equatable {
    /// 键被面板用掉了（换机器人 / 换对话 / 收起列表）。
    case handled
    /// 交给输入框自己处理（比如已打字时 ←→ 移动光标）。
    case passThrough
    case submit(forceNew: Bool)
    case close
}

/// 一次派活要做的事（交给 ReplyCenter 执行）。
struct DispatchRequest {
    var message: String
    var bot: BotStatus
    var destination: DispatchDestination
    var helper: DispatchHelper
    /// 发到主对话时，面板刚读到的主对话编号（发送、比对身份、发完跳转共用这一份）；没读到为 nil，由发送层现查。
    var homeChatId: String? = nil
    /// 不为空 = 原样重放上次没确认的那次写命令（只会是那一次，不会多发 / 多开）。
    var replay: DispatchReplay?
}

/// 发不出去时给主人看的原因。uncertain = 可能已经发出 / 开出来了（超时、回执丢了），不能当没发过再发一次。
struct DispatchFailure: Error, Equatable {
    var why: String
    var uncertain = false
    /// 回执丢了但拿到了 operationId / requestId：同一请求再发时只重放那一次。
    var replay: DispatchReplay?
    /// 重放被 Orca 拒绝（回执过期 / 结果未知）：只能人工核实。
    var expired = false
}

/// 一次派活请求的完整身份：哪台机器、哪个机器人、发到哪、用哪个模型、说了什么。完全相同才算「原样再发」。
struct DispatchIdentity: Hashable {
    /// 目的地只认规范化身份：已知对话编号（含主对话与已有对话统一按编号比对）/ 未知编号主对话 / 新对话。展示用的标题不参与比对（对话改名不算换了目的地）。
    enum Target: Hashable {
        case homeUnknown, newChat, chat(id: String)
    }
    var host: String
    var bot: String
    var destination: Target
    var helper: DispatchHelper
    var text: String
}

/// 上一次写命令已调用、却没拿到确切结果的那条请求（只记一条）。见 QuickDispatchModel.send。
struct UnconfirmedDispatch: Equatable {
    var identity: DispatchIdentity
    /// 能原样重放的那次写命令；nil = 没拿到 id，只能拦住、请主人先核实。
    var replay: DispatchReplay?
    /// 重放被拒（过期 / 未知）：仍记着身份、仍拦住原样再发，只能人工核实。
    var expired: Bool
}

/// 从浮卡点「回复」打开快速派活时的预选目标。
struct QuickDispatchPreselect: Equatable {
    var host: HostRef
    var botName: String
    /// 要回复的对话编号；nil 表示发到主对话。
    var sessionId: String?
    /// 对话一览到达前、或这段对话不在最近 4 段里时显示的短标题。
    var fallbackTitle: String
    /// AI 刚才的回复内容（优先复用浮卡已拿到的全文，否则退回摘要/最后一句）；nil 表示不指定，按机器人已有预览回退。
    var replyQuote: String? = nil
}

/// 浮在最上层、不抢走当前 App 前台的小窗（像聚焦搜索那样）。
final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 快速派活：在任何 App 里按快捷键弹出的小窗。键位见 QuickDispatchModel.handle；Esc 关闭。
@MainActor
final class QuickDispatchController: NSObject, NSWindowDelegate {
    let model: QuickDispatchModel
    private var panel: QuickPanel?
    private var hostingView: NSHostingView<QuickDispatchView>?
    private var keyMonitor: Any?
    private let replies: ReplyCenter
    /// 关掉输入条后才失败、或开新对话的回执不对劲时，用通知告诉主人（标题、正文；不能悄悄丢）。
    var onLateNotice: ((String, String) -> Void)?
    /// 点「已发给…」打开那个对话。
    var onOpen: ((JumpTarget) -> Void)?

    /// 这次呼出时所在屏幕的可见区域和面板顶边（面板长高时顶边不动、整块不出屏）。
    private var visibleArea: NSRect?
    private var anchorTop: CGFloat = 0
    private var placing = false
    private var placeScheduled = false
    private var measuredSize: CGSize = .zero
    private var clickMonitor: Any?
    /// 本应用自己的点击（菜单栏图标、设置窗口等）：点在面板外也收起；点在面板里算主人动过面板。
    private var localClickMonitor: Any?

    init(replies: ReplyCenter, dispatcher: SharedDispatcher? = nil, defaults: UserDefaults = .standard) {
        self.replies = replies
        self.model = QuickDispatchModel(defaults: defaults, preferNewChat: true, dispatcher: dispatcher ?? SharedDispatcher())
        super.init()
        model.chatLoader = { [replies] in await replies.chatList(for: $0) }
        model.onAutoClose = { [weak self] in self?.close(reason: "发完自动收起") }
    }

    /// 测试里不出窗口也能模拟「派活小窗开着」（验收在背后进行，不弹窗）。
    var testShown = false
    var isShown: Bool { panel?.isVisible == true || testShown }
    /// 最近一次布局后输入框文字区与发送按钮在 inputBox 坐标系里的位置（供自动化检查验证永不重叠）。
    private(set) var inputTextFrame: CGRect = .zero
    private(set) var sendButtonFrame: CGRect = .zero
    /// 最近一次布局后「它刚才说」引用区的范围与正文滚动度量（供自动化检查验证高度与可滚动）。
    private(set) var quoteFrame: CGRect = .zero
    private(set) var quoteContentHeight: CGFloat = 0
    private(set) var quoteVisibleBodyHeight: CGFloat = 0
    var panelFrame: NSRect { panel?.frame ?? .zero }
    var visibleScreenFrame: NSRect? { visibleArea }
    var inputScrollView: QuickInputScrollView? { Self.findSubview(QuickInputScrollView.self, in: panel?.contentView) }

    /// 快速派活小窗开着时，后台新刷到的数据照常同步过来（面板关着也不耽误它）。
    func updateBots(_ bots: [BotStatus]) {
        guard isShown else { return }
        model.refreshBots(bots)
    }

    /// 再按快捷键时：面板在屏上且正拿着键盘焦点才收起，否则一律重新呼出（不会出现「按了没反应」）。
    static func hotKeyCloses(visible: Bool, isKey: Bool) -> Bool { visible && isKey }

    func toggle(bots: [BotStatus]) {
        if Self.hotKeyCloses(visible: isShown, isKey: panel?.isKeyWindow == true) {
            close(reason: "再按一次快捷键")
        } else {
            show(bots: bots)
        }
    }

    /// offscreen：只为截图在背后画出来——不上屏、不拿键盘焦点、不装监听（验收在背后进行，见 AGENTS.md）。
    func show(bots: [BotStatus], preselect: QuickDispatchPreselect? = nil, offscreen: Bool = false) {
        let p = panel ?? makePanel()
        panel = p
        if p.isVisible && !offscreen && preselect == nil {
            // 已经在屏上只是没拿着焦点：不清掉主人打了一半的话，只把焦点要回来。
            model.requestFocus()
        } else {
            model.load(bots, preselect: preselect)
            if !p.isVisible || offscreen {
                let mouse = NSEvent.mouseLocation
                let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
                if let v = screen?.visibleFrame {
                    visibleArea = v
                    anchorTop = QuickPanelPlacement.anchorTop(in: v)
                    model.listMaxHeight = QuickPanelPlacement.listMaxHeight(in: v)
                    model.quoteMaxBodyHeight = QuickPanelPlacement.quoteMaxBodyHeight(in: v)
                }
                place()
                schedulePlace()
            }
        }
        if offscreen { return }
        p.makeKeyAndOrderFront(nil)
        installMonitors()
        AppLog.info(preselect == nil ? "呼出快速派活" : "从浮卡呼出快速派活回复「\(preselect!.botName)」")
    }

    func close(reason: String = "按了 Esc") {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        keyMonitor = nil
        clickMonitor = nil
        localClickMonitor = nil
        guard panel?.isVisible == true else { return }
        panel?.orderOut(nil)
        AppLog.info("收起快速派活：\(reason)")
    }

    func submit(forceNew: Bool = false) {
        let gen = model.generation
        Task {
            _ = await model.send(forceNew: forceNew, using: replies)
            // 面板已经收起（或重开过）时，失败和回执警告都用系统通知告诉主人，不能被吞掉。
            if !isShown || model.generation != gen, let note = QuickDispatchModel.lateNotice(model.phase) {
                onLateNotice?(note.title, note.body)
            }
        }
    }

    /// 离屏布局收敛：让 SwiftUI / AppKit 布局与窗口定位稳定下来（供截图和离屏单测共用）。
    func settleOffscreenLayout() {
        guard let p = panel, let view = p.contentView else { return }
        for _ in 0..<4 {
            place()
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        place()
        view.layoutSubtreeIfNeeded()
    }

    /// 异步版离屏布局收敛：挂起而非同步阻塞主线程，避免并行单测互相挤占主线程。
    func settleOffscreenLayoutAsync() async {
        guard let p = panel, let view = p.contentView else { return }
        for _ in 0..<4 {
            place()
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        place()
        view.layoutSubtreeIfNeeded()
    }

    /// 截图用：按当前内容重新量好尺寸，把面板画成图片（不需要上屏）。
    func snapshot() -> NSBitmapImageRep? {
        guard let p = panel, let view = p.contentView else { return nil }
        settleOffscreenLayout()
        // 记下按真实屏幕算出来的位置（面板没上屏，数值由同一套定位算法给出）。
        AppLog.info("快速派活位置（未上屏）：\(p.frame)，屏幕可见区 \(visibleArea ?? .zero)")
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func findSubview<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let hit = view as? T { return hit }
        for sub in view.subviews {
            if let hit = findSubview(type, in: sub) { return hit }
        }
        return nil
    }

    /// 宿主视图的自动调窗选项（用于单测断言已关闭，防止布局循环）。
    var hostingSizingOptions: NSHostingSizingOptions? { hostingView?.sizingOptions }
    /// 宿主视图是否与窗口 contentView 解耦（外包容器，避免 NSHostingView.windowDidLayout 偷改窗口尺寸）。
    var isHostingDetachedFromWindowRoot: Bool {
        guard let p = panel, let host = hostingView else { return false }
        return p.contentView !== host && host.superview === p.contentView
    }

    /// 把窗口尺寸重算合并到下一轮主循环，避免在 AppKit 布局期间同步改窗口 frame。
    private func schedulePlace() {
        guard panel != nil, visibleArea != nil, !placeScheduled else { return }
        placeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.placeScheduled = false
            self.place()
        }
    }

    /// 按顶边定位，整块限制在屏幕可见区域内。
    private func place() {
        guard let p = panel, let v = visibleArea, let host = hostingView, !placing else { return }
        placing = true
        defer { placing = false }
        let fit = host.fittingSize
        let w = measuredSize.width > 0 ? measuredSize.width : (fit.width > 0 ? fit.width : 600)
        let h = measuredSize.height > 0 ? measuredSize.height : (fit.height > 0 ? fit.height : 160)
        let frame = QuickPanelPlacement.frame(size: NSSize(width: w, height: h), visible: v, top: anchorTop)
        if frame != p.frame { p.setFrame(frame, display: true) }
    }

    private func makePanel() -> QuickPanel {
        let p = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self
        let host = NSHostingView(rootView: QuickDispatchView(model: model,
                                                             submit: { [weak self] in self?.submit(forceNew: $0) },
                                                             open: { [weak self] in self?.open($0) },
                                                             onSizeChange: { [weak self] size in
                                                                 guard let self else { return }
                                                                 if abs(self.measuredSize.width - size.width) >= 0.5
                                                                    || abs(self.measuredSize.height - size.height) >= 0.5 {
                                                                     self.measuredSize = size
                                                                     self.schedulePlace()
                                                                 }
                                                             },
                                                             onInputFrames: { [weak self] textRect, buttonRect in
                                                                 guard let self else { return }
                                                                 if let textRect { self.inputTextFrame = textRect }
                                                                 if let buttonRect { self.sendButtonFrame = buttonRect }
                                                             },
                                                             onQuoteMetrics: { [weak self] frame, contentH, visibleH in
                                                                 guard let self else { return }
                                                                 if let frame { self.quoteFrame = frame }
                                                                 if let contentH { self.quoteContentHeight = contentH }
                                                                 if let visibleH { self.quoteVisibleBodyHeight = visibleH }
                                                             }))
        // 禁止 NSHostingView 在布局期间自动改窗口尺寸：关闭 sizingOptions 并用普通 NSView 包裹，
        // 彻底切断 NSHostingView.windowDidLayout 自动改窗路径，改由 schedulePlace() 在布局外统一按顶边定位。
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        hostingView = host
        p.contentView = container
        return p
    }

    func open(_ target: JumpTarget) {
        close(reason: "点开了发到的对话")
        onOpen?(target)
    }

    /// 按键交给模型判断；点到别的 App 的窗口就收起（失去键盘焦点本身不收起）。
    private func installMonitors() {
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.close(reason: "点了别处") }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                guard let self, let p = self.panel else { return e }
                if Self.clickClosesPanel(clickWindow: e.window, panel: p) { self.close(reason: "点了别处") } else { self.model.noteActivity() }
                return e
            }
        }
        installKeys()
    }

    /// 本应用里的点击：不在面板上（菜单栏图标、设置窗口、主面板）就收起。
    static func clickClosesPanel(clickWindow: NSWindow?, panel: NSWindow) -> Bool { clickWindow !== panel }

    /// 键位交给模型判断（见 QuickDispatchModel.handle）。正在用输入法拼字时不拦（让输入法自己处理）。
    private func installKeys() {
        if keyMonitor != nil { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let p = self.panel, e.window === p else { return e }
            self.model.noteActivity()
            if (p.firstResponder as? NSTextView)?.hasMarkedText() == true { return e }
            guard let key = Self.quickKey(e) else { return e }
            switch self.model.handle(key) {
            case .passThrough: return e
            case .handled: return nil
            case .close: self.close(reason: "按了 Esc"); return nil
            case .submit(let forceNew): self.submit(forceNew: forceNew); return nil
            }
        }
    }

    /// ⌥1~⌥9 的按键码（按键码与键盘布局无关，⌥ 打出的特殊字符不影响）。
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    static func quickKey(_ e: NSEvent) -> QuickKey? {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch e.keyCode {
        case 48 where f.isSubset(of: [.shift]): return .tab(back: f.contains(.shift))
        case 53: return .escape
        case 36, 76:
            if f == [.command] { return .commandEnter }
            return f.isEmpty ? .enter : nil
        case 123 where f.isEmpty: return .left
        case 124 where f.isEmpty: return .right
        case 125 where f.isEmpty: return .down
        case 126 where f.isEmpty: return .up
        default:
            if f == [.option], let n = digitKeys[e.keyCode] { return .option(n) }
            return nil
        }
    }
}

/// 快速派活小窗摆在哪：顶边固定在屏幕偏上处，长高时往下长；整块限制在屏幕可见区域内（多屏、小屏都一样）。
enum QuickPanelPlacement {
    static func anchorTop(in visible: NSRect) -> CGFloat { visible.maxY - visible.height * 0.15 }

    /// 展开列表最多多高：顶边以下的可用高度减去面板其余部分（标题、选择行、输入框、提示约 240），至少 120。
    static func listMaxHeight(in visible: NSRect) -> CGFloat { max(120, visible.height * 0.85 - 240) }

    /// 引用区正文默认最多展示约 6～8 行高度（约 150pt），小屏按屏幕高度适当收敛，更长在区内滚动。
    static func quoteMaxBodyHeight(in visible: NSRect) -> CGFloat {
        min(150, max(90, floor(visible.height * 0.25)))
    }

    static func frame(size: NSSize, visible: NSRect, top: CGFloat) -> NSRect {
        let w = min(size.width, visible.width), h = min(size.height, visible.height)
        let y = max(min(top, visible.maxY) - h, visible.minY)
        let x = min(max(visible.midX - w / 2, visible.minX), visible.maxX - w)
        return NSRect(x: x, y: y, width: w, height: h)
    }
}
