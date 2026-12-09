import SwiftUI
import AppKit
import OrcaMonitorCore

/// 下拉面板：抬头（徽标 + 一句现状 + 齿轮）/ 等你的暖色卡片 → 正在干活 → 最近刚忙完 / 底部刷新状态和「打开 Orca」。
struct PanelView: View {
    @ObservedObject var store: MonitorStore
    @StateObject private var login = LoginItemModel()
    @State private var showOlder = false
    @State private var showArchived = DebugFlags.expandArchived
    @State private var showFiltered = DebugFlags.expandFiltered
    /// 仅在面板可见时按 30 秒推进的当前时间（不拆分支，避免关面板重建子视图清掉草稿）。
    @State private var tick = Date()
    /// 展开了「拍板」的卡片。
    @State private var expanded: Set<String>
    @ObservedObject private var hotKeys: HotKeySettings
    @ObservedObject private var captureHotKey: CaptureHotKeyController

    init(store: MonitorStore, initialExpanded: Set<String> = DebugFlags.expandCards ? ["*"] : []) {
        self.store = store
        _expanded = State(initialValue: initialExpanded)
        _hotKeys = ObservedObject(wrappedValue: store.hotKeys)
        _captureHotKey = ObservedObject(wrappedValue: store.captureHotKey)
    }

