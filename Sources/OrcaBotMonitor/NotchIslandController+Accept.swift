import AppKit
import OrcaMonitorCore

/// 刘海动态岛交付就地验收控制：刚忙完展开时按需读全文、三按钮验收提交、原生 Quick Look 与空格键增强。
extension NotchIslandController {
    func recentContent(for recent: NotchIsland.Recent) -> AttentionPreviewModel.Content? {
        ui.recentContent[IslandUIState.recentKey(recent)]
    }

    /// 刚忙完单卡 / 列表展开项展开时按需读全文（与未读的 `loadTask` 互不取消，不进后台定时读取）。
    /// `retryFailed` 仅在主人主动动作（展开、切入刚忙完页签、展开列表行）时为 true；背景刷新不重读已失败项。
    func loadRecent(_ recent: NotchIsland.Recent, retryFailed: Bool = true) {
        let key = IslandUIState.recentKey(recent)
        switch ui.recentContent[key] {
        case .loaded: return
        case .failed where !retryFailed: return
        default: break
        }
        guard let sid = recent.sessionId, !sid.isEmpty else {
            ui.recentContent[key] = .loaded(recent.lastSaid)
            return
        }
        let marker = recent.readMarker ?? "recent:\(sid)@0"
        if recentLoadTask != nil, recentLoadKey == key { return }
        if let prev = recentLoadKey, prev != key, case .loading = ui.recentContent[prev] {
            ui.recentContent[prev] = nil
        }
        recentLoadTask?.cancel()
        recentLoadKey = key
        ui.recentContent[key] = .loading(fallback: recent.lastSaid)
        let reader = self.reader, host = recent.host
        recentLoadTask = Task { [weak self] in
            var result: AttentionPreviewModel.Content
            if let hit = await reader.cached(host: host, marker: marker) {
                result = .loaded(hit)
            } else {
                do { result = .loaded(try await reader.readLastReply(sessionId: sid, marker: marker, host: host)) }
                catch is CancellationError { return }
                catch { result = .failed(fallback: recent.lastSaid, reason: AttentionPreviewController.friendlyError(error)) }
            }
            guard !Task.isCancelled, let self else { return }
            self.ui.recentContent[key] = result
            if self.recentLoadKey == key {
                self.recentLoadTask = nil
                self.recentLoadKey = nil
            }
            self.schedulePlace()
        }
    }

    /// 打开或收起交付卡片下方的「要返工 / 回复…」输入框；展开时自动聚焦。
    func setAcceptMode(_ mode: IslandAcceptMode?, for target: IslandReplyTarget) {
        let key = target.draftKey
        ui.acceptComposerMode[key] = mode
        if mode != nil {
            focusReplyInput(key)
        } else {
            if ui.focusedDraftKey == key {
                if ui.keyboardSummoned {
                    exitInputKeepingKeyboard()
                } else {
                    relinquishKeyboard()
                }
            }
            recheckAfterInteraction()
        }
        schedulePlace()
    }

    /// 点击「✓ 通过」或「可以合并」：不读取、不覆盖、不清空已有草稿；走 3 秒倒数可撤销后经共享发送器发出。
    @discardableResult
    func submitAcceptQuick(_ target: IslandReplyTarget, text: String) -> Bool {
        submitReply(target, overrideText: text, preservesDraft: true, isAcceptance: true)
    }

    /// 展开了「要返工」或「回复…」输入框后的提交：「要返工」发出 `要返工：<原话>`，失败/撤销仍保留原始草稿。
    @discardableResult
    func submitAcceptComposer(_ target: IslandReplyTarget) -> Bool {
        let raw = (ui.drafts[target.draftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return false }
        let mode = ui.acceptComposerMode[target.draftKey]
        let outbound = mode == .rework ? "要返工：\(raw)" : raw
        return submitReply(target, overrideText: outbound, preservesDraft: false, isAcceptance: true)
    }

    func loadExpandedContentIfNeeded(retryFailedRecent: Bool) {
        if ui.expanded, ui.activeTab == .unread, let p = ui.unreadResolved.page { loadUnread(p) }
        if ui.expanded, ui.activeTab == .recent, ui.mode == .justDone, let jd = model.state.justDoneDetail {
            loadRecent(jd, retryFailed: retryFailedRecent)
        }
    }

    func cancelAcceptLoads() {
        loadTask?.cancel(); loadTask = nil
        recentLoadTask?.cancel(); recentLoadTask = nil
        if let k = recentLoadKey {
            if case .loading = ui.recentContent[k] { ui.recentContent[k] = nil }
            recentLoadKey = nil
        }
    }

    /// 打开系统原生快速查看（只放入存在的本机图片；开着期间扣住岛不收）。
    @discardableResult
    func openQuickLook(paths: [String], startAt index: Int = 0) -> Bool {
        quickLook.offscreen = offscreen || debugTransparent
        let ok = quickLook.preview(paths: paths, startIndex: index)
        if ok { schedulePlace() }
        return ok
    }

    func closeQuickLook() {
        quickLook.close()
    }

    /// 岛拿着键盘且未聚焦输入框时，按空格键弹出当前卡片交付截图的快速查看。
    @discardableResult
    func handleAcceptanceSpaceKey(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard f.isEmpty, e.keyCode == 49 else { return false }
        return handleSpaceKey()
    }

    @discardableResult
    func handleSpaceKey() -> Bool {
        guard ui.expanded, ui.hasKeyboard, ui.focusedDraftKey == nil, !ui.inputOpen else { return false }
        let paths = currentAcceptanceImagePaths()
        guard !paths.isEmpty else { return false }
        return openQuickLook(paths: paths, startAt: 0)
    }

    func currentAcceptanceImagePaths() -> [String] {
        switch ui.activeTab {
        case .unread:
            guard let p = ui.unreadResolved.page else { return [] }
            return pathsFromContent(ui.unreadContent[IslandUIState.unreadKey(p)], fallback: p.attention.summary)
        case .recent:
            if ui.mode == .justDone, let jd = model.state.justDoneDetail {
                return pathsFromContent(ui.recentContent[IslandUIState.recentKey(jd)], fallback: jd.lastSaid)
            }
            if let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }) {
                return pathsFromContent(ui.recentContent[IslandUIState.recentKey(r)], fallback: r.lastSaid)
            }
            return []
        default:
            if ui.home, let rid = ui.expandedRecentId, let r = model.state.recent.first(where: { $0.id == rid }) {
                return pathsFromContent(ui.recentContent[IslandUIState.recentKey(r)], fallback: r.lastSaid)
            }
            return []
        }
    }

    private func pathsFromContent(_ content: AttentionPreviewModel.Content?, fallback: String?) -> [String] {
        switch content {
        case .loaded(let t): return DeliveryImages.extract(from: t)
        case .loading(let f), .failed(let f, _): return DeliveryImages.extract(from: f ?? fallback ?? "")
        case nil: return DeliveryImages.extract(from: fallback ?? "")
        }
    }
}
