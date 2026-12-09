import AppKit
import SwiftUI
import OrcaMonitorCore

/// 拖拽离开未松手时，把岛恢复回拖拽前的状态。
struct IslandDropRestore {
    var wasShown: Bool
    var wasExpanded: Bool
    var wasHome: Bool
    var wasTab: NotchIsland.Tab
}

/// 岛上拖放、截屏、Quick Look 相关的运行态（集中收纳，不把 `NotchIslandController` 撑大）。
@MainActor
final class IslandDropRuntime {
    let quickLook = IslandQuickLook()
    var attachmentStore = DropAttachmentStore()
    var screenCapturer: any ScreenCapturing = SystemScreenCapturer()
    var customFilePicker: (() -> [URL])?
    var handoffGrace: TimeInterval = 0.12
    var exitGrace: TimeInterval = 0.06
    var container: IslandDropContainerView?
    var exitTask: Task<Void, Never>?
    var restore: IslandDropRestore?
    /// 拖拽展开重画次数（用于单测验证同一份拖拽连续进入 / 更新不会反复重画）。
    var dropRenderCount = 0
}

/// 刘海动态岛的拖放接收、⌃⇧A 截屏、选取本机文件、附件增删与 Quick Look 预览控制。
extension NotchIslandController {
    var quickLook: IslandQuickLook { drop.quickLook }
    var attachmentStore: DropAttachmentStore {
        get { drop.attachmentStore }
        set { drop.attachmentStore = newValue }
    }
    var screenCapturer: any ScreenCapturing {
        get { drop.screenCapturer }
        set { drop.screenCapturer = newValue }
    }
    var customFilePicker: (() -> [URL])? {
        get { drop.customFilePicker }
        set { drop.customFilePicker = newValue }
    }
    var dropContainer: IslandDropContainerView? { drop.container }
    var dropHandoffGrace: TimeInterval {
        get { drop.handoffGrace }
        set { drop.handoffGrace = newValue }
    }
    var dropExitGrace: TimeInterval {
        get { drop.exitGrace }
        set { drop.exitGrace = newValue }
    }
    var dropRenderCount: Int { drop.dropRenderCount }

    var isDropActive: Bool { ui.dropPreview != nil }
    var isHeldByDropOrMedia: Bool {
        isDropActive || quickLook.isOpen || dispatchState.isCapturing || dispatchState.isPickingFiles
    }

    func dropTargetSize(measuredHeight: CGFloat) -> CGSize? {
        guard isDropActive else { return nil }
        let h = measuredHeight > 0 ? measuredHeight : IslandGeometry.wingsHeight(ui.screen) + 126
        return CGSize(width: IslandGeometry.dropZoneWidth, height: ceil(h))
    }

    /// 只有刘海屏、未锁屏 / 睡眠时才允许拖放入口；外接屏 / 无刘海屏一律不注册拖放。
    var isDropAllowed: Bool { ui.screen.isNotch && !paused }

    func setUpDropHooks() {
        drop.quickLook.onOpenChanged = { [weak self] open in
            if !open { self?.scheduleCollapseIfFree() }
        }
    }

    func teardownDrop() {
        drop.exitTask?.cancel(); drop.exitTask = nil
        ui.dropPreview = nil; drop.restore = nil
        drop.quickLook.teardown()
        drop.container = nil
    }

