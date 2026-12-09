import SwiftUI
import AppKit
import OrcaMonitorCore

/// 岛上的翻页与回答：拍板走面板同一个回答标识（`ReplyCenter.answer`，倒数 3 秒可撤销），未读复用浮卡的按需读全文。
extension NotchIslandController {
    // MARK: - 翻页与回答

    func next() { flip(by: 1) }
    func previous() { flip(by: -1) }

    private func flip(by step: Int) {
        let pages = model.state.pages
        guard let i = ui.resolved.index, pages.indices.contains(i + step) else { return }
        if ui.inputOpen { closeInput() }
        heldPage = pages[i + step]
        lastIndex = i + step
        ui.resolved = IslandPager.Resolved(page: pages[i + step], index: i + step, total: pages.count)
        if ui.expanded, !pages[i + step].isDecision { loadUnread(pages[i + step]) }
        schedulePlace()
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
        guard let page = ui.page, page.isDecision, ui.expanded else { return }
        ui.inputOpen = true
        ui.focusToken += 1
        heldPage = page
        panel?.allowsKey = true
        if !quiet { panel?.makeKey() }
        schedulePlace()
    }

    func closeInput() {
        ui.inputOpen = false
        if let p = panel {
            p.allowsKey = false
            // 交还键盘：收一下再原地摆回（此时已不允许成为键盘窗口）。
            if p.isKeyWindow && !offscreen { p.orderOut(nil); p.orderFrontRegardless() }
        }
        recheckAfterInteraction()
    }

    func open(_ target: JumpTarget) {
        if ui.inputOpen { closeInput() }
        setExpanded(false)
        actions.jump(target)
    }

    func markRead(_ page: NotchIsland.Page) {
        setExpanded(false)
        actions.markRead(page.attention)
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
