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
    func height(_ h: CGFloat) { c?.contentHeightChanged(h) }
    var busyCount: Int { c?.model.state.busy.count ?? 0 }
    var undoDelay: TimeInterval { c?.replies.undoDelay ?? 3 }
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

    var body: some View {
        let st = model.state
        let shape = IslandShape(external: ui.isExternal, expanded: ui.expanded, banner: ui.mode == .decision && !ui.expanded)
        ZStack(alignment: .top) {
            shape.fill(bodyFill(ui.mode))
            shape.strokeBorder(edge(ui.mode), lineWidth: 1)
            VStack(spacing: 0) {
                IslandWings(state: st, ui: ui)
                if ui.mode == .decision && !ui.expanded, let p = ui.page { IslandBanner(text: p.questionText) }
                if ui.expanded { expandedBody(st) }
            }
            .frame(width: max(1, ui.contentWidth))
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { Color.clear.preference(key: IslandHeightKey.self, value: $0.size.height) })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        .onPreferenceChange(IslandHeightKey.self) { h in MainActor.assumeIsolated { act.height(h) } }
        .animation(ui.reduceMotion ? .easeInOut(duration: 0.15) : nil, value: ui.expanded)
    }

    @ViewBuilder private func expandedBody(_ st: NotchIsland) -> some View {
        Group {
            if let p = ui.page, ui.mode != .busy {
                if p.isDecision {
                    IslandDecisionCard(page: p, ui: ui, replies: replies, act: act)
                } else {
                    IslandUnreadCard(page: p, ui: ui, act: act)
                }
            } else {
                IslandBusyCard(busy: st.busy, act: act)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
        .padding(.horizontal, 6).padding(.bottom, 6)
        .transition(.opacity)
    }

    private func bodyFill(_ m: NotchIsland.Mode) -> AnyShapeStyle {
        m == .decision ? AnyShapeStyle(LinearGradient(colors: [Theme.islandUrgentTop, Theme.islandUrgentBottom],
                                                      startPoint: .top, endPoint: .bottom))
                       : AnyShapeStyle(Theme.islandBlack)
    }

    private func edge(_ m: NotchIsland.Mode) -> Color {
        switch m {
        case .decision: return Theme.islandUrgentEdge
        case .unread: return Theme.islandUnreadEdge
        default: return ui.isExternal || ui.expanded ? Theme.islandCapsuleEdge : .clear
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
        if external {
            let radius = expanded ? 18 : (banner ? 16 : min(13, r.height / 2))
            return Path(roundedRect: r, cornerRadius: radius, style: .continuous)
        }
        let radius: CGFloat = expanded ? 18 : 14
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
            var p = Path(OrcaShape.body(in: box))
            p.addPath(Path(OrcaShape.eyePatch(in: box)))
            ctx.fill(p, with: .color(Theme.islandInk), style: FillStyle(eoFill: true))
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
            } else if ui.expanded {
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
        switch ui.mode {
        case .busy where !ui.expanded:
            IslandBusyFlockView(flock: flock)
        case .busy:
            IslandOrca()
            dot(Theme.islandGreen)
            title(state.busy.count > 1 ? "\(state.busy.count) 个在忙" : (state.busy.first?.name ?? ""))
        case .decision:
            IslandOrca()
            dot(Theme.islandRust)
            title("等你拍板")
        case .unread:
            IslandOrca()
            Circle().strokeBorder(Theme.islandRust, lineWidth: 1.6).frame(width: 6.5, height: 6.5)
            title("\(max(state.unreadChatCount, 1)) 条未读")
        case .justDone:
            IslandOrca()
            Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.islandGreen)
            title(state.justDone ?? "")
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder private var right: some View {
        switch ui.mode {
        case .busy:
            if ui.expanded, let first = state.busy.first {
                sub(state.busy.count > 1 ? "\(first.name) · \(IslandText.busyLong(first.minutes).replacingOccurrences(of: "忙了 ", with: ""))"
                                         : IslandText.busyLong(first.minutes))
            } else {
                sub(IslandText.busyWing(state.busy))
            }
        case .decision, .unread:
            sub((ui.page ?? state.pages.first)?.attention.botName ?? "")
            if ui.resolved.total > 1, let i = ui.resolved.index {
                Text(IslandText.badge(i, ui.resolved.total))
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.islandBadgeInk)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.islandBadgeFill))
                    .fixedSize()
            }
        case .justDone:
            sub("刚忙完")
        case .hidden:
            EmptyView()
        }
    }

    private func dot(_ c: Color) -> some View { Circle().fill(c).frame(width: 6.5, height: 6.5) }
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
                Circle().fill(Theme.islandGreen)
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
