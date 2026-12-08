import SwiftUI
import AppKit
import OrcaMonitorCore

/// 浮卡定位与鼠标安全走廊（纯几何计算，方便单元测试）。
enum PreviewPlacement {
    static let width: CGFloat = 380
    static let gap: CGFloat = 8
    static let margin: CGFloat = 8

    static func maxHeight(in visible: NSRect) -> CGFloat {
        min(640, max(240, visible.height - margin * 3))
    }

    /// 滚动正文区域的最大高度（减去抬头与底栏约 132pt）。
    static func maxBodyHeight(in visible: NSRect) -> CGFloat {
        max(120, maxHeight(in: visible) - 132)
    }

    /// 优先贴在面板左侧；放不下再放右侧；两侧都放不下则放下方；整体始终限制在屏幕可见区域内。
    static func frame(size: NSSize, card: NSRect, panel: NSRect, visible: NSRect) -> NSRect {
        let w = min(max(size.width, 1), max(1, visible.width - margin * 2))
        let h = min(max(size.height, 1), maxHeight(in: visible))
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - margin - h)
        let alignedY = clamp(card.maxY + 6 - h, minY, maxY)

        let leftX = panel.minX - gap - w
        if leftX >= visible.minX + margin {
            return NSRect(x: leftX, y: alignedY, width: w, height: h)
        }
        let rightX = panel.maxX + gap
        if rightX + w <= visible.maxX - margin {
            return NSRect(x: rightX, y: alignedY, width: w, height: h)
        }
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - margin - w)
        let belowX = clamp(panel.midX - w / 2, minX, maxX)
        let belowY = clamp(panel.minY - gap - h, minY, maxY)
        return NSRect(x: belowX, y: belowY, width: w, height: h)
    }

    /// 鼠标是否在卡片、浮卡、或两者之间的过桥区域内（避免移向浮卡途中闪退）。
    static func isPointerSafe(_ point: NSPoint, card: NSRect, preview: NSRect) -> Bool {
        let pad: CGFloat = 4
        if card.insetBy(dx: -pad, dy: -pad).contains(point) { return true }
        if preview.insetBy(dx: -pad, dy: -pad).contains(point) { return true }
        let bridgeYMin = min(card.minY, preview.minY) - pad
        let bridgeYMax = max(card.maxY, preview.maxY) + pad
        if preview.maxX <= card.minX + pad {
            let bridge = NSRect(x: preview.maxX - pad, y: bridgeYMin,
                                width: (card.minX + pad) - (preview.maxX - pad),
                                height: bridgeYMax - bridgeYMin)
            return bridge.contains(point)
        }
        if preview.minX >= card.maxX - pad {
            let bridge = NSRect(x: card.maxX - pad, y: bridgeYMin,
                                width: (preview.minX + pad) - (card.maxX - pad),
                                height: bridgeYMax - bridgeYMin)
            return bridge.contains(point)
        }
        let bridgeXMin = min(card.minX, preview.minX) - pad
        let bridgeXMax = max(card.maxX, preview.maxX) + pad
        let bridge = NSRect(x: bridgeXMin, y: bridgeYMin,
                            width: bridgeXMax - bridgeXMin, height: bridgeYMax - bridgeYMin)
        return bridge.contains(point)
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        min(max(v, lo), hi)
    }
}

/// 浮卡展示状态模型。
@MainActor
final class AttentionPreviewModel: ObservableObject {
    enum Content: Equatable {
        case loading(fallback: String?)
        case loaded(String)
        case failed(fallback: String?, reason: String)
    }

    @Published var attention: PanelModel.Attention?
    @Published var content: Content = .loading(fallback: nil)
    @Published var maxBodyHeight: CGFloat = 420
}

/// 管理悬停浮卡的显隐延迟、过桥不闪退、面板关闭收起、以及按需读取全文。
@MainActor
final class AttentionPreviewController: NSObject, NSWindowDelegate {
    let model = AttentionPreviewModel()
    let reader: FullMessageReader

    var showDelay: TimeInterval = 0.4
    var closeDelay: TimeInterval = 0.25
    /// 供单元测试替换窗口上屏动作（测试不弹窗，在背后验状态机）。
    var offscreenOnly = false

