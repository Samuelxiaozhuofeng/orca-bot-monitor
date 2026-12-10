import SwiftUI
import AppKit
import OrcaMonitorCore

/// 视图点按钮时调回控制器（弱引用，避免窗口 ↔ 控制器互相持有）。
@MainActor
struct IslandViewActions {
    weak var c: NotchIslandController?
    init(_ c: NotchIslandController) { self.c = c }

    func choose(_ label: String) { c?.choose(label) }
    func undo() { c?.undo() }
    func retry() { c?.retry() }
    func toggleInput() { c?.toggleInput() }
    func submit() { c?.submitDraft() }
    func next() { c?.next() }
    func previous() { c?.previous() }
    func open(_ t: JumpTarget) { c?.open(t) }
    func markRead(_ p: NotchIsland.Page) { c?.markRead(p) }
    func reply(_ p: NotchIsland.Page) { c?.reply(p) }
    func snoozeDecision() { c?.snoozeCurrentDecision() }
    func selectTab(_ t: NotchIsland.Tab) { c?.selectTab(t) }
    func toggleBusyRow(_ id: String) { c?.toggleBusyRow(id) }
    func toggleRecentRow(_ id: String) { c?.toggleRecentRow(id) }
    func dismissJustDone() { c?.dismissJustDone() }
    func focusReplyInput(_ key: String) { c?.focusReplyInput(key) }
    func updateReplyDraft(_ text: String, for key: String) { c?.updateReplyDraft(text, for: key) }
    func submitReply(_ target: IslandReplyTarget) { _ = c?.submitReply(target) }
    func setAcceptMode(_ mode: IslandAcceptMode?, for target: IslandReplyTarget) { c?.setAcceptMode(mode, for: target) }
    func submitAcceptQuick(_ target: IslandReplyTarget, _ text: String) { _ = c?.submitAcceptQuick(target, text: text) }
    func submitAcceptComposer(_ target: IslandReplyTarget) { _ = c?.submitAcceptComposer(target) }
    func openQuickLook(_ paths: [String], _ index: Int) { _ = c?.openQuickLook(paths: paths, startAt: index) }
    func openReader(title: String, markdown: String) { IslandReaderWindow.shared.show(title: title, markdown: markdown) }
    func undoReply(_ key: String) { c?.undoReply(key) }
    func retryReply(_ key: String) { c?.retryReply(key) }
    func height(_ h: CGFloat) { c?.contentHeightChanged(h) }
    var busyCount: Int { c?.model.state.busy.count ?? 0 }
    var undoDelay: TimeInterval { c?.replies.undoDelay ?? 3 }
    var replyUndoDelay: TimeInterval { c?.replyUndoDelay ?? 3 }
}

private struct IslandHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 岛的整体：纯黑岛体（等你拍板时黑底带克制锈红光边）+ 两翼 + 一句话条 / 展开卡。
/// 内容按目标宽度排版、顶端对齐，窗口改尺寸时只是露出 / 收起，不会边改边重排。
struct NotchIslandRoot: View {
    @ObservedObject var model: NotchIslandModel
    @ObservedObject var ui: IslandUIState
    let replies: ReplyCenter
    let act: IslandViewActions
    let dispatch: IslandDispatchState

