import SwiftUI
import AppKit
import OrcaMonitorCore

/// 刘海动态岛第二期：「派活」页签、空闲主页卡（刘海热区 / 快捷键呼出）、入口改道（快捷键、面板「回复」）、
/// 派活 3 秒撤销、拿着键盘时的数字键拍板与 Esc 逐级收起。
/// 派活与快速派活小窗共用同一个 `QuickDispatchModel` 和同一个 `SharedDispatcher`，不复制发送逻辑。
extension NotchIslandController {
    var quickModel: QuickDispatchModel { dispatchState.model }

    /// 派活卡此刻在岛上看得见（主页卡或「派活」页签）。
    var isDispatchVisible: Bool { isShown && ui.expanded && (ui.home || ui.activeTab == .dispatch) }

    /// 后台有新数据：派活卡开着时原地同步机器人状态（不删已有机器人、不改选中项，见 `refreshBots`）；
    /// 若当前选中的机器人已从最新列表消失，且手上有草稿或附件，记下缺失提示、保留草稿与附件、绝不发给别人。
    func refreshDispatchBots(_ bots: [BotStatus]) {
        guard isDispatchVisible else { return }
        let prevBot = quickModel.current
        quickModel.refreshBots(bots)
        updateMissingBotNotice(latest: bots, prevBot: prevBot)
    }

    private func updateMissingBotNotice(latest: [BotStatus], prevBot: BotStatus?) {
        guard let cur = quickModel.current ?? prevBot else {
            dispatchState.missingBotName = nil
            return
        }
        let hasUnsent = !dispatchState.attachments.isEmpty
            || !quickModel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !latest.isEmpty, !latest.contains(where: { $0.id == cur.id }) {
            dispatchState.missingBotName = hasUnsent ? cur.name : nil
        } else if latest.isEmpty && prevBot != nil && hasUnsent {
            dispatchState.missingBotName = cur.name
        } else {
            dispatchState.missingBotName = nil
        }
    }

    // MARK: - 呼出

    /// 呼出派活：岛空闲时是主页卡，岛有内容时展开并落在「派活」页签。
    /// takeKeyboard：只有快捷键、面板「回复」这类主人主动的入口才拿键盘；悬停刘海呼出不拿。
    func summonDispatch(takeKeyboard: Bool, preselect: QuickDispatchPreselect? = nil) {
        guard !paused else { return }
        let wasVisible = isDispatchVisible
        if ui.mode == .hidden {
            if !ui.home { ui.home = true; actions.homeOpenChanged(true) }
        } else if ui.home {
            ui.home = false; actions.homeOpenChanged(false)
        }
        if !ui.expanded { setExpanded(true) }
        let switched = ui.activeTab != .dispatch
        if switched {
            if takeKeyboard { ui.keyboardSummoned = true }
            selectTab(.dispatch)    // 换到派活页时就地装载机器人列表（见 loadDispatch）
        }
        if preselect != nil || (!wasVisible && !switched) { loadDispatch(preselect: preselect) }
        render(duration: 0.22)
        if takeKeyboard {
            ui.keyboardSummoned = true
            focusDispatchInput()
        }
        schedulePlace()
    }

    /// 进入派活页（页签、快捷键、面板入口）的唯一装载入口：立即装当前机器人列表（草稿与附件原样保留）。
    func loadDispatch(preselect: QuickDispatchPreselect? = nil) {
        let latest = actions.bots()
        let hasAttachments = !dispatchState.attachments.isEmpty
        let hasUnsent = hasAttachments || !quickModel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if preselect == nil, hasUnsent, let prev = quickModel.current,
           !latest.contains(where: { $0.id == prev.id }) {
            // 原先选中的机器人不在最新列表里了：保留原选中项和草稿/附件并明说，绝不悄悄切给别的机器人。
            quickModel.load(latest + [prev], preselect: nil, preserveSelection: true)
            dispatchState.missingBotName = prev.name
            return
        }
        quickModel.load(latest, preselect: preselect, preserveSelection: hasAttachments)
        dispatchState.missingBotName = nil
    }

