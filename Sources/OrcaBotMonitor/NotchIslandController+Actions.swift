import SwiftUI
import AppKit
import OrcaMonitorCore

/// 岛上的翻页与回答：拍板走面板同一个回答标识（`ReplyCenter.answer`，倒数 3 秒可撤销），未读复用浮卡的按需读全文。
extension NotchIslandController {
    /// 岛窗口此刻在屏幕上是否可见（被全屏应用遮住或不在当前空间时为 false；离屏 / 透明自检走 isShown，单测可注入覆盖）。
    var isPanelVisibleOnScreen: Bool {
        if let override = visibilityOverride { return override }
        guard let p = panel else { return false }
        if quiet { return isShown }
        return isShown && p.isVisible && p.isOnActiveSpace && p.occlusionState.contains(.visible)
    }

    /// 岛此刻是不是正展开并停在「在忙」页、在屏幕上可见且有在忙项（且未锁屏 / 睡眠、窗口活着）。
    var isWatchingBusy: Bool {
        panel != nil && !paused && isPanelVisibleOnScreen && ui.expanded && !ui.home
            && ui.activeTab == .busy && !model.state.busy.isEmpty
    }

    /// 窗口被全屏应用遮住或重新露出时同步观看状态（不动草稿、展开态与发送对象）。
    @objc func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let p = panel, notification.object as? NSWindow === p else { return }
        syncWatchingBusy()
    }

    /// 单测注入窗口可见性（如模拟切到全屏应用遮住岛，再切回桌面）。
    func setVisibilityOverride(_ visible: Bool?) {
        visibilityOverride = visible
        syncWatchingBusy()
    }

    /// 同步「正在看在忙页」状态到外部（仅在真变时通知，防重入，且不触发非悬停自动收起）。
    func syncWatchingBusy() {
        let next = isWatchingBusy
        guard next != reportedWatchingBusy else { return }
        reportedWatchingBusy = next
        let prev = suppressCollapseOnStateChange
        suppressCollapseOnStateChange = true
        actions.watchingBusyChanged(next)
        suppressCollapseOnStateChange = prev
    }

    /// 分别解析拍板与未读当前页：认页的标识，倒数 / 发送中 / 有草稿时扣住原来那一件不换人。
    func resolvePage() {
        var decSel = ui.decisionResolved.page?.id
        let decHold = decSel.map(isHolding) ?? false
        if !ui.expanded && !decHold { decSel = nil; lastDecisionIndex = 0 }
        let decR = IslandPager.resolve(pages: model.state.decisionPages, selected: decSel, held: heldDecisionPage,
                                       holding: decHold, lastIndex: lastDecisionIndex)
        heldDecisionPage = decR.page
        if let i = decR.index { lastDecisionIndex = i }
        if decR != ui.decisionResolved { ui.decisionResolved = decR }

        var unrSel = ui.unreadResolved.page?.id
        let unrHold = ui.unreadResolved.page.map(isHoldingUnread) ?? false
        if !ui.expanded && !unrHold { unrSel = nil; lastUnreadIndex = 0 }
        let unrR = IslandPager.resolve(pages: model.state.unreadPages, selected: unrSel, held: heldUnreadPage,
                                       holding: unrHold, lastIndex: lastUnreadIndex)
        heldUnreadPage = unrR.page
        if let i = unrR.index { lastUnreadIndex = i }
        if unrR != ui.unreadResolved { ui.unreadResolved = unrR }

        // 正扣着的那一页已不在队列里：按那一页继续显示，交互结束再按新状态来。
        let mode: NotchIsland.Mode
        if decR.orphaned { mode = .decision }
        else if unrR.orphaned { mode = .unread }
        else { mode = model.state.mode }
        if ui.mode != mode { ui.mode = mode }

        if let bid = ui.expandedBusyId, !model.state.busy.contains(where: { $0.id == bid }) {
            let stillHolding = ui.replySends.values.contains { $0.isHolding && $0.target.origin == .busy(busyId: bid) }
            if !stillHolding { ui.expandedBusyId = nil }
        }
        if let rid = ui.expandedRecentId, !model.state.recent.contains(where: { $0.id == rid }) {
            let stillHolding = ui.replySends.values.contains {
                if case .recent(let id, _) = $0.target.origin { return id == rid && $0.isHolding }
                return false
            }
            if !stillHolding { ui.expandedRecentId = nil }
        }

        if ui.expanded {
            let tabHasContent: Bool = switch ui.activeTab {
            case .decision: decR.page != nil
            case .unread: unrR.page != nil
            case .busy: !model.state.busy.isEmpty
            case .recent: !model.state.recent.isEmpty || model.state.justDone != nil
            case .dispatch: true
            }
            if !tabHasContent, !isHeldOpen, let fallback = model.state.defaultTab {
                ui.activeTab = fallback
            }
        }
    }

    // MARK: - 翻页与回答

    func next() { flip(by: 1) }
    func previous() { flip(by: -1) }

    private func flip(by step: Int) {
        if ui.activeTab == .unread {
            let pages = model.state.unreadPages
            guard let i = ui.unreadResolved.index, pages.indices.contains(i + step) else { return }
            if ui.focusedDraftKey != nil { relinquishKeyboard() }
            heldUnreadPage = pages[i + step]
            lastUnreadIndex = i + step
            ui.unreadResolved = IslandPager.Resolved(page: pages[i + step], index: i + step, total: pages.count)
            if ui.expanded { loadUnread(pages[i + step]) }
            schedulePlace()
            return
        }
        let pages = model.state.decisionPages
        guard let i = ui.decisionResolved.index, pages.indices.contains(i + step) else { return }
        if ui.inputOpen { closeInput() }
        heldDecisionPage = pages[i + step]
        lastDecisionIndex = i + step
        ui.decisionResolved = IslandPager.Resolved(page: pages[i + step], index: i + step, total: pages.count)
        schedulePlace()
    }

    /// 这件拍板事项的任一问题正在倒数或发送中（按钮禁用态与动作守卫共用同一判断，防止多问题事项在另一问误藏整件）。
    static func isDecisionItemInFlight(_ page: NotchIsland.Page, replies: ReplyCenter) -> Bool {
        let keys = page.item.map { item in (0..<item.askCount).map(item.answerKey) } ?? [page.id]
        return keys.contains { key in
            guard let phase = replies.entry(key)?.phase else { return false }
            switch phase {
            case .counting, .sending: return true
            case .sent, .failed: return false
            }
        }
    }

    /// 拍板事项任一问题正在倒数或发送中时，「30 分钟后再提醒」不可点，免得正在发回答时把整件藏走并排通知。
    func canSnoozeDecision(_ page: NotchIsland.Page) -> Bool {
        !Self.isDecisionItemInFlight(page, replies: replies)
    }

    /// 拍板卡点「30 分钟后再提醒」：从岛上暂隐 30 分钟并切下一件，同时排入系统通知。
    func snoozeCurrentDecision() {
        guard let page = ui.decisionResolved.page, page.isDecision, let item = page.item else { return }
        guard canSnoozeDecision(page) else { return }
        if ui.inputOpen { closeInput() }
        actions.snoozeDecision(item)
        resolvePage()
        if ui.decisionResolved.page == nil && !isHeldOpen {
            setExpanded(false)
        } else {
            schedulePlace()
        }
    }

    /// 点了一个选项：走和面板同一个回答标识，先倒数 3 秒可撤销（同一问题岛、面板、通知三处只发一次）。
    @discardableResult
    func choose(_ label: String) -> Bool {
        guard let page = ui.page, page.isDecision, !ui.resolved.orphaned else { return false }
        return send(page, label)
    }

    /// 「自己写回复」回车：草稿只发给它所属的那一件；那一件没了就保留草稿、不发给别人。
    @discardableResult
    func submitDraft() -> Bool {
        guard let page = ui.page, page.isDecision, !ui.resolved.orphaned else { return false }
        let text = (ui.drafts[page.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, send(page, text) else { return false }
        ui.drafts[page.id] = nil
        closeInput()
        return true
    }

    private func send(_ page: NotchIsland.Page, _ text: String) -> Bool {
        guard let item = page.item else { return false }
        let ok = replies.answer(key: page.id, answer: text,
                                message: ReplyText.answer(title: item.title, prompt: page.replyPrompt, answer: text),
                                target: item.replyTarget)
        if ok { AppLog.info("刘海动态岛上回答「\(item.botName)」的问题") }
        resolvePage()
        schedulePlace()
        return ok
    }

    func undo() {
        guard let page = ui.page else { return }
        replies.undo(page.id)
        recheckAfterInteraction()
    }

    func retry() {
        guard let page = ui.page else { return }
        replies.retry(page.id)
    }

    func toggleInput() { ui.inputOpen ? closeInput() : openInput() }

    func openInput() {
        guard let page = ui.decisionResolved.page, page.isDecision, ui.expanded else { return }
        ui.inputOpen = true
        ui.focusToken += 1
        heldDecisionPage = page
        acquireKeyboard()
        schedulePlace()
    }

    func closeInput() {
        ui.inputOpen = false
        relinquishKeyboard()
        recheckAfterInteraction()
    }

    func open(_ target: JumpTarget) {
        if ui.inputOpen { closeInput() }
        else if ui.hasKeyboard || ui.focusedDraftKey != nil { relinquishKeyboard() }
        setExpanded(false)
        actions.jump(target)
    }

    /// 该未读对话正在倒数或发送中时，「标为已读」置灰不可点，避免清掉发送状态把话悄悄丢掉。
    func canMarkRead(_ page: NotchIsland.Page) -> Bool {
        ui.replySends[IslandDraftKey.unread(page.attention)]?.isInFlight != true
    }

    func markRead(_ page: NotchIsland.Page) {
        guard canMarkRead(page) else { return }
        let key = IslandDraftKey.unread(page.attention)
        ui.drafts[key] = nil
        ui.replySends[key] = nil
        if ui.focusedDraftKey == key { relinquishKeyboard() }
        let hasOthers = model.state.unreadPages.contains { $0.id != page.id }
        actions.markRead(page.attention)
        if !hasOthers { setExpanded(false) } else { schedulePlace() }
    }

    func unreadContent(for page: NotchIsland.Page) -> AttentionPreviewModel.Content? {
        ui.unreadContent[IslandUIState.unreadKey(page)]
    }

    func reply(_ page: NotchIsland.Page) {
        let text: String? = switch unreadContent(for: page) {
        case .loaded(let t): t
        case .loading(let f), .failed(let f, _): f
        case nil: page.attention.summary
        }
        setExpanded(false)
        actions.reply(page.attention, text)
    }

    /// 未读全文：复用悬停浮卡的按需读取与缓存（同一时刻最多一个请求），只在展开看到这一页时读。
    func loadUnread(_ page: NotchIsland.Page) {
        let a = page.attention, key = IslandUIState.unreadKey(page)
        if case .loaded = ui.unreadContent[key] { return }
        guard let sid = a.unreadSessionId, !sid.isEmpty, let marker = a.unreadMarkers.first, !marker.isEmpty else {
            ui.unreadContent[key] = .loaded(a.summary ?? "")
            return
        }
        if loadTask != nil, case .loading = ui.unreadContent[key] { return }
        loadTask?.cancel()
        ui.unreadContent[key] = .loading(fallback: a.summary)
        let reader = self.reader, host = a.host
        loadTask = Task { [weak self] in
            var result: AttentionPreviewModel.Content
            if let hit = await reader.cached(host: host, marker: marker) {
                result = .loaded(hit)
            } else {
                do { result = .loaded(try await reader.readLastReply(sessionId: sid, marker: marker, host: host)) }
                catch is CancellationError { return }
                catch { result = .failed(fallback: a.summary, reason: AttentionPreviewController.friendlyError(error)) }
            }
            guard !Task.isCancelled, let self else { return }
            self.ui.unreadContent[key] = result
            self.loadTask = nil
            self.schedulePlace()
        }
    }
}

extension NotchIslandController {
    /// 齿轮里换了「刘海主题」：窗口深浅色跟上，整张岛按新主题重建一次。
    func applyTheme() {
        panel?.appearance = IslandTheme.current.windowAppearance
        ui.theme = IslandTheme.current
        schedulePlace()
    }
}