    var body: some View {
        let st = model.state
        let isDrop = ui.dropPreview != nil
        let visualMode: NotchIsland.Mode = isDrop ? .busy : (ui.expanded ? expandedVisualMode(ui.activeTab) : ui.mode)
        let shape = IslandShape(external: ui.isExternal, expanded: ui.expanded || isDrop,
                                banner: !isDrop && ui.mode == .decision && !ui.expanded)
        ZStack(alignment: .top) {
            if let lip = Theme.islandLip {
                // 暖色主题：底下露一道深一点的边，岛体看起来有厚度。
                shape.fill(lip)
                shape.fill(Theme.islandBody(urgent: visualMode == .decision)).padding(.bottom, 2.5)
            } else {
                shape.fill(Theme.islandBody(urgent: visualMode == .decision))
            }
            shape.strokeBorder(edge(visualMode), lineWidth: 1)
            VStack(spacing: 0) {
                IslandWings(state: st, ui: ui)
                if let drop = ui.dropPreview {
                    IslandDropZoneView(preview: drop, targetBotName: dispatch.model.current?.name)
                } else {
                    if ui.mode == .decision && !ui.expanded, let p = ui.decisionResolved.page { IslandBanner(text: p.questionText) }
                    if ui.expanded { expandedBody(st) }
                }
            }
            .frame(width: max(1, ui.contentWidth))
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { Color.clear.preference(key: IslandHeightKey.self, value: $0.size.height) })
            if ui.theme == .pixel { IslandScanlines() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        .fontDesign(ui.theme.fontDesign)
        .id(ui.theme)
        .onPreferenceChange(IslandHeightKey.self) { h in MainActor.assumeIsolated { act.height(h) } }
        .animation(ui.reduceMotion ? .easeInOut(duration: 0.15) : nil, value: ui.expanded)
    }

    private func expandedVisualMode(_ tab: NotchIsland.Tab) -> NotchIsland.Mode {
        switch tab {
        case .decision: return .decision
        case .unread: return .unread
        case .busy: return .busy
        case .recent: return .justDone
        case .dispatch: return .busy
        }
    }

    @ViewBuilder private func expandedBody(_ st: NotchIsland) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if ui.home {
                // 空闲主页卡：上面派活（不带底部键位行），下面「最近刚忙完」（复用刚忙完页签那套，点一行原地接话）。
                IslandDispatchPane(state: dispatch, ui: ui, act: act, compact: true)
                Rectangle().fill(Theme.cCardStroke).frame(height: 1).padding(.vertical, 9)
                IslandRecentCard(state: st, ui: ui, act: act)
            } else {
            IslandTopTabs(
                state: st,
                activeTab: ui.activeTab,
                decisionCountOverride: ui.decisionResolved.orphaned ? 1 : 0,
                unreadCountOverride: ui.unreadResolved.orphaned ? 1 : 0,
                onSelect: { act.selectTab($0) }
            )
            Group {
                switch ui.activeTab {
                case .dispatch:
                    IslandDispatchPane(state: dispatch, ui: ui, act: act, compact: false)
                case .decision:
                    if let p = ui.decisionResolved.page {
                        IslandDecisionCard(page: p, ui: ui, replies: replies, act: act)
                    } else if let p = ui.unreadResolved.page {
                        IslandUnreadCard(page: p, ui: ui, act: act)
                    } else if !st.busy.isEmpty {
                        IslandBusyCard(busy: st.busy, ui: ui, act: act)
                    } else {
                        IslandRecentCard(state: st, ui: ui, act: act)
                    }
                case .unread:
                    if let p = ui.unreadResolved.page {
                        IslandUnreadCard(page: p, ui: ui, act: act)
                    } else {
                        IslandRecentCard(state: st, ui: ui, act: act)
                    }
                case .busy:
                    IslandBusyCard(busy: st.busy, ui: ui, act: act)
                case .recent:
                    IslandRecentCard(state: st, ui: ui, act: act)
                }
            }
            .id(ui.activeTab)
            .transition(.opacity)
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(13), style: .continuous).fill(Theme.islandCardBackground))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(13), style: .continuous).strokeBorder(Theme.cCardStroke, lineWidth: 1))
        .padding(.horizontal, 6).padding(.bottom, 6)
        .transition(.opacity)
    }

    private func edge(_ m: NotchIsland.Mode) -> Color {
        switch m {
        case .decision: return Theme.islandUrgentEdge
        case .unread: return Theme.islandUnreadEdge
        default: return Theme.islandAlwaysEdged || ui.isExternal || ui.expanded || ui.dropPreview != nil ? Theme.islandCapsuleEdge : .clear
        }
    }
}

/// 刘海屏：顶边齐平、只圆下面两个角；外接屏：独立圆角胶囊。
struct IslandShape: InsettableShape {
    var external: Bool
    var expanded: Bool
    var banner: Bool
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let theme = IslandTheme.current
        if external {
            let radius = theme == .pixel ? 0 : (expanded ? theme.shellRadius(expanded: true) : (banner ? 16 : min(13, r.height / 2)))
            return Path(roundedRect: r, cornerRadius: radius, style: .continuous)
        }
        let radius = theme.shellRadius(expanded: expanded)
        return UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
            .path(in: r)
    }

    func inset(by amount: CGFloat) -> IslandShape { var s = self; s.inset += amount; return s }
}

