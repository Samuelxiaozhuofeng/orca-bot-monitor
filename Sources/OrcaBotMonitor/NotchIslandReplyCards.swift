import SwiftUI
import OrcaMonitorCore

/// 展开卡：未读回复就地验收（Markdown 正文 + 交付截图缩略图 + 三按钮 + 默认收起的输入框）。
struct IslandUnreadCard: View {
    let page: NotchIsland.Page
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    var body: some View {
        let target = IslandReplyTarget.forUnread(page)
        let content = ui.unreadContent[IslandUIState.unreadKey(page)] ?? .loading(fallback: page.attention.summary)
        VStack(alignment: .leading, spacing: 7) {
            IslandCardHeader(resolved: ui.unreadResolved, act: act, trailingText: TimeText.ago(page.attention.updatedAt)) {
                Text(page.attention.botName).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.cInk).lineLimit(1)
                if page.attention.host.isRemote {
                    IslandVPSBadge()
                }
                Text("· \(page.attention.displayChatTitle)")
                    .font(.system(size: 12)).foregroundStyle(Theme.cInk2).lineLimit(1).truncationMode(.tail)
            }

            IslandAcceptCardBody(
                target: target,
                content: content,
                isUnread: true,
                ui: ui,
                act: act
            )

            HStack(spacing: 8) {
                Button("标为已读") { act.markRead(page) }
                    .buttonStyle(IslandTextButton())
                    .disabled(ui.replySends[target.draftKey]?.isInFlight == true)
                Spacer(minLength: 4)
                Button("在 Orca 打开 ↗") { act.open(page.attention.jump) }.buttonStyle(IslandTextButton(primary: true))
            }
        }
    }
}

/// 展开卡：正在干活的机器人（点机器人整行原地展开输入框追加一句话，不直接给工人发；行尾克制「打开 ↗」跳 Orca）。
struct IslandBusyCard: View {
    let busy: [NotchIsland.Busy]
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("正在干活").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.cInk)
                Text("· 点机器人原地追加（不直接给工人发）")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.cInk2).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("打开 Orca ↗") { act.open(.appOnly) }.buttonStyle(IslandTextButton(primary: true))
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(busy.prefix(6)) { b in
                        busyRow(b)
                    }
                }
            }
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func busyRow(_ b: NotchIsland.Busy) -> some View {
        let isOpen = !b.isLooseWorker && ui.expandedBusyId == b.id
        let target = IslandReplyTarget.forBusy(b)
        let hasDraft = !(ui.drafts[target.draftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(b.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.cInk).lineLimit(1)
                        if b.isRemote { IslandVPSBadge() }
                        if !b.isLooseWorker && hasDraft && !isOpen {
                            Text("有草稿")
                                .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.cMarkdownLink)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(IslandPill().fill(Theme.islandDraftPillFill))
                        }
                    }
                    Text(b.title).font(.system(size: 11.5)).foregroundStyle(Theme.cInk2).lineLimit(2)
                    if let activity = b.activity, !activity.isEmpty {
                        Text(activity)
                            .font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.top, 1)
                    }
                    if let lastSaid = b.lastSaid, !lastSaid.isEmpty {
                        Text(lastSaid)
                            .font(.system(size: 11)).foregroundStyle(Theme.cInk3)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    ForEach(Array(b.workers.prefix(3).enumerated()), id: \.offset) { _, w in
                        HStack(spacing: 0) {
                            (Text(w.role).bold().foregroundColor(Theme.cInk) + Text(" · " + w.title))
                                .lineLimit(1).truncationMode(.tail)
                            if let action = w.action, !action.isEmpty {
                                Text(" · " + action)
                                    .foregroundStyle(Theme.cInk3)
                                    .lineLimit(1).truncationMode(.tail)
                                    .layoutPriority(1)
                            }
                        }
                        .font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.cCardStroke).frame(width: 1.5) }
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !b.isLooseWorker { act.toggleBusyRow(b.id) }
                }

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        IslandDot().fill(Theme.cGreen).frame(width: 6, height: 6)
                        Text(IslandText.busyLong(b.minutes))
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Theme.cGreen)
                    }
                    Button("打开 ↗") { act.open(b.jump) }
                        .buttonStyle(IslandRowOpenButton())
                }
                .fixedSize()
            }

            if isOpen {
                IslandReplyComposer(
                    target: target,
                    placeholder: "给 \(b.name) 追加一句话…",
                    queueHint: "正在干活，发出会排在当前任务后面",
                    inRow: true,
                    ui: ui,
                    act: act
                )
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous).fill(isOpen ? Theme.islandRowActiveFill : Theme.cCardFill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                .strokeBorder(isOpen ? Theme.cBrand : Theme.cCardStroke, lineWidth: 1)
        )
    }
}

/// 展开卡：刚忙完（4 秒露面悬停展开单卡验收；或「刚忙完」页签列最近 3 个忙完的机器人，点一行展开按需读全文并验收）。
struct IslandRecentCard: View {
    let state: NotchIsland
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    var body: some View {
        if ui.mode == .justDone, let jd = state.justDoneDetail {
            justDoneSingleCard(jd)
        } else {
            recentListCard
        }
    }

