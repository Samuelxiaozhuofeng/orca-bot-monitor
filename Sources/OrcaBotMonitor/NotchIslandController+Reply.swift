import SwiftUI
import AppKit
import OrcaMonitorCore

/// 刘海动态岛第一期直接对话：页签切换、未读直接回、在忙追加、刚忙完接话、3 秒撤销、草稿保留与键盘接管。
extension NotchIslandController {
    // MARK: - 页签与行展开

    func selectTab(_ tab: NotchIsland.Tab) {
        guard ui.activeTab != tab else { return }
        if ui.keyboardSummoned {
            // 主动要来的键盘（快捷键 / 面板「回复」）：换页签只退出输入框，岛仍拿着键盘（数字键拍板、←→ 换页签）。
            if ui.focusedDraftKey != nil || ui.inputOpen { exitInputKeepingKeyboard() }
        } else if ui.hasKeyboard || ui.focusedDraftKey != nil || ui.inputOpen {
            if ui.inputOpen { ui.inputOpen = false }
            relinquishKeyboard()
        }
        ui.expandedBusyId = nil
        ui.expandedRecentId = nil
        if ui.reduceMotion {
            ui.activeTab = tab
        } else {
            withAnimation(.easeInOut(duration: 0.12)) { ui.activeTab = tab }
        }
        if tab == .unread, let p = ui.unreadResolved.page { loadUnread(p) }
        if tab == .recent, ui.mode == .justDone, let jd = model.state.justDoneDetail { loadRecent(jd) }
        if tab == .dispatch { loadDispatch() }
        syncWatchingBusy()
        schedulePlace()
    }

    func toggleBusyRow(_ busyId: String) {
        guard let row = model.state.busy.first(where: { $0.id == busyId }), !row.isLooseWorker else { return }
        if ui.expandedBusyId == busyId {
            ui.expandedBusyId = nil
            relinquishKeyboard()
        } else {
            ui.expandedBusyId = busyId
            let target = IslandReplyTarget.forBusy(row)
            focusReplyInput(target.draftKey)
        }
        schedulePlace()
    }

    func toggleRecentRow(_ recentId: String) {
        guard let row = model.state.recent.first(where: { $0.id == recentId }) else { return }
        if ui.expandedRecentId == recentId {
            let key = IslandDraftKey.recent(row)
            ui.expandedRecentId = nil
            ui.acceptComposerMode[key] = nil
            if ui.focusedDraftKey == key { relinquishKeyboard() }
        } else {
            if let prev = ui.expandedRecentId,
               let prevRow = model.state.recent.first(where: { $0.id == prev }) {
                let prevKey = IslandDraftKey.recent(prevRow)
                if ui.focusedDraftKey == prevKey { relinquishKeyboard() }
            }
            ui.expandedRecentId = recentId
            loadRecent(row)
        }
        schedulePlace()
    }

    /// 刚忙完 4 秒单卡正在倒数或发送中时，「收起」置灰不可点，防止藏掉撤销按钮。
    var canDismissJustDone: Bool {
        guard let jd = model.state.justDoneDetail else { return true }
        return ui.replySends[IslandDraftKey.recent(jd)]?.isInFlight != true
    }

    func dismissJustDone() {
        guard canDismissJustDone else { return }
        relinquishKeyboard()
        ui.expandedRecentId = nil
        actions.clearJustDone()
        setExpanded(false)
    }

    // MARK: - 键盘接管与释放

    func focusReplyInput(_ draftKey: String) {
        guard ui.expanded else { return }
        if ui.mode == .justDone { actions.pauseJustDone() }
        if isAcceptanceDraftKey(draftKey), ui.acceptComposerMode[draftKey] == nil {
            ui.acceptComposerMode[draftKey] = .reply
        }
        ui.focusedDraftKey = draftKey
        ui.focusToken += 1
        acquireKeyboard()
    }

    private func isAcceptanceDraftKey(_ key: String) -> Bool {
        if key == IslandDispatchState.draftKey { return false }
        if let bid = ui.expandedBusyId,
           let b = model.state.busy.first(where: { $0.id == bid }),
           IslandDraftKey.busy(b) == key {
            return false
        }
        return true
    }

    func acquireKeyboard() {
        ui.hasKeyboard = true
        panel?.allowsKey = true
        if !quiet { panel?.makeKey() }
        installKeyMonitor()
    }

    func relinquishKeyboard() {
        ui.focusedDraftKey = nil
        ui.hasKeyboard = false
        ui.keyboardSummoned = false
        removeKeyMonitor()
        if let p = panel {
            p.allowsKey = false
            // 交还键盘给原应用：先收一下再原地摆回（此时已不允许成为键盘窗口）。
            if p.isKeyWindow && !offscreen {
                p.makeFirstResponder(nil)
                p.orderOut(nil)
                p.orderFrontRegardless()
            }
        }
    }

