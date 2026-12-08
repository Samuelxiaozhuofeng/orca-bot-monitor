import Foundation
import SwiftUI
import os
import OrcaMonitorCore

/// 应用状态：按调度刷新（见 MonitorStoreSchedule.swift）、保存设置、把变化交给通知。
@MainActor
final class MonitorStore: ObservableObject {
    static let intervals: [Int] = [15, 30, 60]

    /// 以下刷新驱动的状态不标 `@Published`：面板关着时不往隐藏视图推变更，
    /// 面板开着时也只在显示内容真的变了才发出 `objectWillChange`。
    private(set) var panel = PanelModel.build(MonitorSnapshot(hosts: [], takenAt: Date()))
    var isRefreshing = false
    var lastRefresh: Date? {
        willSet {
            if isPanelVisible && newValue != lastRefresh { objectWillChange.send() }
        }
    }
    private(set) var hostTimings: [String: TimeInterval] = [:]
    private(set) var hasLoadedOnce = false
    /// 系统是否允许弹通知；false 时面板顶部和齿轮菜单里给出「去打开」入口。
    private(set) var systemAllowsNotifications: Bool?
    /// 本机 Orca 这一轮没查到（多半是 Orca 没开）。
    private(set) var localDown = false
    /// 面板当前是不是开着（MenuBarExtra 窗口可见，或调试窗口 `--debug-window`）。
    private(set) var isPanelVisible = false
    /// 面板打开那一刻的当前时间（让第一帧就能显示最新的「几分钟前」，不必等定时 tick）。
    private(set) var panelNow = Date()
    /// 菜单栏独立状态：只在圆点、数字或读屏文字真变了时才发布。
    let menuBarModel = MenuBarModel()

    @Published var refreshInterval: Int {
        didSet {
            guard oldValue != refreshInterval else { return }
            defaults.set(refreshInterval, forKey: "refreshInterval")
            log("刷新间隔改为 \(refreshInterval) 秒")
            planner.interval = TimeInterval(refreshInterval)
            schedule()
        }
    }
    @Published var notificationsOn: Bool {
        didSet {
            guard oldValue != notificationsOn else { return }
            defaults.set(notificationsOn, forKey: "notificationsOn")
        }
    }
    /// 要不要扫描远程 VPS（默认开，记住选择）。
    @Published var scanVPS: Bool {
        didSet {
            guard oldValue != scanVPS else { return }
            defaults.set(scanVPS, forKey: "scanVPS")
            if autoStart {
                didChangeScanVPS()
            } else if !scanVPS {
                clearRemoteHosts()
            }
        }
    }

    /// 菜单栏图标旁要不要带「3 忙 · 1 等你」这样的数字（默认只有图标和状态圆点）。
    @Published var showMenuBarCounts: Bool {
        didSet {
            guard oldValue != showMenuBarCounts else { return }
            defaults.set(showMenuBarCounts, forKey: "showMenuBarCounts")
            syncMenuBar()
        }
    }

    /// 归档收起的记录（存在本机偏好里）。
    private var archive = ArchiveBook() {
        didSet {
            guard archive != oldValue, !Self.isDebugState else { return }
            defaults.set(archive.stamps.mapValues(\.timeIntervalSince1970), forKey: Self.archiveKey)
        }
    }
    private static let archiveKey = "archivedBots"
    /// 「标为已读」的未读对话记录（存在本机偏好里，不动 Orca）。
    var readUnread = ReadUnreadBook() {
        didSet {
            guard readUnread != oldValue, !Self.isDebugState else { return }
            if readUnread.isEmpty {
                defaults.removeObject(forKey: Self.readUnreadKey)
            } else {
                defaults.set(readUnread.encoded, forKey: Self.readUnreadKey)
            }
        }
    }
    private static let readUnreadKey = "readUnreadMarkers"
    /// 智能过滤判定簿（按机器 + marker 持久化，重启不重判）。
    var smartFilterBook = SmartFilterBook() {
        didSet {
            guard smartFilterBook != oldValue, !Self.isDebugState, !debugFrozen else { return }
            if let data = smartFilterBook.encodeData() {
                defaults.set(data, forKey: Self.smartFilterBookKey)
            }
        }
    }
    private static let smartFilterBookKey = "smartFilterBook"
    let smartFilter: SmartFilterSettings
    private(set) var smartFilterWindow: SmartFilterWindowController!
    let smartClassifier: any SmartFilterClassifying
    var smartFilterInFlight: [String: (host: HostRef, marker: String)] = [:]
    var smartFilterTasks: [String: Task<Void, Never>] = [:]
    var smartFilterFailed: Set<String> = []
    private let defaults: UserDefaults
    private let autoStart: Bool