/// 白色小虎鲸（现有品牌剪影）。
struct IslandOrca: View {
    var size: CGFloat = 15
    var body: some View {
        Canvas { ctx, sz in
            let box = CGRect(x: 0, y: -sz.height * 0.06, width: sz.width, height: sz.height)
            let body = OrcaShape.body(in: box), eye = OrcaShape.eyePatch(in: box)
            if IslandTheme.current == .pixel {
                // 像素终端：按 1.5pt 小方格采样剪影，画成像素小虎鲸。
                let cell: CGFloat = 1.25, q = cell / 4
                var p = Path()
                var y = cell / 2
                while y < sz.height {
                    var x = cell / 2
                    while x < sz.width {
                        // 格子中心或四角附近任一点落在身体里就点亮（剪影更饱满）；眼斑按中心留空。
                        let pts = [CGPoint(x: x, y: y), CGPoint(x: x - q, y: y - q), CGPoint(x: x + q, y: y - q),
                                   CGPoint(x: x - q, y: y + q), CGPoint(x: x + q, y: y + q)]
                        if pts.contains(where: { body.contains($0) }), !eye.contains(pts[0]) {
                            p.addRect(CGRect(x: x - cell / 2, y: y - cell / 2, width: cell, height: cell))
                        }
                        x += cell
                    }
                    y += cell
                }
                ctx.fill(p, with: .color(Theme.islandInk))
            } else {
                var p = Path(body)
                p.addPath(Path(eye))
                ctx.fill(p, with: .color(Theme.islandInk), style: FillStyle(eoFill: true))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 两翼：左翼小虎鲸 + 状态点（+ 字），右翼极简进度；中间给刘海留空。未悬停时绝不放大。
/// 收起态「正在干活」左翼并排画在忙机器人与工人虎鲸群 + 单个静止绿点，其余模式与展开态不变。
struct IslandWings: View {
    let state: NotchIsland
    @ObservedObject var ui: IslandUIState

    var body: some View {
        let layout = IslandGeometry.collapsedLayout(ui.mode, busy: state.busy, screen: ui.screen)
        Group {
            if ui.isExternal {
                HStack(spacing: 0) {
                    HStack(spacing: 6) { left(layout.flock) }
                        .layoutPriority(1)
                    Spacer(minLength: IslandGeometry.notchGap(ui.screen))
                    HStack(spacing: 6) { right }
                }
                .padding(.horizontal, IslandGeometry.externalPadding)
            } else if ui.expanded || ui.dropPreview != nil {
                HStack(spacing: 0) {
                    HStack(spacing: 6) { left(layout.flock) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: IslandGeometry.notchGap(ui.screen))
                    HStack(spacing: 6) { right }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, IslandGeometry.wingPadding)
            } else {
                HStack(spacing: 0) {
                    HStack(spacing: 6) { left(layout.flock) }
                        .padding(.leading, IslandGeometry.wingPadding)
                        .frame(width: max(0, layout.leftWing - 2), alignment: .leading)
                    Color.clear.frame(width: IslandGeometry.notchGap(ui.screen))
                    HStack(spacing: 6) { right }
                        .padding(.trailing, IslandGeometry.wingPadding)
                        .frame(width: max(0, layout.rightWing - 2), alignment: .trailing)
                }
            }
        }
        .lineLimit(1)
        .frame(height: IslandGeometry.wingsHeight(ui.screen))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func left(_ flock: IslandBusyFlock) -> some View {
        if ui.dropPreview != nil {
            if !state.busy.isEmpty {
                dot(Theme.islandGreen)
                title("\(state.busy.count) 在忙")
            } else {
                IslandOrca()
                title("Orca 助手")
            }
        } else if ui.expanded {
            IslandOrca()
            switch ui.activeTab {
            case .decision:
                dot(Theme.islandRust)
                title("等你拍板")
            case .unread:
                IslandDot().strokeBorder(Theme.islandRust, lineWidth: 1.6).frame(width: 6.5, height: 6.5)
                title("未读回复")
            case .busy:
                dot(Theme.islandGreen)
                title(state.busy.count > 1 ? "\(state.busy.count) 个在忙" : (state.busy.first?.name ?? "正在干活"))
            case .recent:
                title("最近刚忙完")
            case .dispatch:
                title(ui.home ? "Orca 助手" : "快速派活")
            }
        } else {
            switch ui.mode {
            case .busy:
                IslandBusyFlockView(flock: flock)
            case .decision:
                IslandOrca()
                dot(Theme.islandRust)
                title("等你拍板")
            case .unread:
                IslandOrca()
                IslandDot().strokeBorder(Theme.islandRust, lineWidth: 1.6).frame(width: 6.5, height: 6.5)
                title("\(max(state.unreadChatCount, 1)) 条未读")
            case .justDone:
                IslandOrca()
                Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.islandGreen)
                title(state.justDone ?? "")
            case .hidden:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var right: some View {
        if ui.dropPreview != nil {
            sub("丢给虎鲸")
        } else if ui.expanded {
            if ui.hasKeyboard {
                Text("键盘已接管 · Esc 收起")
                    .font(.system(size: 10)).foregroundStyle(Theme.islandInk2)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: Theme.r(5)).fill(Theme.islandKbdPillFill))
                    .fixedSize()
            } else {
                sub("点输入框打字")
            }
        } else {
            switch ui.mode {
            case .busy:
                sub(IslandText.busyWing(state.busy))
            case .decision:
                sub((ui.decisionResolved.page ?? state.decisionPages.first)?.attention.botName ?? "")
                if ui.decisionResolved.total > 1, let i = ui.decisionResolved.index {
                    badge(i, ui.decisionResolved.total)
                }
            case .unread:
                sub((ui.unreadResolved.page ?? state.unreadPages.first)?.attention.botName ?? "")
                if ui.unreadResolved.total > 1, let i = ui.unreadResolved.index {
                    badge(i, ui.unreadResolved.total)
                }
            case .justDone:
                sub("刚忙完")
            case .hidden:
                EmptyView()
            }
        }
    }

    private func badge(_ i: Int, _ total: Int) -> some View {
        Text(IslandText.badge(i, total))
            .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.islandBadgeInk)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(IslandPill().fill(Theme.islandBadgeFill))
            .fixedSize()
    }

    private func dot(_ c: Color) -> some View { IslandDot().fill(c).frame(width: 6.5, height: 6.5) }
    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.islandInk).truncationMode(.tail)
    }
    private func sub(_ s: String) -> some View {
        Text(s).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.islandInk2).truncationMode(.tail)
    }
}

/// 收起态「正在干活」左翼的静止虎鲸群（只按 Core 算好的结果画）。
struct IslandBusyFlockView: View {
    let flock: IslandBusyFlock

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(flock.items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Spacer().frame(width: item.attached ? IslandBusyFlock.workerGap : IslandBusyFlock.groupGap)
                }
                let isWorker = item.kind == .worker
                IslandOrca(size: isWorker ? IslandBusyFlock.workerSize : IslandBusyFlock.botSize)
                    .offset(y: isWorker ? 1.5 : 0)
            }
            if flock.overflow > 0 {
                if !flock.items.isEmpty {
                    Spacer().frame(width: IslandBusyFlock.overflowGap)
                }
                Text("+\(flock.overflow)")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Theme.islandInk2)
                    .fixedSize()
            }
            if !flock.items.isEmpty || flock.overflow > 0 {
                Spacer().frame(width: IslandBusyFlock.dotGap)
                IslandDot().fill(Theme.islandGreen)
                    .frame(width: IslandBusyFlock.dotSize, height: IslandBusyFlock.dotSize)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 刘海正下方一行摘要（等你拍板、未展开时）。
struct IslandBanner: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Text(Summary.oneLine(text, max: 80)).font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.islandBannerInk).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Text("移上来拍板").font(.system(size: 11)).foregroundStyle(Theme.islandBannerHint).fixedSize()
        }
        .padding(.horizontal, 14).padding(.bottom, 2)
        .frame(height: IslandGeometry.bannerHeight)
        .overlay(alignment: .top) { Rectangle().fill(Theme.islandBannerLine).frame(height: 1) }
    }
}