    var body: some View {
        PanelLayout(maxListHeight: PanelSize.screenListCap) {
            header
        } content: {
            panelContent(now: max(tick, store.panelNow))
                .task(id: store.isPanelVisible) {
                    guard store.isPanelVisible else { return }
                    tick = Date()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(30), tolerance: .seconds(2))
                        guard !Task.isCancelled else { break }
                        tick = Date()
                    }
                }
        } footer: {
            FooterView(store: store)
        }
        .background(Theme.background)
        .background(PanelShortcuts(store: store))
        .background(PanelWindowObserver { visible in
            store.setPanelVisible(visible)
            if visible {
                store.notifier.recheck()
                login.sync()
            }
        })
        .onAppear {
            store.notifier.recheck()
            login.sync()
        }
    }

    private func panelContent(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            notices
            listBody(now: now)
        }
        .padding(.horizontal, Theme.gutter).padding(.bottom, 18)
    }

    private var header: some View {
        HStack(spacing: 13) {
            AppBadge()
            VStack(alignment: .leading, spacing: 3) {
                Text("Orca 助手动态").font(.system(size: 21, weight: .bold)).foregroundStyle(Theme.ink)
                Text(HeaderSummary.text(loaded: store.hasLoadedOnce, localDown: store.localDown,
                                        busy: store.panel.working.count + store.panel.looseWorking.count,
                                        waiting: store.panel.attention.count))
                    .font(.system(size: 13)).foregroundStyle(Theme.ink2)
            }
            Spacer()
            SettingsMenu(store: store, login: login, hotKeys: store.hotKeys, captureHotKey: store.captureHotKey, smartFilter: store.smartFilter, alertSounds: store.alertSounds)
        }
        .padding(.horizontal, Theme.gutter).padding(.top, 18).padding(.bottom, 16)
    }

    // MARK: 提示条

    @ViewBuilder private var notices: some View {
        let hostNotices = PanelNotice.forHosts(store.panel.unreachableNotes)
            .filter { store.isPanelVisible || $0.kind != .loading }
        let hasAny = !hostNotices.isEmpty || !store.scanVPS || store.notificationsBlockedBySystem
            || login.note != nil || hotKeys.problem != nil || captureHotKey.problem != nil
        if hasAny {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(hostNotices) { NoticeRow(notice: $0) }
                if !store.scanVPS { NoticeRow(notice: .vpsScanOff) }
                if store.notificationsBlockedBySystem {
                    NoticeRow(notice: PanelNotice(kind: .warning, text: "系统还没允许本工具弹通知"),
                              actionTitle: "去打开") { Notifier.openSystemSettings() }
                }
                if let note = login.note { NoticeRow(notice: PanelNotice(kind: .warning, text: note)) }
                if let p = hotKeys.problem {
                    NoticeRow(notice: PanelNotice(kind: .warning, text: p), actionTitle: "换一个") { store.recorder.show() }
                }
                if let cp = captureHotKey.problem {
                    NoticeRow(notice: PanelNotice(kind: .warning, text: cp))
                }
            }
            .padding(.bottom, 12)
        }
    }

    // MARK: 列表主体

    @ViewBuilder private func listBody(now: Date) -> some View {
        let p = store.panel
        let nothing = p.attention.isEmpty && p.working.isEmpty && p.looseWorking.isEmpty
            && p.recent.isEmpty && p.older.isEmpty && p.archived.isEmpty
        if nothing {
            switch EmptyKind.decide(loaded: store.hasLoadedOnce, localDown: store.localDown,
                                    hasHostNotices: !p.unreachableNotes.isEmpty) {
            case .loading:
                BigState(symbol: store.isPanelVisible ? nil : "ellipsis", title: "正在读取…", subtitle: "第一次读取要几秒钟")
            case .localDown:
                BigState(symbol: "moon.zzz", title: "暂时看不到 bot 的状态",
                         subtitle: "打开 Orca 后，这里会自动恢复。", actionTitle: "打开 Orca") { store.openOrca() }
            case .partial:
                BigState(symbol: "circle.dashed", title: "已读到的部分没什么事",
                         subtitle: "还有机器没读到（见上面的提示），读到后会自动补上。")
            case .calm:
                BigState(symbol: "checkmark.circle", title: "现在没什么事",
                         subtitle: "没有要你拍板的，也没有 bot 在干活。")
            }
            if !p.filtered.isEmpty {
                FilteredUnreadSection(items: p.filtered, now: now, expanded: $showFiltered) { store.jump($0.jump) }
            }
        } else {
            attentionSection(p)
            if !p.filtered.isEmpty {
                FilteredUnreadSection(items: p.filtered, now: now, expanded: $showFiltered,
                                      topPadding: p.attention.isEmpty ? 0 : 8) { store.jump($0.jump) }
            }
            workingSection(p, now: now)
            recentSection(p, now: now)
        }
    }

    /// 等你拍板 · 有未读：没有就整块不出现（抬头那句已经说了「没有要你处理的事」）。
    @ViewBuilder private func attentionSection(_ p: PanelModel) -> some View {
        if !p.attention.isEmpty {
            VStack(spacing: 8) {
                ForEach(p.attention) { a in
                    AttentionCard(item: a, replies: store.replies,
                                  expanded: expanded.contains(a.id) || expanded.contains("*"),
                                  active: store.isPanelVisible,
                                  toggle: { toggleCard(a.id) },
                                  markRead: (a.kind == .unread && !a.unreadMarkers.isEmpty) ? {
                                      store.preview.hideImmediately()
                                      withAnimation(.easeOut(duration: 0.18)) { store.markUnreadRead(a) }
                                  } : nil,
                                  onHoverCard: { inside, rect, win in
                                      store.preview.cardHover(a, hovering: inside, cardRect: rect, window: win)
                                  }) { store.jump(a.jump) }
                }
            }
        }
    }

    private func toggleCard(_ id: String) {
        store.preview.hideImmediately()
        withAnimation(.easeOut(duration: 0.18)) {
            if expanded.contains(id) || expanded.contains("*") {
                expanded.remove(id); expanded.remove("*")
            } else {
                expanded.insert(id)
            }
        }
    }

    @ViewBuilder private func workingSection(_ p: PanelModel, now: Date) -> some View {
        SectionHeader(symbol: "waveform.path.ecg", title: "正在干活", count: p.working.count + p.looseWorking.count)
        if p.working.isEmpty && p.looseWorking.isEmpty {
            EmptyHint(text: "大家都歇着")
        } else {
            PanelCard {
                ForEach(Array(p.working.enumerated()), id: \.element.id) { i, bot in
                    if i > 0 { RowDivider() }
                    WorkingBotRow(bot: bot, now: now) { store.jump(bot.busyJump) }
                    let workers = bot.workingWorkers
                    ForEach(Array(workers.enumerated()), id: \.element.id) { j, w in
                        WorkerRow(worker: w, now: now, isLast: j == workers.count - 1) { store.jump(w.jump) }
                    }
                }
                ForEach(Array(p.looseWorking.enumerated()), id: \.element.id) { i, w in
                    if i > 0 || !p.working.isEmpty { RowDivider() }
                    WorkerRow(worker: w, now: now, nested: false) { store.jump(w.jump) }
                }
            }
        }
    }

    @ViewBuilder private func recentSection(_ p: PanelModel, now: Date) -> some View {
        SectionHeader(symbol: "clock.arrow.circlepath", title: "最近刚忙完", count: p.recent.count)
        if p.recent.isEmpty && p.older.isEmpty && p.archived.isEmpty {
            EmptyHint(text: "24 小时内没有忙完的")
        } else {
            PanelCard {
                ForEach(Array(p.recent.enumerated()), id: \.element.id) { i, bot in
                    if i > 0 { RowDivider() }
                    idleRow(bot, now: now)
                }
                if !p.older.isEmpty {
                    if !p.recent.isEmpty { RowDivider() }
                    FoldRow(title: "更早 · \(p.older.count) 个超过一天没动", expanded: showOlder) { showOlder.toggle() }
                    if showOlder {
                        ForEach(p.older) { bot in
                            RowDivider()
                            idleRow(bot, now: now)
                        }
                    }
                }
                if !p.archived.isEmpty {
                    if !p.recent.isEmpty || !p.older.isEmpty { RowDivider() }
                    FoldRow(title: "已归档 · \(p.archived.count) 个", expanded: showArchived) { showArchived.toggle() }
                    if showArchived {
                        ForEach(p.archived) { bot in
                            RowDivider()
                            idleRow(bot, now: now, archived: true)
                        }
                    }
                }
            }
        }
    }

    private func idleRow(_ bot: BotStatus, now: Date, archived: Bool = false) -> some View {
        IdleBotRow(bot: bot, now: now, archived: archived) { store.jump(bot.jump) } toggleArchive: {
            withAnimation(.easeOut(duration: 0.18)) {
                if archived { store.restoreBot(bot) } else { store.archiveBot(bot) }
            }
        }
    }
}