    var onMarkRead: ((PanelModel.Attention) -> Void)?
    /// 点浮卡「回复」回调：带上卡片与浮卡当前已拿到的回复正文（全文优先，否则摘要），不新增读取。
    var onReply: ((PanelModel.Attention, String?) -> Void)?

    private(set) var isShown = false
    private(set) var shownCardId: String?
    private(set) var hoveredCardId: String?
    private(set) var hoveringPreview = false
    private(set) var panelVisible = false

    private var panel: AttentionPreviewPanel?
    private var hostingView: FirstMouseHostingView<AttentionPreviewView>?
    private weak var anchorWindow: NSWindow?
    private var cardScreenRect: NSRect = .zero
    private var visibleScreen: NSRect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    private var placing = false
    private var placeScheduled = false
    private var measuredHeight: CGFloat = 0

    private var showTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var localMoveMonitor: Any?
    private var globalMoveMonitor: Any?

    init(reader: FullMessageReader = FullMessageReader()) {
        self.reader = reader
        super.init()
    }

    /// 主面板显隐变化：主面板关掉时立刻收起浮卡、取消一切延迟与在途读取。
    func setPanelVisible(_ visible: Bool) {
        panelVisible = visible
        if !visible { hideImmediately() }
    }

    /// 面板卡片列表更新：若当前展示/等待中的卡片已消失，立刻收起；若内容变了（新未读 marker），原地更新。
    func syncAttentionList(_ items: [PanelModel.Attention]) {
        if let shown = shownCardId {
            guard let updated = items.first(where: { $0.id == shown }) else {
                hideImmediately()
                return
            }
            if model.attention != updated {
                model.attention = updated
                loadContent(for: updated)
            }
        } else if let pending = hoveredCardId, !items.contains(where: { $0.id == pending }) {
            hoveredCardId = nil
            showTask?.cancel()
            showTask = nil
        }
    }

    /// 卡片鼠标进入或移出。
    func cardHover(_ attention: PanelModel.Attention, hovering: Bool, cardRect: NSRect, window: NSWindow?) {
        if hovering {
            guard panelVisible else { return }
            hoveredCardId = attention.id
            closeTask?.cancel()
            closeTask = nil

            if isShown {
                if shownCardId == attention.id {
                    cardScreenRect = cardRect
                    anchorWindow = window
                    place()
                    return
                }
                // 浮卡已开着时切到另一张卡：直接切换，不用再等 0.4 秒。
                showNow(attention, cardRect: cardRect, window: window, offscreen: offscreenOnly)
                return
            }

            showTask?.cancel()
            let delay = showDelay
            showTask = Task { [weak self] in
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard !Task.isCancelled, let self, self.panelVisible, self.hoveredCardId == attention.id else { return }
                self.showNow(attention, cardRect: cardRect, window: window, offscreen: self.offscreenOnly)
            }
        } else {
            if hoveredCardId == attention.id {
                hoveredCardId = nil
                showTask?.cancel()
                showTask = nil
            }
            if isShown && !hoveringPreview {
                scheduleClose()
            }
        }
    }

    /// 浮卡自身的鼠标进入或移出。
    func previewHover(_ hovering: Bool) {
        hoveringPreview = hovering
        if hovering {
            closeTask?.cancel()
            closeTask = nil
        } else if hoveredCardId == nil && isShown {
            scheduleClose()
        }
    }

    /// 立刻显示某张卡的浮卡（悬停定时到点、或 `--debug-hover-card` 调试截图调用）。
    func showNow(_ attention: PanelModel.Attention, cardRect: NSRect, window: NSWindow?, offscreen: Bool = false) {
        showTask?.cancel()
        showTask = nil
        closeTask?.cancel()
        closeTask = nil

        cardScreenRect = cardRect
        anchorWindow = window
        let screen = window?.screen ?? NSScreen.screens.first { $0.frame.intersects(cardRect) } ?? NSScreen.main
        if let v = screen?.visibleFrame { visibleScreen = v }
        model.maxBodyHeight = PreviewPlacement.maxBodyHeight(in: visibleScreen)
        model.attention = attention
        shownCardId = attention.id
        isShown = true

        let p = panel ?? makePanel()
        panel = p
        loadContent(for: attention)
        place()
        schedulePlace()

        if offscreen { return }
        if let anchor = window {
            p.level = NSWindow.Level(rawValue: max(NSWindow.Level.floating.rawValue, anchor.level.rawValue))
            if p.parent !== anchor {
                p.parent?.removeChildWindow(p)
                anchor.addChildWindow(p, ordered: .above)
            }
        } else {
            p.level = .floating
        }
        p.orderFront(nil)
        installMoveMonitors()
    }