    func installKeyMonitor() {
        guard !quiet, keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let p = self.panel, p.allowsKey, e.window === p else { return e }
            // 中文输入法选字期间不拦回车 / Esc / 方向键，让输入法自己完成组字。
            if (p.firstResponder as? NSTextView)?.hasMarkedText() == true { return e }
            if self.handleAcceptanceSpaceKey(e) { return nil }
            return self.handleKeyEvent(e) ? nil : e
        }
    }

    func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    static func islandKey(_ e: NSEvent) -> IslandKey? {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard f.isEmpty else { return nil }
        switch e.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 123: return .left
        case 124: return .right
        default: return nil
        }
    }

    @discardableResult
    func handleKey(_ key: IslandKey) -> IslandKeyOutcome {
        switch key {
        case .escape:
            let hasAcceptOpen = currentAcceptanceComposerOpen()
            let inInput = ui.focusedDraftKey != nil || ui.inputOpen || hasAcceptOpen
                || ui.expandedBusyId != nil || ui.expandedRecentId != nil || ui.hasKeyboard
            if inInput {
                if let k = ui.focusedDraftKey { ui.acceptComposerMode[k] = nil }
                ui.inputOpen = false
                ui.expandedBusyId = nil
                ui.expandedRecentId = nil
                relinquishKeyboard()
                schedulePlace()
                return .exitedInput
            }
            if ui.expanded {
                setExpanded(false)
                return .collapsedIsland
            }
            return .passThrough

        case .enter:
            if ui.inputOpen && ui.activeTab == .decision {
                _ = submitDraft()
                return .submitted
            }
            if let (target, isAcceptance) = currentFocusedReplyTarget() {
                if isAcceptance, ui.acceptComposerMode[target.draftKey] != nil {
                    _ = submitAcceptComposer(target)
                } else {
                    _ = submitReply(target)
                }
                return .submitted
            }
            return .passThrough

        case .left, .right:
            guard currentFocusedInputText().isEmpty else { return .passThrough }
            guard ui.activeTab == .decision || ui.activeTab == .unread else { return .passThrough }
            if key == .left { previous() } else { next() }
            return .flipped
        }
    }

    private func currentFocusedInputText() -> String {
        if ui.inputOpen, ui.activeTab == .decision, let pid = ui.decisionResolved.page?.id {
            return ui.drafts[pid] ?? ""
        }
        if let k = ui.focusedDraftKey {
            return ui.drafts[k] ?? ""
        }
        return ""
    }

    private func currentFocusedReplyTarget() -> (target: IslandReplyTarget, isAcceptance: Bool)? {
        guard let k = ui.focusedDraftKey else { return nil }
        switch ui.activeTab {
        case .unread:
            guard let p = ui.unreadResolved.page else { return nil }
            let t = IslandReplyTarget.forUnread(p)
            return t.draftKey == k ? (t, true) : nil
        case .busy:
            guard let bid = ui.expandedBusyId, let b = model.state.busy.first(where: { $0.id == bid }) else { return nil }
            let t = IslandReplyTarget.forBusy(b)
            return t.draftKey == k ? (t, false) : nil
        case .recent:
            if ui.mode == .justDone, let jd = model.state.justDoneDetail {
                let t = IslandReplyTarget.forRecent(jd, isJustDoneBanner: true)
                return t.draftKey == k ? (t, true) : nil
            }
            guard let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }) else { return nil }
            let t = IslandReplyTarget.forRecent(r, isJustDoneBanner: false)
            return t.draftKey == k ? (t, true) : nil
        case .decision, .dispatch:
            if ui.home, let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }) {
                let t = IslandReplyTarget.forRecent(r, isJustDoneBanner: false)
                return t.draftKey == k ? (t, true) : nil
            }
            return nil
        }
    }

    // MARK: - 草稿与自由文本发送（3 秒撤销 + 共享防重发通道）

    func updateReplyDraft(_ text: String, for draftKey: String) {
        ui.drafts[draftKey] = text
        // 主人修改了文字：清掉旧的失败横幅，方便改完再发。
        if case .failed = ui.replySends[draftKey]?.phase {
            ui.replySends[draftKey] = nil
        }
    }

    /// 自由文本提交（未读直接回、在忙追加、刚忙完接话）：
    /// - 目标对话确定不了时拦住不发并明说，不自动换别的对话；
    /// - 同一个输入框倒数中 / 发送中时拒绝重复提交；
    /// - 按下回车那一刻冻结目标（机器、机器人、对话），先倒数 3 秒可撤销，到点才调共享发送器。
    @discardableResult
    func submitReply(_ target: IslandReplyTarget) -> Bool {
        submitReply(target, overrideText: nil, preservesDraft: false, isAcceptance: false)
    }

    @discardableResult
    func submitReply(_ target: IslandReplyTarget, overrideText: String?, preservesDraft: Bool = false, isAcceptance: Bool = false) -> Bool {
        let key = target.draftKey
        let trimmed = (overrideText ?? ui.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if ui.replySends[key]?.isInFlight == true { return false }

        if !target.useHomeFallback && (target.sessionId?.isEmpty ?? true) {
            ui.replySends[key] = IslandSendEntry(
                target: target,
                text: trimmed,
                phase: .failed(why: "没发：确定不了要发到哪段对话，先去 Orca 里回", canRetry: false, uncertain: false),
                preservesDraft: preservesDraft,
                isAcceptance: isAcceptance
            )
            schedulePlace()
            return false
        }

        if ui.focusedDraftKey == key { relinquishKeyboard() }
        let delay = replyUndoDelay
        let until = Date().addingTimeInterval(delay)
        ui.replySends[key] = IslandSendEntry(
            target: target,
            text: trimmed,
            phase: .counting(until: until),
            preservesDraft: preservesDraft,
            isAcceptance: isAcceptance
        )
        schedulePlace()

        replyTasks[key]?.cancel()
        replyTasks[key] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            guard case .counting = self.ui.replySends[key]?.phase else { return }
            await self.executeReplySend(draftKey: key, target: target, text: trimmed,
                                        preservesDraft: preservesDraft, isAcceptance: isAcceptance)
        }
        return true
    }

    /// 撤销待发回复（仅倒数期间有效）：取消定时、不触碰共享防重发记录、草稿原样留着。
    func undoReply(_ draftKey: String) {
        guard case .counting = ui.replySends[draftKey]?.phase else { return }
        replyTasks[draftKey]?.cancel()
        replyTasks[draftKey] = nil
        ui.replySends[draftKey] = nil
        AppLog.info("刘海动态岛撤销待发回复：\(draftKey)")
        recheckAfterInteraction()
    }

    /// 明确没发出去时点「重试」：直接发一次（不再二次倒数），仍走共享防重发发送器。
    func retryReply(_ draftKey: String) {
        guard let entry = ui.replySends[draftKey],
              case .failed(_, let canRetry, _) = entry.phase, canRetry else { return }
        let target = entry.target
        let text = entry.text
        let preservesDraft = entry.preservesDraft
        let isAcceptance = entry.isAcceptance
        replyTasks[draftKey]?.cancel()
        replyTasks[draftKey] = Task { [weak self] in
            guard let self else { return }
            await self.executeReplySend(draftKey: draftKey, target: target, text: text,
                                        preservesDraft: preservesDraft, isAcceptance: isAcceptance)
        }
    }

    func executeReplySend(draftKey: String, target: IslandReplyTarget, text: String,
                          preservesDraft: Bool = false, isAcceptance: Bool = false) async {
        ui.replySends[draftKey] = IslandSendEntry(
            target: target, text: text, phase: .sending,
            preservesDraft: preservesDraft, isAcceptance: isAcceptance
        )
        schedulePlace()

        let bot = actions.botLookup(target.host, target.botName)
            ?? BotStatus(name: target.botName, host: target.host)

        let destination: DispatchDestination
        var homeChatId: String?
        if let sid = target.sessionId, !sid.isEmpty {
            destination = .chat(id: sid, title: target.chatTitle)
        } else if target.useHomeFallback {
            destination = .home
            // 发到主对话：不缓存主对话编号，现查再发（查询出错算发送前普通失败，不记「可能已发出」）。
            do {
                homeChatId = try await actions.homeChatLookup(bot)
            } catch {
                let why = SendErrorText.describe(error)
                if !preservesDraft && !isAcceptance { ui.drafts[draftKey] = text }
                ui.replySends[draftKey] = IslandSendEntry(
                    target: target, text: text,
                    phase: .failed(why: why, canRetry: true, uncertain: false),
                    preservesDraft: preservesDraft, isAcceptance: isAcceptance
                )
                if !ui.expanded { actions.lateNotice(SendErrorText.headline(bot: target.botName, uncertain: false), why) }
                schedulePlace()
                return
            }
        } else {
            ui.replySends[draftKey] = IslandSendEntry(
                target: target, text: text,
                phase: .failed(why: "没发：确定不了要发到哪段对话，先去 Orca 里回", canRetry: false, uncertain: false),
                preservesDraft: preservesDraft, isAcceptance: isAcceptance
            )
            schedulePlace()
            return
        }

        let dispatchFn = replyDispatch ?? { [replies] in await replies.dispatch($0) }
        let outcome = await dispatcher.send(
            text: text,
            bot: bot,
            destination: destination,
            helper: .itself,
            homeChatId: homeChatId,
            using: dispatchFn
        )

        switch outcome {
        case .failed(let why, let canRetry, let uncertain):
            if !preservesDraft && !isAcceptance { ui.drafts[draftKey] = text }
            ui.replySends[draftKey] = IslandSendEntry(
                target: target, text: text,
                phase: .failed(why: why, canRetry: canRetry, uncertain: uncertain),
                preservesDraft: preservesDraft, isAcceptance: isAcceptance
            )
            if !ui.expanded {
                actions.lateNotice(SendErrorText.headline(bot: target.botName, uncertain: uncertain), why)
            }
            schedulePlace()

        case .sent:
            if !preservesDraft {
                ui.drafts[draftKey] = nil
                ui.acceptComposerMode[draftKey] = nil
            }
            let sentAt = Date()
            let label = isAcceptance ? "已发回「\(Summary.oneLine(text, max: 18))」" : target.successLabel
            ui.replySends[draftKey] = IslandSendEntry(
                target: target, text: text,
                phase: .sent(label: label, at: sentAt),
                preservesDraft: preservesDraft, isAcceptance: isAcceptance
            )
            schedulePlace()

            let linger = replyLinger
            replyTasks[draftKey] = Task { [weak self] in
                if linger > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(linger * 1_000_000_000))
                }
                guard !Task.isCancelled, let self else { return }
                self.finishSentReply(draftKey: draftKey, target: target, sentAt: sentAt)
            }
        }
    }

    private func finishSentReply(draftKey: String, target: IslandReplyTarget, sentAt: Date) {
        if case .sent(_, let at)? = ui.replySends[draftKey]?.phase, at == sentAt {
            ui.replySends[draftKey] = nil
        }
        replyTasks[draftKey] = nil
        switch target.origin {
        case .unread(let attention):
            let remainingOthers = model.state.unreadPages.contains { $0.attention.id != attention.id }
            actions.markRead(attention)
            resolvePage()
            if !remainingOthers {
                relinquishKeyboard()
                setExpanded(false)
            } else {
                recheckAfterInteraction()
            }
        case .busy(let busyId):
            if ui.expandedBusyId == busyId { ui.expandedBusyId = nil }
            relinquishKeyboard()
            recheckAfterInteraction()
        case .recent(let recentId, let isJustDoneBanner):
            if ui.expandedRecentId == recentId { ui.expandedRecentId = nil }
            relinquishKeyboard()
            if isJustDoneBanner {
                actions.clearJustDone()
                setExpanded(false)
            } else {
                recheckAfterInteraction()
            }
        }
    }

    // MARK: - 扣住判断（草稿 / 焦点 / 倒数 / 发送中）

    func hasNonEmptyDraft(_ key: String) -> Bool {
        !(ui.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func isHoldingUnread(_ page: NotchIsland.Page) -> Bool {
        let key = IslandDraftKey.unread(page.attention)
        if ui.replySends[key]?.isHolding == true { return true }
        if ui.focusedDraftKey == key { return true }
        if ui.expanded && ui.activeTab == .unread && (ui.acceptComposerMode[key] != nil || hasNonEmptyDraft(key)) { return true }
        return false
    }

    private func currentAcceptanceComposerOpen() -> Bool {
        if ui.activeTab == .unread, let p = ui.unreadResolved.page {
            return ui.acceptComposerMode[IslandDraftKey.unread(p.attention)] != nil
        }
        if ui.activeTab == .recent && ui.mode == .justDone, let jd = model.state.justDoneDetail {
            return ui.acceptComposerMode[IslandDraftKey.recent(jd)] != nil
        }
        if let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }) {
            return ui.acceptComposerMode[IslandDraftKey.recent(r)] != nil
        }
        return false
    }

    var isHoldingAnyReply: Bool {
        if ui.focusedDraftKey != nil || ui.hasKeyboard { return true }
        if ui.expandedBusyId != nil { return true }
        if currentAcceptanceComposerOpen() { return true }
        if ui.replySends.values.contains(where: \.isHolding) { return true }
        if ui.expanded && ui.activeTab == .unread, let p = ui.unreadResolved.page, isHoldingUnread(p) { return true }
        if ui.expanded && ui.activeTab == .recent && ui.mode == .justDone,
           let jd = model.state.justDoneDetail, hasNonEmptyDraft(IslandDraftKey.recent(jd)) { return true }
        if ui.expanded, (ui.activeTab == .recent || ui.home),
           let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }),
           hasNonEmptyDraft(IslandDraftKey.recent(r)) { return true }
        return false
    }
}