/// 抬头标题下面那一句现状。守卫：`Tests/OrcaBotMonitorTests/MenuBarStatusTests.swift`。
enum HeaderSummary {
    static func text(loaded: Bool, localDown: Bool, busy: Int, waiting: Int) -> String {
        if !loaded { return "正在读取…" }
        if localDown { return "暂时连不上本机的 Orca" }
        if waiting > 0 { return "\(waiting) 项待你处理" }
        if busy > 0 { return "没有要你处理的事 · \(busy) 个在干活" }
        return "没有要你处理的事"
    }
}

/// 监听面板所在 NSWindow 的真实显隐：MenuBarExtra(.window) 关闭后不销毁视图、也不保证触发 onDisappear，
/// 直接看窗口自己的 isVisible 才能第一时间暂停隐藏面板的刷新和动画。
/// 普通窗口（如 `--debug-window` 含不上屏截图 `--debug-shot`）始终视为可见。
struct PanelWindowObserver: NSViewRepresentable {
    let onVisibilityChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let v = ObserverView()
        v.onVisibilityChange = onVisibilityChange
        return v
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onVisibilityChange = onVisibilityChange
    }

    final class ObserverView: NSView {
        var onVisibilityChange: (@MainActor (Bool) -> Void)?
        private var visibleKVO: NSKeyValueObservation?
        private var tokens: [NSObjectProtocol] = []
        private var lastReported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tearDown()
            guard let window else {
                reportAsync(false)
                return
            }
            let isMenuBarWindow = String(describing: type(of: window)).contains("MenuBarExtraWindow")
            guard isMenuBarWindow else {
                reportAsync(true)
                return
            }
            visibleKVO = window.observe(\.isVisible, options: [.new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.report(w.isVisible) }
            }
            let nc = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                tokens.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let w = self.window else { return }
                        self.report(w.isVisible)
                    }
                })
            }
            tokens.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window else { return }
                    self.report(w.isVisible && w.occlusionState.contains(.visible))
                }
            })
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window else { return }
                    self.report(w.isVisible)
                }
            }
        }

        private func reportAsync(_ visible: Bool) {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.report(visible) }
            }
        }

        @MainActor
        private func report(_ visible: Bool) {
            guard lastReported != visible else { return }
            lastReported = visible
            onVisibilityChange?(visible)
        }

        private func tearDown() {
            visibleKVO?.invalidate()
            visibleKVO = nil
            for t in tokens { NotificationCenter.default.removeObserver(t) }
            tokens.removeAll()
        }

        deinit { tearDown() }
    }
}