    /// 立刻关闭浮卡并清理所有定时器和监听。
    func hideImmediately() {
        showTask?.cancel(); showTask = nil
        closeTask?.cancel(); closeTask = nil
        loadTask?.cancel(); loadTask = nil
        removeMoveMonitors()
        hoveredCardId = nil
        hoveringPreview = false
        shownCardId = nil
        isShown = false
        placeScheduled = false
        measuredHeight = 0
        if let p = panel {
            p.parent?.removeChildWindow(p)
            if p.isVisible { p.orderOut(nil) }
        }
        model.attention = nil
    }

    /// 调试截图用：在背后把浮卡按当前内容画成图片（不上屏）。
    func snapshot() -> NSBitmapImageRep? {
        guard let p = panel, let view = p.contentView else { return nil }
        for _ in 0..<4 {
            place()
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        place()
        view.layoutSubtreeIfNeeded()
        AppLog.info("悬停浮卡位置（未上屏）：\(p.frame)，屏幕可见区 \(visibleScreen)")
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// 当前浮卡计算出的窗口尺寸与位置（用于单测或合成截图）。
    var previewFrame: NSRect { panel?.frame ?? .zero }
    /// 宿主视图的自动调窗选项（用于单测断言已关闭，防止布局循环）。
    var hostingSizingOptions: NSHostingSizingOptions? { hostingView?.sizingOptions }
    /// 宿主视图是否与窗口 contentView 解耦（外包容器，避免 NSHostingView.windowDidLayout 偷改窗口尺寸）。
    var isHostingDetachedFromWindowRoot: Bool {
        guard let p = panel, let host = hostingView else { return false }
        return p.contentView !== host && host.superview === p.contentView
    }

    /// 加载是否已完成（调试截图等加载完再拍）。
    var isLoaded: Bool {
        if case .loading = model.content { return false }
        return model.attention != nil
    }

    // MARK: - 内容读取

    private func loadContent(for attention: PanelModel.Attention) {
        loadTask?.cancel()
        loadTask = nil

        if attention.kind == .needsYou {
            let full = attention.item?.fullText ?? attention.summary ?? ""
            model.content = .loaded(full)
            schedulePlace()
            return
        }

        guard let sid = attention.unreadSessionId, !sid.isEmpty,
              let marker = attention.unreadMarkers.first, !marker.isEmpty else {
            model.content = .loaded(attention.summary ?? "")
            schedulePlace()
            return
        }

        let targetId = attention.id
        let fallback = attention.summary
        let host = attention.host
        let reader = self.reader

        model.content = .loading(fallback: fallback)
        loadTask = Task { [weak self] in
            if let hit = await reader.cached(host: host, marker: marker) {
                guard !Task.isCancelled, let self, self.shownCardId == targetId else { return }
                self.model.content = .loaded(hit)
                self.schedulePlace()
                return
            }
            do {
                let full = try await reader.readLastReply(sessionId: sid, marker: marker, host: host)
                guard !Task.isCancelled, let self, self.shownCardId == targetId else { return }
                self.model.content = .loaded(full)
                self.schedulePlace()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.shownCardId == targetId else { return }
                let reason = Self.friendlyError(error)
                AppLog.info("悬停浮卡读取全文失败（\(attention.botName)）：\(error)")
                self.model.content = .failed(fallback: fallback, reason: reason)
                self.schedulePlace()
            }
        }
    }

    static func friendlyError(_ error: Error) -> String {
        let desc = "\(error)"
        if desc.contains("超时") || desc.contains("没有回应") { return "读取全文失败（连接超时），以下为摘要" }
        return "读取全文失败，以下为摘要"
    }

    // MARK: - 内部窗口与监听

    private func makePanel() -> AttentionPreviewPanel {
        let p = AttentionPreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: PreviewPlacement.width, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self

        let view = AttentionPreviewView(
            model: model,
            onMarkRead: { [weak self] in self?.handleMarkRead() },
            onReply: { [weak self] in self?.handleReply() },
            onContentHeightChange: { [weak self] h in
                guard let self else { return }
                if abs(self.measuredHeight - h) >= 0.5 {
                    self.measuredHeight = h
                    self.schedulePlace()
                }
            }
        )
        let host = FirstMouseHostingView(rootView: view)
        // 禁止 NSHostingView 在 AppKit DisplayCycle 布局期间自动改窗口尺寸：
        // 1) 关闭 sizingOptions；2) 用普通 NSView 容器包一层（不直接挂作 p.contentView），
        // 彻底切断 SwiftUI NSHostingView.windowDidLayout -> updateAnimatedWindowSize 自动改窗路径。
        host.sizingOptions = []
        host.onHoverChanged = { [weak self] inside in self?.previewHover(inside) }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: PreviewPlacement.width, height: 220))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        hostingView = host
        p.contentView = container
        return p
    }