    func makeDropContainer(hosting host: NSView) -> IslandDropContainerView {
        let container = IslandDropContainerView(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        container.onDragEntered = { [weak self] pb in self?.dragEntered(pasteboard: pb, fromHotZone: false) ?? false }
        container.onDragUpdated = { [weak self] pb in self?.dragUpdated(pasteboard: pb) ?? false }
        container.onDragExited = { [weak self] in self?.dragExited(fromHotZone: false) }
        container.onDragEnded = { [weak self] in self?.dragEnded() }
        container.onPerformDrop = { [weak self] pb in self?.performDrop(pasteboard: pb) ?? false }
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        drop.container = container
        return container
    }

    func wireHotZoneDrop(_ hz: NotchIslandHotZone) {
        guard hz.onDragEntered == nil else { return }
        hz.onDragEntered = { [weak self] pb in self?.dragEntered(pasteboard: pb, fromHotZone: true) ?? false }
        hz.onDragUpdated = { [weak self] pb in self?.dragUpdated(pasteboard: pb) ?? false }
        hz.onDragExited = { [weak self] in self?.dragExited(fromHotZone: true) }
        hz.onDragEnded = { [weak self] in self?.dragEnded() }
        hz.onPerformDrop = { [weak self] pb in self?.performDrop(pasteboard: pb) ?? false }
    }

    /// 根据屏幕与锁屏态同步岛窗口与热区的拖放注册。
    func syncDropRegistration() {
        let on = isDropAllowed
        drop.container?.setDropEnabled(on)
        dispatchState.hotZone.setDropEnabled(on)
    }

    // MARK: - 拖放接收区

    /// 拖拽进入热区或岛体：只在刘海屏且剪贴板内容受支持时展开 376pt 单一大接收区。
    /// 接收区已展开且预览内容没变时，只取消收回计时并继续接受，不重画、不重新定位。
    @discardableResult
    func dragEntered(pasteboard: NSPasteboard, fromHotZone: Bool) -> Bool {
        guard isDropAllowed, let preview = IslandDropPasteboard.preview(from: pasteboard) else { return false }
        drop.exitTask?.cancel(); drop.exitTask = nil
        cancelHoverTasksForDrop()
        if ui.dropPreview == preview && isShown {
            return true
        }
        if ui.dropPreview == nil {
            drop.restore = IslandDropRestore(wasShown: isShown, wasExpanded: ui.expanded,
                                             wasHome: ui.home, wasTab: ui.activeTab)
            if quickModel.bots.isEmpty {
                quickModel.load(actions.bots())
            }
        }
        if ui.dropPreview != preview {
            ui.dropPreview = preview
        }
        drop.dropRenderCount += 1
        render(duration: 0.18)
        schedulePlace()
        return true
    }

    /// 拖拽悬停移动期间（`draggingUpdated`）：接收区已展开时只取消收回计时并返回接受，不读剪贴板、不重画、不重新定位。
    @discardableResult
    func dragUpdated(pasteboard: NSPasteboard) -> Bool {
        guard isDropAllowed else { return false }
        if ui.dropPreview != nil && isShown {
            drop.exitTask?.cancel(); drop.exitTask = nil
            return true
        }
        return dragEntered(pasteboard: pasteboard, fromHotZone: false)
    }

    /// 拖拽移出热区或岛体：短延迟防热区 → 岛体交接闪烁，之后未再进入则收回原状。
    func dragExited(fromHotZone: Bool) {
        guard ui.dropPreview != nil else { return }
        drop.exitTask?.cancel()
        let grace = fromHotZone ? drop.handoffGrace : drop.exitGrace
        if grace <= 0 {
            cancelDropZone()
            return
        }
        drop.exitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            guard !Task.isCancelled, let self, self.ui.dropPreview != nil else { return }
            self.drop.exitTask = nil
            self.cancelDropZone()
        }
    }

    /// 拖拽被系统取消或落在别处：立即收回接收区。
    func dragEnded() {
        guard ui.dropPreview != nil else { return }
        drop.exitTask?.cancel(); drop.exitTask = nil
        cancelDropZone()
    }

    /// 拖走没松手：按进入前的状态复原（原来隐藏就隐藏并恢复热区；原来收起就收起；原来展开就留在展开）。
    func cancelDropZone() {
        drop.exitTask?.cancel(); drop.exitTask = nil
        guard ui.dropPreview != nil else { return }
        let restore = drop.restore
        drop.restore = nil
        ui.dropPreview = nil
        if let restore {
            if !restore.wasExpanded && ui.expanded { setExpanded(false) }
            if !restore.wasShown && ui.mode == .hidden && !ui.home {
                render(duration: 0.16)
                return
            }
        }
        render(duration: 0.16)
        schedulePlace()
    }