    let fetcher = MonitorFetcher()
    /// 刷新调度（什么时候读什么）和它的状态。
    var planner = RefreshPlanner(interval: 30)
    var busy = RefreshPlanner.Busy() {
        didSet {
            let next = busy.local || busy.remote
            guard next != isRefreshing else { return }
            if isPanelVisible { objectWillChange.send() }
            isRefreshing = next
        }
    }
    var wakeTask: Task<Void, Never>?
    let power = PowerWatch()
    var fileWatcher: OrcaFileWatcher?
    /// 上次本机读取以来收到的文件变化信号次数（只进日志，方便核对文件信号有没有到）。
    var fileSignals = 0
    var detector = ChangeDetector()
    var hosts: [HostRef: HostSnapshot] = [:]
    var hostOrder: [HostRef] = []
    /// 面板关着期间内部数据变过、还没整理进 `panel`。
    private var panelDirty = false
    /// 控制「稍后提醒」过期清理：手里没提醒或事项集合没变时不查通知中心。
    var reminderGate = ReminderCheckGate()
    let notifier = Notifier()
    /// 代主人给 bot 发消息（面板里拍板、通知上回复、快速派活）。
    let replies: ReplyCenter
    let quick: QuickDispatchController
    /// 悬停「等你拍板 / 有未读」卡片时在面板旁浮出的全文预览卡。
    let preview: AttentionPreviewController
    let hotKeys: HotKeySettings
    private(set) var recorder: HotKeyRecorderController!

    init(autoStart: Bool = true, defaults: UserDefaults = .standard,
         smartClassifier: (any SmartFilterClassifying)? = nil,
         secretStore: (any SecretStoring)? = nil) {
        self.autoStart = autoStart
        self.defaults = defaults
        // 调试普通窗口（含不上屏截图 `--debug-shot`）从一开始就视为面板可见。
        isPanelVisible = autoStart && CommandLine.arguments.contains("--debug-window")
        // 摆假数据截图或单测时绝不真发消息，也不碰真实 Orca 读全文和真实钥匙串。
        let debugOrTest = Self.isDebugState || !autoStart
        self.smartClassifier = smartClassifier ?? GeminiDecisionClient()
        let resolvedSecrets: any SecretStoring = secretStore ?? (debugOrTest ? MemorySecretStore() : KeychainSecretStore())
        self.smartFilter = SmartFilterSettings(defaults: defaults, secrets: resolvedSecrets)
        replies = debugOrTest ? ReplyCenter(sender: MessageSender(runner: DebugSendRunner())) : ReplyCenter()
        quick = QuickDispatchController(replies: replies, defaults: defaults)
        preview = AttentionPreviewController(reader: debugOrTest ? FullMessageReader(runner: DebugSendRunner()) : FullMessageReader())
        preview.setPanelVisible(isPanelVisible)
        var press: () -> Void = {}
        hotKeys = autoStart
            ? HotKeySettings(defaults: defaults, onPress: { press() })
            : HotKeySettings(defaults: defaults, registrar: { _ in true }, onPress: { press() })
        let saved = defaults.integer(forKey: "refreshInterval")
        refreshInterval = Self.intervals.contains(saved) ? saved : 30
        notificationsOn = defaults.object(forKey: "notificationsOn") as? Bool ?? true
        scanVPS = defaults.object(forKey: "scanVPS") == nil ? true : defaults.bool(forKey: "scanVPS")
        showMenuBarCounts = defaults.bool(forKey: "showMenuBarCounts")
        if autoStart, !Self.isDebugState, let saved = defaults.dictionary(forKey: Self.archiveKey) as? [String: Double] {
            archive = ArchiveBook(stamps: saved.mapValues { Date(timeIntervalSince1970: $0) })
        }
        if !Self.isDebugState, let saved = defaults.dictionary(forKey: Self.readUnreadKey) as? [String: [String]] {
            readUnread = ReadUnreadBook(encoded: saved)
        }
        if !Self.isDebugState, let saved = defaults.data(forKey: Self.smartFilterBookKey),
           let book = SmartFilterBook.decodeData(saved) {
            smartFilterBook = book
        }
        reminderGate = ReminderCheckGate(hasReminders: autoStart && notifier.isAvailable)
        let initialToken = reminderGate.version
        notifier.onPermission = { [weak self] ok in
            Task { @MainActor in self?.setSystemAllowsNotifications(ok) }
        }
        notifier.onInitialReminders = { [weak self] has in
            Task { @MainActor in self?.reminderGate.finishInitialCheck(hasReminders: has, token: initialToken) }
        }
        notifier.onSnoozeItem = { [weak self] in
            Task { @MainActor in self?.reminderGate.recordSnooze() }
        }
        Navigator.log = { AppLog.info($0) }
        if autoStart { notifier.setUp() }
        recorder = HotKeyRecorderController(settings: hotKeys)
        smartFilterWindow = SmartFilterWindowController(settings: smartFilter)
        smartFilter.onActiveChange = { [weak self] in self?.handleSmartFilterStateChange() }
        press = { [weak self] in self?.toggleQuickDispatch() }
        setUpMessaging()
        if autoStart {
            log("启动，定时检查间隔 \(refreshInterval) 秒")
            if !Self.isDebugState { startScheduling() }
        }
    }