    private func handleMarkRead() {
        guard let item = model.attention else { return }
        hideImmediately()
        onMarkRead?(item)
    }

    /// 当前浮卡已展示的正文（优先完整回复，加载中或失败时退回摘要），供「回复」直接传给快速派活。
    func currentReplyText() -> String? {
        let raw: String? = switch model.content {
        case .loaded(let full): full
        case .loading(let fallback): fallback
        case .failed(let fallback, _): fallback
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// 触发当前浮卡的「回复」动作（界面点击与调试截图共用同一路径）。
    func triggerReply() {
        handleReply()
    }

    private func handleReply() {
        guard let item = model.attention else { return }
        let replyText = currentReplyText()
        hideImmediately()
        onReply?(item, replyText)
    }

    private func scheduleClose() {
        closeTask?.cancel()
        let delay = closeDelay
        closeTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            guard self.hoveredCardId == nil && !self.hoveringPreview else { return }
            self.hideImmediately()
        }
    }

    /// 把窗口尺寸重算合并到下一轮主循环，避免在 AppKit 布局/约束更新期间同步改窗口 frame。
    private func schedulePlace() {
        guard isShown, !placeScheduled else { return }
        placeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.placeScheduled = false
            self.place()
        }
    }

    private func place() {
        guard isShown, model.attention != nil, let p = panel, let host = hostingView, !placing else { return }
        placing = true
        defer { placing = false }
        let rawH = measuredHeight > 0 ? measuredHeight : host.fittingSize.height
        let size = NSSize(width: PreviewPlacement.width, height: max(ceil(rawH), 120))
        let panelRect = anchorWindow?.frame ?? cardScreenRect
        let frame = PreviewPlacement.frame(size: size, card: cardScreenRect, panel: panelRect, visible: visibleScreen)
        if frame != p.frame { p.setFrame(frame, display: true) }
    }

    /// 仅在浮卡显示期间监听鼠标移动：补漏 SwiftUI 偶尔漏掉的移出事件，并用过桥走廊防闪退。
    private func installMoveMonitors() {
        if localMoveMonitor == nil {
            localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] e in
                self?.checkPointerPosition()
                return e
            }
        }
        if globalMoveMonitor == nil {
            globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                Task { @MainActor in self?.checkPointerPosition() }
            }
        }
    }

    private func removeMoveMonitors() {
        if let localMoveMonitor { NSEvent.removeMonitor(localMoveMonitor) }
        if let globalMoveMonitor { NSEvent.removeMonitor(globalMoveMonitor) }
        localMoveMonitor = nil
        globalMoveMonitor = nil
    }

    private func checkPointerPosition() {
        guard isShown, let p = panel else { return }
        let mouse = NSEvent.mouseLocation
        if PreviewPlacement.isPointerSafe(mouse, card: cardScreenRect, preview: p.frame) {
            closeTask?.cancel()
            closeTask = nil
        } else if closeTask == nil {
            if hoveredCardId == shownCardId { hoveredCardId = nil }
            hoveringPreview = false
            scheduleClose()
        }
    }
}