    /// 松手落盘 / 解析并丝滑切入派活卡（保留当前选中的机器人与对话）。
    @discardableResult
    func performDrop(pasteboard: NSPasteboard) -> Bool {
        drop.exitTask?.cancel(); drop.exitTask = nil
        guard isDropAllowed else {
            cancelDropZone()
            return false
        }
        do {
            guard let payload = try IslandDropPasteboard.materialize(from: pasteboard, store: attachmentStore) else {
                cancelDropZone()
                return false
            }
            ui.dropPreview = nil
            drop.restore = nil
            dispatchState.dropError = nil
            applyDropPayload(payload)
            summonDispatchAfterDropOrCapture(takeKeyboard: true)
            return true
        } catch {
            ui.dropPreview = nil
            drop.restore = nil
            dispatchState.dropError = "附件保存失败：\(error.localizedDescription)"
            AppLog.info("刘海拖放保存失败：\(error.localizedDescription)")
            summonDispatchAfterDropOrCapture(takeKeyboard: true)
            return false
        }
    }

    private func applyDropPayload(_ payload: IslandDropPayload) {
        switch payload {
        case .attachments(let items):
            addAttachments(items)
        case .text(let dropped):
            quickModel.text = DropMessageFormatter.appendQuotedText(dropped, to: quickModel.text)
            dispatchEdited()
        }
    }

    /// 拖放松手或截屏完成后切到派活卡，保留当前选中的机器人和对话（不因无草稿而重置）。
    func summonDispatchAfterDropOrCapture(takeKeyboard: Bool) {
        guard !paused else { return }
        if quickModel.bots.isEmpty {
            quickModel.load(actions.bots())
        }
        let hadBot = quickModel.current != nil
        if ui.mode == .hidden {
            if !ui.home { ui.home = true; actions.homeOpenChanged(true) }
        } else if ui.home {
            ui.home = false; actions.homeOpenChanged(false)
        }
        if !ui.expanded { setExpanded(true) }
        if ui.activeTab != .dispatch {
            if takeKeyboard { ui.keyboardSummoned = true }
            selectTabPreservingDispatch()
        }
        if !hadBot {
            loadDispatch()
        } else {
            refreshDispatchBots(actions.bots())
        }
        render(duration: 0.22)
        if takeKeyboard {
            ui.keyboardSummoned = true
            focusDispatchInput()
        }
        schedulePlace()
    }

    private func selectTabPreservingDispatch() {
        ui.expandedBusyId = nil
        ui.expandedRecentId = nil
        if ui.reduceMotion {
            ui.activeTab = .dispatch
        } else {
            withAnimation(.easeInOut(duration: 0.12)) { ui.activeTab = .dispatch }
        }
    }

    // MARK: - 附件增删、换本机机器人、Quick Look

    func addAttachments(_ items: [DispatchAttachment]) {
        guard !items.isEmpty else { return }
        var seen = Set(dispatchState.attachments.map(\.path))
        for item in items where !seen.contains(item.path) {
            dispatchState.attachments.append(item)
            seen.insert(item.path)
        }
        dispatchState.dropError = nil
        dispatchEdited()
        schedulePlace()
    }

    func removeAttachment(_ item: DispatchAttachment) {
        dispatchState.attachments.removeAll { $0.path == item.path }
        dispatchState.dropError = nil
        dispatchEdited()
        schedulePlace()
        scheduleCollapseIfFree()
    }

    /// 选中 VPS 机器人且有附件时，点「换本机机器人」：优先直切到第一个本机机器人，没有则弹开机器人下拉。
    func switchToLocalBot() {
        if let idx = quickModel.bots.firstIndex(where: { !$0.host.isRemote }) {
            quickModel.select(idx)
            dispatchState.missingBotName = nil
            dispatchEdited()
            schedulePlace()
        } else {
            quickModel.toggleMenu(.bot)
            schedulePlace()
        }
    }