    /// 菜单栏上的图标和文字。
    var menuBar: MenuBarStatus { menuBarModel.status }

    /// 通知开着，但系统设置里没允许本工具弹。
    var notificationsBlockedBySystem: Bool { notificationsOn && systemAllowsNotifications == false }

    /// 「上次读取：本机 0.8 秒，VPS 5.3 秒」
    var timingText: String {
        let parts = hostTimings.sorted { $0.key < $1.key }.map { key, t in
            "\(key == "local" ? "本机" : "VPS") \(String(format: "%.1f", t)) 秒"
        }
        return parts.isEmpty ? "" : "上次读取：" + parts.joined(separator: "，")
    }

    /// 面板显隐切换：打开那一刻立即把最新数据整理并推给面板；关闭后暂停推送与计时，并立刻收起悬停浮卡。
    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        objectWillChange.send()
        isPanelVisible = visible
        preview.setPanelVisible(visible)
        if visible {
            let now = Date()
            panelNow = now
            let nextPanel = buildPanel(now: now)
            if nextPanel != panel { panel = nextPanel }
            panelDirty = false
        }
    }

    private func setSystemAllowsNotifications(_ ok: Bool) {
        guard systemAllowsNotifications != ok else { return }
        if isPanelVisible { objectWillChange.send() }
        systemAllowsNotifications = ok
    }

    func receive(_ host: HostSnapshot) {
        guard !debugFrozen else { return }
        if host.host.isRemote && !scanVPS { return }
        hosts[host.host] = host
        if !hostOrder.contains(host.host) { hostOrder.append(host.host) }
        if !host.isLoading { hostTimings[host.host.key] = host.elapsed }
        if host.reachable && !host.isLoading { archive.prune(seen: host.bots) }
        if host.reachable && !host.isLoading && !host.isStale {
            readUnread.prune(host: host)
            pruneSmartFilterState(host: host)
            if smartFilter.isActive {
                scheduleSmartFilterChecks(for: host)
            }
        } else if !host.reachable {
            cancelSmartFilterTasks(for: host.host)
        }
        let oldLoaded = hasLoadedOnce, oldLocalDown = localDown
        let nextLoaded = host.host == .local ? true : hasLoadedOnce
        let nextLocalDown = host.host == .local ? !host.reachable : localDown
        if isPanelVisible {
            let nextPanel = buildPanel()
            let changed = nextPanel != panel || nextLoaded != oldLoaded || nextLocalDown != oldLocalDown
            if changed { objectWillChange.send() }
            hasLoadedOnce = nextLoaded
            localDown = nextLocalDown
            if nextPanel != panel {
                panel = nextPanel
                preview.syncAttentionList(panel.attention)
            }
            panelDirty = false
        } else {
            hasLoadedOnce = nextLoaded
            localDown = nextLocalDown
            panelDirty = true
        }
        didReceiveHost(host)
        syncMenuBar()
        if quick.isShown { quick.updateBots(allBots) }
        debugClickIfAsked()
        if host.reachable && !host.isLoading { dropStaleReminders() }
        let events = detector.process(host: host,
                                      pendingUnread: pendingUnreadMarkers(for: host.host),
                                      filteredUnread: filteredUnreadMarkers(for: host.host))
        if notificationsOn {
            for e in events { notifier.post(e) }
        }
        if !events.isEmpty { log("通知：" + events.map(\.title).joined(separator: "；")) }
    }

    /// 关掉「扫描 VPS」时移除远程条目、耗时，并忘掉远程通知基线（重开后第一轮只记基线不误弹通知）。
    func clearRemoteHosts() {
        let removed = Set(hosts.keys.filter(\.isRemote)).union(hostOrder.filter(\.isRemote))
        for h in removed {
            cancelSmartFilterTasks(for: h)
            hosts.removeValue(forKey: h)
            hostTimings.removeValue(forKey: h.key)
            _ = detector.process(host: .unreachable(h, elapsed: 0, error: ""))
        }
        hostOrder.removeAll(where: \.isRemote)
        if !removed.isEmpty { rebuildPanel() }
    }

    private func currentSnapshot(now: Date = Date()) -> MonitorSnapshot {
        let ordered = ([HostRef.local] + hostOrder.filter { $0 != .local }).compactMap { hosts[$0] }
        return MonitorSnapshot(hosts: ordered, takenAt: now)
    }

    private func buildPanel(now: Date = Date()) -> PanelModel {
        PanelModel.build(currentSnapshot(now: now), now: now, archive: archive,
                         answered: replies.answeredKeys, readUnread: readUnread.markers,
                         suppressedUnread: allSuppressedUnreadMarkers(),
                         filtered: visibleFilteredItems())
    }

    func rebuildPanel() {
        if isPanelVisible {
            let nextPanel = buildPanel()
            if nextPanel != panel {
                objectWillChange.send()
                panel = nextPanel
                preview.syncAttentionList(panel.attention)
            }
            panelDirty = false
        } else {
            panelDirty = true
        }
        syncMenuBar()
    }

    private func syncMenuBar() {
        let c: (busy: Int, waiting: Int)
        if !panelDirty {
            c = (panel.working.count + panel.looseWorking.count, panel.attention.count)
        } else {
            c = PanelModel.counts(currentSnapshot(), answered: replies.answeredKeys,
                                  readUnread: readUnread.markers,
                                  suppressedUnread: allSuppressedUnreadMarkers())
        }
        menuBarModel.update(MenuBarStatus.make(loaded: hasLoadedOnce, localDown: localDown,
                                               busy: c.busy, waiting: c.waiting,
                                               showCounts: showMenuBarCounts))
    }

    /// 能派活的所有 bot（本机 + 连得上的远程）。
    var allBots: [BotStatus] {
        ([HostRef.local] + hostOrder.filter { $0 != .local }).compactMap { hosts[$0] }.filter(\.reachable).flatMap(\.bots)
    }

    private func setUpMessaging() {
        replies.onAnsweredChange = { [weak self] in self?.rebuildPanel() }
        replies.onNotificationResult = { [weak self] e, err, uncertain in
            guard let self else { return }
            if let err {
                let note = NotificationAnswer.failureNote(e, error: err, uncertain: uncertain)
                notifier.postNote(title: note.title, body: note.body)
            } else {
                notifier.postNote(title: "已发给「\(e.target.botName)」", body: "「\(Summary.oneLine(e.answer, max: 60))」")
            }
        }
        replies.onSent = { [weak self] e in
            // 问题答掉了：只在手里真有「稍后提醒」时去通知中心撤掉它。
            guard let self, self.reminderGate.hasReminders else { return }
            let token = self.reminderGate.version
            let answered = self.replies.sentKeys
            self.notifier.pendingReminders { [weak self] pending in
                guard let self else { return }
                let ids = NotificationAnswer.remindersToDrop(pending: pending, answered: answered)
                if !ids.isEmpty { self.notifier.removePending(ids: ids) }
                let dropped = Set(ids)
                let remaining = pending.filter { !$0.keys.isEmpty && !dropped.contains($0.id) }.count
                self.reminderGate.finishCheck(remainingItemReminders: remaining, token: token)
            }
        }
        notifier.onReply = { [weak self] reply, text in
            Task { @MainActor in self?.answerFromNotification(reply, text) }
        }
        quick.onLateNotice = { [weak self] title, body in
            self?.notifier.postNote(title: title, body: body)
        }
        quick.onOpen = { [weak self] in self?.jump($0) }
        preview.onMarkRead = { [weak self] a in self?.markUnreadRead(a) }
        preview.onReply = { [weak self] a, text in self?.openQuickDispatchForReply(a, replyText: text) }
    }

    /// 通知上选了选项或写了回复：先核对问题还在当前的等你拍板里，再直接发（不倒数）。
    /// 和面板共用同一个回答标识，两边不会各发一次。
    private func answerFromNotification(_ reply: NotificationReply, _ text: String) {
        let host = reply.target.host
        let open: [NeedsYouItem]? = hosts[host].flatMap { $0.reachable && !$0.isLoading ? $0.needsYou : nil }
        let stale = hosts[host]?.staleItemBots ?? []
        switch NotificationAnswer.plan(reply, text: text, openItems: open, staleBots: stale, freshId: UUID().uuidString) {
        case .skip(let note):
            log("通知上的回答没发：\(note)")
            notifier.postNote(title: "没有发给「\(reply.target.botName)」", body: note)
        case .send(let key, let also, let message, let target, let retry):
            if !replies.answer(key: key, answer: text, message: message, target: target, immediately: true,
                               fromNotification: true, alsoAnswers: also, panelRetry: retry) {
                notifier.postNote(title: "没有发给「\(reply.target.botName)」", body: NotificationAnswer.alreadyNote)
            }
        }
    }

    /// 撤掉通知中心里那些问题已经不在等你拍板里的「稍后提醒」（只在手里有提醒且事项集合变了时才查）。
    private func dropStaleReminders() {
        guard reminderGate.hasReminders else { return }
        let loaded = Set(hosts.values.filter { $0.reachable && !$0.isLoading && !$0.isStale }.map(\.host.key))
        let reachable = hosts.values.filter { $0.reachable }
        let open = reachable.flatMap(\.needsYou)
        let staleBots = Set(reachable.flatMap { h in h.staleItemBots.map { "\(h.host.key)|\($0)" } })
        let snapshot = ReminderCheckGate.Snapshot(
            openKeys: Set(open.flatMap { it in (0..<it.askCount).map(it.answerKey) }),
            loadedHosts: loaded,
            staleBots: staleBots)
        guard let token = reminderGate.beginCheck(for: snapshot) else { return }
        notifier.pendingReminders { [weak self] pending in
            guard let self else { return }
            let drop = NotificationAnswer.staleReminders(pending: pending, openItems: open, loadedHosts: loaded,
                                                         staleBots: staleBots)
            if !drop.isEmpty { self.notifier.removePending(ids: drop) }
            let dropped = Set(drop)
            let remaining = pending.filter { !$0.keys.isEmpty && !dropped.contains($0.id) }.count
            self.reminderGate.finishCheck(remainingItemReminders: remaining, token: token)
        }
    }

    /// 快速派活小条：按快捷键或点面板底部「派活」。
    func toggleQuickDispatch() {
        quick.toggle(bots: allBots)
    }

    func openQuickDispatch(offscreen: Bool = false) {
        preview.hideImmediately()
        if offscreen { quick.show(bots: allBots, offscreen: true); return }
        NSApp.keyWindow?.orderOut(nil)
        quick.show(bots: allBots)
    }

    /// 从浮卡点「回复」：收起面板和浮卡，打开快速派活并预选这个机器人和这段对话，复用浮卡已拿到的回复正文。
    func openQuickDispatchForReply(_ attention: PanelModel.Attention, replyText: String? = nil, offscreen: Bool = false) {
        preview.hideImmediately()
        let fallback = attention.kind == .needsYou ? (attention.title ?? "拍板对话") : "未读对话"
        let quote = resolveReplyQuote(for: attention, loadedText: replyText)
        let preselect = QuickDispatchPreselect(host: attention.host, botName: attention.botName,
                                               sessionId: attention.replySessionId, fallbackTitle: fallback,
                                               replyQuote: quote)
        if offscreen { quick.show(bots: allBots, preselect: preselect, offscreen: true); return }
        NSApp.keyWindow?.orderOut(nil)
        for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("MenuBarExtraWindow") {
            w.orderOut(nil)
        }
        quick.show(bots: allBots, preselect: preselect)
    }

    private func resolveReplyQuote(for attention: PanelModel.Attention, loadedText: String?) -> String? {
        let bot = allBots.first { $0.name == attention.botName && $0.host == attention.host }
        let candidates: [String?] = [
            loadedText, attention.kind == .needsYou ? attention.item?.fullText : nil,
            attention.summary, bot?.unreadSummary, bot?.lastSaid
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    /// 归档：把一个忙完的 bot 从「最近刚忙完」里收起来。只记在本机，不动 Orca；它有新动静会自动回来。
    func archiveBot(_ bot: BotStatus) {
        archive.archive(bot)
        rebuildPanel()
        log("归档收起「\(bot.name)」")
    }

    /// 把归档的 bot 放回列表。
    func restoreBot(_ bot: BotStatus) {
        archive.restore(bot)
        rebuildPanel()
        log("放回「\(bot.name)」")
    }

    /// 标为已读：把一张「有未读回复」卡片当前列出的未读对话在本机收起。不动 Orca；同一对话有新回复会再出现。
    func markUnreadRead(_ attention: PanelModel.Attention) {
        guard attention.kind == .unread, !attention.unreadMarkers.isEmpty else { return }
        readUnread.markRead(host: attention.host, markers: attention.unreadMarkers)
        rebuildPanel()
        log("标为已读「\(attention.botName)」（\(attention.unreadMarkers.count) 段）")
    }

    /// 调试用的假数据状态下，不读也不写真实的归档记录。
    private static var isDebugState: Bool { CommandLine.arguments.contains { $0.hasPrefix("--debug-state=") } }

    /// 调试：启动参数 `--debug-click=<bot 名>` 时，数据到齐后模拟点一下面板里这个 bot 的第一条，走和点击完全相同的跳转。
    private var debugClicked = false
    private func debugClickIfAsked() {
        guard !debugClicked,
              let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--debug-click=") }) else { return }
        let name = String(arg.dropFirst("--debug-click=".count))
        let p = panelDirty ? buildPanel() : panel
        let target = p.attention.first { $0.botName == name }?.jump
            ?? (p.working + p.recent + p.older).first { $0.name == name }?.jump
        guard let target else { return }
        debugClicked = true
        log("调试点击「\(name)」→ \(target)")
        jump(target)
    }

    /// 调试：停掉真实读取，直接摆出给定的状态（`--debug-state=`，截图特殊状态用）。
    private(set) var debugFrozen = false
    func debugFreeze(hosts: [HostSnapshot], loaded: Bool) {
        debugFrozen = true
        wakeTask?.cancel()
        wakeTask = nil
        fileWatcher?.stop()
        self.hosts = Dictionary(uniqueKeysWithValues: hosts.map { ($0.host, $0) })
        hostOrder = hosts.map(\.host)
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--debug-archive=") }) {
            for name in arg.dropFirst("--debug-archive=".count).split(separator: ",") {
                hosts.flatMap(\.bots).filter { $0.name == name }.forEach { archive.archive($0) }
            }
        }
        objectWillChange.send()
        panel = buildPanel()
        panelDirty = false
        hasLoadedOnce = loaded
        localDown = hosts.first { $0.host == .local }?.reachable == false
        lastRefresh = loaded ? Date() : nil
        syncMenuBar()
    }

    /// 只把 Orca 切到前台。
    func openOrca() { jump(.appOnly) }

    func jump(_ target: JumpTarget) {
        preview.hideImmediately()
        NSApp.keyWindow?.orderOut(nil)
        Task.detached { await Navigator.jump(target) }
    }

    private func log(_ s: String) { AppLog.info(s) }
}

/// 运行日志：写到系统日志（`log show --predicate 'subsystem == "local.orca-bot-monitor"'` 可查）和标准错误。
enum AppLog {
    private static let logger = Logger(subsystem: "local.orca-bot-monitor", category: "app")
    static func info(_ s: String) {
        logger.info("\(s, privacy: .public)")
        FileHandle.standardError.write(("[OrcaBotMonitor] " + s + "\n").data(using: .utf8)!)
    }
}