    private func justDoneSingleCard(_ jd: NotchIsland.Recent) -> some View {
        let target = IslandReplyTarget.forRecent(jd, isJustDoneBanner: true)
        let content = ui.recentContent[IslandUIState.recentKey(jd)] ?? .loading(fallback: jd.lastSaid)
        let isLoading: Bool = if case .loading = content { true } else { false }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(jd.name).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.cInk).lineLimit(1)
                if jd.isRemote { IslandVPSBadge() }
                Text("· \(jd.chatTitle)").font(.system(size: 12)).foregroundStyle(Theme.cInk2)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(jd.agoText.isEmpty ? "刚刚忙完" : jd.agoText).font(.system(size: 11)).foregroundStyle(Theme.cInk3).fixedSize()
            }

            IslandAcceptCardBody(
                target: target,
                content: content,
                isUnread: false,
                showStaticMediaLoading: isLoading,
                ui: ui,
                act: act
            )

            HStack(spacing: 8) {
                Button("收起") { act.dismissJustDone() }
                    .buttonStyle(IslandTextButton())
                    .disabled(ui.replySends[target.draftKey]?.isInFlight == true)
                Spacer(minLength: 4)
                Button("在 Orca 打开 ↗") { act.open(jd.jump) }.buttonStyle(IslandTextButton(primary: true))
            }
        }
    }

    /// 刚忙完列表里展开的那一行：长回复同样随内容变高（主页卡上方还有派活卡，少给一些），最低保持原来的 196。（2026-12-09 主人要的）
    private var recentOpenBudget: CGFloat {
        max(196, ui.readingBudget - (ui.home ? 150 : 60))
    }

    private var recentListCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("最近刚忙完").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.cInk)
                Text("· 点一行可直接验收").font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
                Spacer(minLength: 4)
                Button("打开 Orca ↗") { act.open(.appOnly) }.buttonStyle(IslandTextButton(primary: true))
            }
            let rows = Array(state.recent.prefix(3))
            if let open = rows.first(where: { $0.id == ui.expandedRecentId }) {
                // 展开一行时只摆这一行（不套外层滚动），长回复和未读一样随内容变高；其余几条收起后再看。
                recentRow(open)
                if rows.count > 1 {
                    Text("另有 \(rows.count - 1) 条刚忙完，点「收起」回列表")
                        .font(.system(size: 11)).foregroundStyle(Theme.cInk3)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(rows) { r in
                            recentRow(r)
                        }
                    }
                }
                .frame(maxHeight: ui.home ? 185 : 218)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func recentRow(_ r: NotchIsland.Recent) -> some View {
        let isOpen = ui.expandedRecentId == r.id
        let target = IslandReplyTarget.forRecent(r, isJustDoneBanner: false)
        let hasDraft = !(ui.drafts[target.draftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 7) {
            if isOpen {
                let content = ui.recentContent[IslandUIState.recentKey(r)] ?? .loading(fallback: r.lastSaid)
                let isLoading: Bool = if case .loading = content { true } else { false }
                HStack(spacing: 6) {
                    Text(r.name).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.cInk).lineLimit(1)
                    if r.isRemote { IslandVPSBadge() }
                    Text("· \(r.chatTitle)").font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(r.agoText).font(.system(size: 11)).foregroundStyle(Theme.cInk3).fixedSize()
                }
                .contentShape(Rectangle())
                .onTapGesture { act.toggleRecentRow(r.id) }

                IslandAcceptCardBody(
                    target: target,
                    content: content,
                    isUnread: false,
                    showStaticMediaLoading: isLoading,
                    maxCardBudget: recentOpenBudget,
                    ui: ui,
                    act: act
                )

                HStack(spacing: 8) {
                    Button("收起") { act.toggleRecentRow(r.id) }
                        .buttonStyle(IslandTextButton())
                        .disabled(ui.replySends[target.draftKey]?.isInFlight == true)
                    Spacer(minLength: 4)
                    Button("在 Orca 打开 ↗") { act.open(r.jump) }.buttonStyle(IslandTextButton(primary: true))
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(r.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.cInk).lineLimit(1)
                            if r.isRemote { IslandVPSBadge() }
                            Text("· \(r.chatTitle)").font(.system(size: 11)).foregroundStyle(Theme.cInk3)
                                .lineLimit(1).truncationMode(.tail)
                            if hasDraft {
                                Text("有草稿")
                                    .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.cMarkdownLink)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(IslandPill().fill(Theme.islandDraftPillFill))
                            }
                        }
                        if !r.lastSaid.isEmpty {
                            Text(Summary.oneLine(r.lastSaid, max: 120))
                                .font(.system(size: 11.5)).foregroundStyle(Theme.cInk2).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { act.toggleRecentRow(r.id) }

                    VStack(alignment: .trailing, spacing: 3) {
                        Text(r.agoText).font(.system(size: 11)).foregroundStyle(Theme.cInk3)
                        Button("打开 ↗") { act.open(r.jump) }
                            .buttonStyle(IslandRowOpenButton())
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous).fill(isOpen ? Theme.islandRowActiveFill : Theme.cCardFill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                .strokeBorder(isOpen ? Theme.cBrand : Theme.cCardStroke, lineWidth: 1)
        )
    }
}

struct IslandVPSBadge: View {
    var body: some View {
        Text("VPS")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.cInk2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: Theme.r(4)).fill(Theme.islandButtonStroke))
    }
}

struct IslandRowOpenButton: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(hover ? Theme.cMarkdownLink : Theme.cInk3)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: Theme.r(5)).fill(hover ? Theme.cHover : .clear))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}