    func previewAttachment(at index: Int) {
        let urls = dispatchState.attachments.map(\.url)
        guard urls.indices.contains(index) else { return }
        _ = quickLook.preview(urls: urls, startIndex: index)
    }

    /// 主人主动切换了机器人：如果新选中的机器人在最新列表里，清掉「原机器人消失」提示。
    func dispatchSelectionChanged() {
        guard let cur = quickModel.current else { return }
        let latest = actions.bots()
        if latest.isEmpty || latest.contains(where: { $0.id == cur.id }) {
            dispatchState.missingBotName = nil
        }
    }

    // MARK: - ⌃⇧A 框选截屏 & 选取本机文件

    /// 触发框选截屏（全局快捷键 ⌃⇧A / 输入框截屏图标 / 附件条「+」）：
    /// 取消（无文件）= 什么都不做；成功 = 落盘到本应用 `dropped/` 并展开派活卡带着这张图。
    func triggerScreenCapture() {
        guard !paused, !dispatchState.isCapturing else { return }
        dispatchState.isCapturing = true
        let wasShown = isShown
        let wasExpanded = ui.expanded
        let hidForCapture = !quiet && wasShown
        if hidForCapture { panel?.orderOut(nil) }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.dispatchState.isCapturing = false }
            let targetURL: URL
            do {
                targetURL = try self.attachmentStore.makeScreenshotURL()
            } catch {
                if hidForCapture && self.isShown { self.panel?.orderFrontRegardless() }
                self.dispatchState.dropError = error.localizedDescription
                self.summonDispatchAfterDropOrCapture(takeKeyboard: true)
                return
            }

            do {
                let captured = try await self.screenCapturer.capture(to: targetURL)
                guard let fileURL = captured else {
                    if hidForCapture && self.isShown {
                        self.panel?.orderFrontRegardless()
                        if wasExpanded { self.scheduleCollapseIfFree() }
                    }
                    return
                }
                guard let att = self.attachmentStore.attachmentForCapturedFile(fileURL) else {
                    if hidForCapture && self.isShown { self.panel?.orderFrontRegardless() }
                    return
                }
                if hidForCapture && self.isShown { self.panel?.orderFrontRegardless() }
                self.addAttachments([att])
                self.summonDispatchAfterDropOrCapture(takeKeyboard: true)
            } catch {
                if hidForCapture && self.isShown { self.panel?.orderFrontRegardless() }
                self.dispatchState.dropError = error.localizedDescription
                AppLog.info("截屏失败：\(error.localizedDescription)")
                self.summonDispatchAfterDropOrCapture(takeKeyboard: true)
            }
        }
    }

    /// 附件条「+」→「选取本机文件…」：直接引用访达原路径，绝不复制。
    func pickAttachmentFiles() {
        guard !paused, !dispatchState.isPickingFiles else { return }
        dispatchState.isPickingFiles = true
        if let custom = customFilePicker {
            let urls = custom()
            dispatchState.isPickingFiles = false
            let items = urls.compactMap { DispatchAttachment.fromExistingFile($0) }
            if !items.isEmpty { addAttachments(items) }
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = true
        openPanel.prompt = "添加到派活"
        openPanel.begin { [weak self] resp in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dispatchState.isPickingFiles = false
                if resp == .OK {
                    let items = openPanel.urls.compactMap { DispatchAttachment.fromExistingFile($0) }
                    if !items.isEmpty { self.addAttachments(items) }
                }
                self.scheduleCollapseIfFree()
            }
        }
    }
}

/// 视图里附件与截屏按钮的回调。
extension IslandViewActions {
    func removeAttachment(_ item: DispatchAttachment) { c?.removeAttachment(item) }
    func previewAttachment(at index: Int) { c?.previewAttachment(at: index) }
    func switchToLocalBot() { c?.switchToLocalBot() }
    func triggerScreenCapture() { c?.triggerScreenCapture() }
    func pickAttachmentFiles() { c?.pickAttachmentFiles() }
    func dispatchSelectionChanged() { c?.dispatchSelectionChanged() }
}