    /// 空闲热区停够 180ms：呼出主页卡，不抢键盘（点输入框才拿）。鼠标此刻就在刘海上，按悬停处理。
    func summonFromHotZone() {
        guard ui.mode == .hidden, !ui.expanded else { return }
        summonDispatch(takeKeyboard: false)
        pointerEntered()
    }

    /// 全局快捷键：岛正拿着键盘时收起并把键盘还给原应用；否则呼出派活并聚焦输入框。
    func hotKeyPressed() {
        if ui.expanded && (ui.hasKeyboard || panel?.isKeyWindow == true) {
            relinquishKeyboard()
            setExpanded(false)
            return
        }
        summonDispatch(takeKeyboard: true)
    }

    /// 面板悬停浮卡「回复」等入口：在岛里展开那段对话的回复输入框并聚焦（未读 → 未读页；拍板 → 「自己写回复」）。
    /// 岛上找不到那一件（已读 / 已答 / 被收起）时退回派活卡并预选那个机器人与对话。
    func openReply(_ a: PanelModel.Attention, loadedText: String?, fallback: QuickDispatchPreselect) {
        guard !paused else { return }
        let st = model.state
        if a.kind == .unread, let i = st.unreadPages.firstIndex(where: { $0.attention.id == a.id }) {
            let page = st.unreadPages[i]
            if let t = loadedText?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                ui.unreadContent[IslandUIState.unreadKey(page)] = .loaded(t)
            }
            prepareExpanded(tab: .unread)
            heldUnreadPage = page
            lastUnreadIndex = i
            ui.unreadResolved = IslandPager.Resolved(page: page, index: i, total: st.unreadPages.count)
            loadUnread(page)
            ui.keyboardSummoned = true
            focusReplyInput(IslandDraftKey.unread(a))
            schedulePlace()
            return
        }
        if a.kind == .needsYou, let i = st.decisionPages.firstIndex(where: { $0.attention.id == a.id }) {
            let page = st.decisionPages[i]
            prepareExpanded(tab: .decision)
            heldDecisionPage = page
            lastDecisionIndex = i
            ui.decisionResolved = IslandPager.Resolved(page: page, index: i, total: st.decisionPages.count)
            ui.keyboardSummoned = true
            openInput()
            return
        }
        summonDispatch(takeKeyboard: true, preselect: fallback)
    }

    private func prepareExpanded(tab: NotchIsland.Tab) {
        if ui.home { ui.home = false; actions.homeOpenChanged(false) }
        if !ui.expanded { setExpanded(true) }
        ui.keyboardSummoned = true
        if ui.activeTab != tab { selectTab(tab) }
    }

    // MARK: - 主页卡开合与热区

    /// 岛状态变了：主页卡开着时岛有了内容 → 换成带页签的展开卡并停在「派活」（输入中的字原样保留）。
    func dispatchStateChanged() {
        guard ui.home, model.state.mode != .hidden else { return }
        ui.home = false
        ui.activeTab = .dispatch
        actions.homeOpenChanged(false)
    }

    /// 展开卡收起时调用：主页卡关掉、主动要来的键盘标记清掉。
    func dispatchDidCollapse() {
        ui.keyboardSummoned = false
        if ui.home {
            ui.home = false
            actions.homeOpenChanged(false)
        }
        if ui.activeTab == .dispatch, let fallback = model.state.defaultTab { ui.activeTab = fallback }
    }

    /// 热区只在「岛空闲且没显示 + 刘海屏 + 开关开着（控制器活着）+ 未锁屏 / 睡眠」时存在，其余时候一律停。
    func updateHotZone() {
        let notch: Bool
        if case .notch = ui.screen { notch = true } else { notch = false }
        let wanted = panel != nil && notch && !paused && ui.mode == .hidden && !ui.expanded && !isShown && !isDropActive
        let hz = dispatchState.hotZone
        if hz.onSummon == nil {
            hz.onSummon = { [weak self] in self?.summonFromHotZone() }
        }
        wireHotZoneDrop(hz)
        hz.screenOverride = screenOverride
        hz.setDropEnabled(isDropAllowed)
        dispatchState.setHotZone(wanted: wanted, realWindow: !quiet)
    }

    // MARK: - 派活：3 秒撤销 + 共享防重发发送

    var isHoldingDispatch: Bool {
        let s = dispatchState
        if s.send?.phase.isInFlight == true || s.lingering { return true }
        if ui.focusedDraftKey == IslandDispatchState.draftKey { return true }
        if isDispatchVisible, (!quickModel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !s.attachments.isEmpty) {
            return true
        }
        return false
    }

    func focusDispatchInput() {
        guard ui.expanded else { return }
        focusReplyInput(IslandDispatchState.draftKey)
    }

    /// 主人改了字：清掉旧的失败说明，方便改完再发。
    func dispatchEdited() {
        if case .failed? = dispatchState.send?.phase { dispatchState.send = nil }
        if case .sent? = dispatchState.send?.phase, !dispatchState.lingering { dispatchState.send = nil }
    }

    /// 回车 / ⌘↵ / 点「发送」：按下那一刻定死发送对象，先倒数 3 秒可撤销，到点才经共享发送器发出。
    /// 倒数中、发送中再按一律不理（不会多发）。VPS 机器人带附件或选中机器人已消失时直接拦住不发。
    @discardableResult
    func submitDispatch(forceNew: Bool) -> Bool {
        let m = quickModel
        // 岛上倒数 / 发送中，或共享模型正在发（小窗刚发出还没回执）：一律不接，防同一段话再发一次。
        if dispatchState.send?.phase.isInFlight == true || m.isSending { return false }
        guard let bot = m.current else { return false }
        if let missing = dispatchState.missingBotName {
            dispatchState.send = IslandDispatchSend(request: nil, phase: .failed(
                bot: missing, why: "「\(missing)」已不在列表里，草稿和附件已保留；请改选别的机器人再发",
                canRetry: false, uncertain: false))
            schedulePlace()
            return false
        }
        let attachments = dispatchState.attachments
        if !attachments.isEmpty && bot.host.isRemote {
            // VPS 机器人读不到本机附件：直接禁止发送（卡上已有琥珀提示条和一键换本机按钮）。
            return false
        }
        let rawText = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let composedText = DropMessageFormatter.composeMessage(text: rawText, attachments: attachments)
        guard !composedText.isEmpty else { return false }
        if forceNew {
            guard let i = m.destinations.firstIndex(of: .newChat) else {
                dispatchState.send = IslandDispatchSend(request: nil, phase: .failed(
                    bot: bot.name, why: QuickDispatchModel.vpsNoNewChat(m.destination), canRetry: false, uncertain: false))
                schedulePlace()
                return false
            }
            m.setDestination(i)
        }
        m.menu = nil
        let dest = m.destination
        let req = IslandDispatchRequest(bot: bot, destination: dest, helper: dest == .newChat ? m.helper : .itself,
                                        text: composedText, rawText: rawText, attachments: attachments,
                                        homeChatId: dest == .home ? m.chats?.homeId : nil)
        if ui.focusedDraftKey == IslandDispatchState.draftKey {
            if ui.keyboardSummoned { exitInputKeepingKeyboard() } else { relinquishKeyboard() }
        }
        let delay = replyUndoDelay
        dispatchState.send = IslandDispatchSend(request: req, phase: .counting(until: Date().addingTimeInterval(delay)))
        dispatchState.task?.cancel()
        dispatchState.task = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self, case .counting? = self.dispatchState.send?.phase else { return }
            await self.executeDispatch(req)
        }
        AppLog.info("刘海动态岛派活：\(delay) 秒后发给「\(bot.name)」")
        schedulePlace()
        return true
    }

    /// 撤销（仅倒数期间）：不调发送、不碰防重发记录，输入框里的字原样留着。
    func undoDispatch() {
        guard case .counting? = dispatchState.send?.phase else { return }
        dispatchState.task?.cancel(); dispatchState.task = nil
        dispatchState.send = nil
        AppLog.info("刘海动态岛撤销待发派活")
        if ui.keyboardSummoned { focusDispatchInput() }
        recheckAfterInteraction()
    }

    /// 明确没发出去时「重试」：按原来定死的对象直接再发一次（仍走共享防重发）。
    func retryDispatch() {
        guard let send = dispatchState.send, let req = send.request,
              case .failed(_, _, let canRetry, _) = send.phase, canRetry else { return }
        dispatchState.task?.cancel()
        dispatchState.task = Task { [weak self] in await self?.executeDispatch(req) }
    }

    func executeDispatch(_ req: IslandDispatchRequest) async {
        dispatchState.send = IslandDispatchSend(request: req, phase: .sending)
        schedulePlace()
        var homeChatId = req.homeChatId
        if req.destination == .home && homeChatId == nil {
            // 发到主对话又没读到编号：现查再发；查询出错算发送前普通失败（没发，可重试）。
            do { homeChatId = try await actions.homeChatLookup(req.bot) } catch {
                finishDispatch(req, .failed(bot: req.bot.name, why: SendErrorText.describe(error), canRetry: true, uncertain: false))
                return
            }
        }
        let fn = replyDispatch ?? { [replies] in await replies.dispatch($0) }
        let outcome = await dispatcher.send(text: req.text, bot: req.bot, destination: req.destination,
                                            helper: req.helper, homeChatId: homeChatId, using: fn)
        switch outcome {
        case .failed(let why, let canRetry, let uncertain):
            finishDispatch(req, .failed(bot: req.bot.name, why: why, canRetry: canRetry, uncertain: uncertain))
        case .sent(let receipt):
            let m = quickModel
            m.rememberDispatched(req.bot)
            if m.text.trimmingCharacters(in: .whitespacesAndNewlines) == req.rawText
                && dispatchState.attachments == req.attachments {
                m.text = ""
                m.inputWrapped = false
                dispatchState.attachments = []
                dispatchState.dropError = nil
                // 和小窗发完一样回到默认（这个机器人、默认目的地、它自己）；主人已经换了机器人就不动。
                if m.current?.id == req.bot.id { m.pickBot(m.selected, force: true) }
            }
            dispatchState.serial += 1
            let note: String? = req.destination == .newChat ? req.helper.modelName.map { "由 \($0) 来当" } : nil
            let sent = QuickDispatchModel.Sent(id: dispatchState.serial, bot: req.bot.name, destination: req.destination.shortLabel,
                                               note: note, text: req.text, open: req.bot.dispatchedChatTarget(chatId: receipt.chatId),
                                               warning: receipt.warning)
            finishDispatch(req, .sent(sent))
        }
    }

    private func finishDispatch(_ req: IslandDispatchRequest, _ phase: IslandDispatchPhase) {
        dispatchState.send = IslandDispatchSend(request: req, phase: phase)
        dispatchState.task = nil
        // 岛已经收起：失败、结果不明和开新对话回执不对劲都用系统通知说（带原话）。
        if !ui.expanded {
            let notice: QuickDispatchModel.Phase? = switch phase {
            case .failed(let bot, let why, let canRetry, let uncertain): .failed(bot: bot, why: why, canRetry: canRetry, uncertain: uncertain)
            case .sent(let s): .sent(s)
            default: nil
            }
            if let notice, let n = QuickDispatchModel.lateNotice(notice) { actions.lateNotice(n.title, n.body) }
        }
        schedulePlace()
        guard case .sent(let s) = phase else { return }
        dispatchState.lingering = true
        let linger = replyLinger, serial = s.id
        dispatchState.task = Task { [weak self] in
            if linger > 0 { try? await Task.sleep(nanoseconds: UInt64(linger * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.dispatchState.lingering = false
            // 开新对话回执不对劲的那条留着给主人看；正常的让位。
            if case .sent(let cur)? = self.dispatchState.send?.phase, cur.id == serial, cur.warning == nil {
                self.dispatchState.send = nil
            }
            self.dispatchState.task = nil
            if !self.isDispatchVisible || self.ui.focusedDraftKey == nil { self.relinquishKeyboard() }
            self.recheckAfterInteraction()
        }
    }

    // MARK: - 键盘（只在岛拿着键盘期间由局部监听调来）

    /// 返回 true = 这个键岛处理掉了。
    func handleKeyEvent(_ e: NSEvent) -> Bool {
        if ui.focusedDraftKey == IslandDispatchState.draftKey {
            guard let k = QuickDispatchController.quickKey(e) else { return false }
            return handleDispatchKey(k)
        }
        if ui.keyboardSummoned && ui.focusedDraftKey == nil && !ui.inputOpen {
            let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if f.isEmpty, let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n) {
                return chooseOption(n)
            }
            if f.isEmpty, e.keyCode == 123 || e.keyCode == 124 { cycleTab(e.keyCode == 123 ? -1 : 1); return true }
            if f.isEmpty, e.keyCode == 53 { relinquishKeyboard(); setExpanded(false); return true }
            return false
        }
        guard let key = Self.islandKey(e) else { return false }
        if key == .escape, ui.keyboardSummoned, ui.focusedDraftKey != nil || ui.inputOpen {
            exitInputKeepingKeyboard()
            return true
        }
        return handleKey(key) != .passThrough
    }

    /// 派活输入框里的键位沿用快速派活（`QuickDispatchModel.handle`）：Esc 先收列表、再退出输入框。
    @discardableResult
    func handleDispatchKey(_ k: QuickKey) -> Bool {
        switch quickModel.handle(k) {
        case .passThrough: return false
        case .handled: return true
        case .submit(let forceNew): submitDispatch(forceNew: forceNew); return true
        case .close:
            if ui.keyboardSummoned { exitInputKeepingKeyboard() } else { relinquishKeyboard(); recheckAfterInteraction() }
            return true
        }
    }

    /// 拍板页、没有输入框在编辑时按数字：直接选中第 n 个选项（走原有拍板通道，同样倒数 3 秒可撤销）。
    @discardableResult
    func chooseOption(_ n: Int) -> Bool {
        guard ui.activeTab == .decision, ui.focusedDraftKey == nil, !ui.inputOpen,
              let options = ui.decisionResolved.page?.decision?.options, options.indices.contains(n - 1) else { return false }
        return choose(options[n - 1].label)
    }

    /// 拿着键盘、没在输入时 ←→ 换页签（有内容的类别 + 最右「派活」）。
    func cycleTab(_ step: Int) {
        guard !ui.home else { return }
        let tabs = model.state.availableTabs + [.dispatch]
        let i = tabs.firstIndex(of: ui.activeTab) ?? 0
        selectTab(tabs[((i + step) % tabs.count + tabs.count) % tabs.count])
    }

    /// 退出输入框但岛仍拿着键盘（主动要来的键盘：下一下 Esc 才收起整个岛）。
    func exitInputKeepingKeyboard() {
        ui.focusedDraftKey = nil
        ui.inputOpen = false
        ui.expandedBusyId = nil
        ui.expandedRecentId = nil
        quickModel.menu = nil
        panel?.makeFirstResponder(nil)
        schedulePlace()
    }
}

/// 视图里派活卡的按钮回调。
extension IslandViewActions {
    func submitDispatch(_ forceNew: Bool) { c?.submitDispatch(forceNew: forceNew) }
    func undoDispatch() { c?.undoDispatch() }
    func retryDispatch() { c?.retryDispatch() }
    func focusDispatchInput() { c?.focusDispatchInput() }
    func dispatchEdited() { c?.dispatchEdited() }
}
