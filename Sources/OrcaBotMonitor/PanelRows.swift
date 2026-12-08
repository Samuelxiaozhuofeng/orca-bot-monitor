import SwiftUI
import OrcaMonitorCore

// 面板里的通用小零件和「正在干活」「最近刚忙完」两张卡片里的行。

/// 整行可点：鼠标移上去有浅底色，按下更深。
struct PanelRow<Content: View>: View {
    var help: String = "点一下，在 Orca 里打开"
    /// 鼠标停在这一行附带的小按钮上时，也保持整行的浅底色。
    var keepHighlight = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9).padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(RowHighlightStyle(hover: hover || keepHighlight))
        .onHover { hover = $0 }
        .help(help)
    }
}

struct RowHighlightStyle: ButtonStyle {
    var hover: Bool
    var radius: CGFloat = Theme.rowRadius
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(configuration.isPressed ? Theme.pressed : hover ? Theme.hover : Color.clear))
    }
}

/// 远程机器的小标记（VPS）。
struct HostTag: View {
    let host: HostRef
    var body: some View {
        if let b = host.badge {
            Text(b).font(.system(size: 9.5, weight: .semibold)).kerning(0.4)
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.hairline))
                .help("这一条在远程机器（VPS）上")
        }
    }
}

/// 行的第一行：名字 + 远程标记，行尾放时间或状态。
struct TitleLine<Trailing: View>: View {
    let name: String, host: HostRef
    var size: CGFloat = 15
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(name).font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            HostTag(host: host)
            Spacer(minLength: 8)
            trailing().layoutPriority(1)
        }
    }
}

/// 行尾的灰色时间 / 说明。
struct TrailingNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.ink2).lineLimit(1).fixedSize()
    }
}

/// 行尾的「正在进行」：绿点 + 绿字，如「开始 9 分钟」。
struct LiveNote: View {
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.green).frame(width: 5, height: 5)
            Text(text).font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.green).lineLimit(1)
        }
        .fixedSize()
    }

    /// 「忙了 9 分钟」「开始不到 1 分钟」
    static func spent(_ verb: String, since: Date, now: Date) -> String {
        let d = TimeText.duration(now.timeIntervalSince(since))
        return d.first?.isNumber == true ? "\(verb) \(d)" : verb + d
    }
}

/// 分区标题：小图标 + 标题 + 个数。
struct SectionHeader: View {
    let symbol: String, title: String, count: Int
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                .frame(width: 16).accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            if count > 0 {
                Text("\(count)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.chipFill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
            }
        }
        .padding(.top, 18).padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 某一区没有内容时的一句话。
struct EmptyHint: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.ink3).padding(.leading, 24)
    }
}

// MARK: - 正在干活

/// 正在干活的 bot（它名下的工人挂在下面，用一根折线表示归属）。
struct WorkingBotRow: View {
    let bot: BotStatus, now: Date, action: () -> Void
    var body: some View {
        PanelRow(action: action) {
            HStack(alignment: .top, spacing: 12) {
                GlyphTile(glyph: .forBot(bot.name), working: true)
                VStack(alignment: .leading, spacing: 2) {
                    TitleLine(name: bot.name, host: bot.host, size: 16) {
                        if bot.isWorking, let s = bot.workingSince {
                            LiveNote(text: LiveNote.spent("忙了", since: s, now: now))
                        } else if !bot.isWorking {
                            TrailingNote(text: "已交给工人")
                        }
                    }
                    if bot.isWorking {
                        Text(bot.workingTitles.joined(separator: "、"))
                            .font(.system(size: 13)).foregroundStyle(Theme.ink2).lineLimit(2)
                    }
                }
                .frame(minHeight: GlyphTile.size, alignment: .center)
            }
        }
    }
}

/// 工人。挂在 bot 下面时前面有一根折线；没挂在谁下面时写明「归谁」。
struct WorkerRow: View {
    let worker: WorkerStatus, now: Date
    var nested = true
    var isLast = true
    let action: () -> Void

    var body: some View {
        PanelRow(action: action) {
            HStack(alignment: .top, spacing: 12) {
                if !nested { GlyphTile(glyph: BotGlyph(symbol: "hammer", tint: .mint), working: true) }
                VStack(alignment: .leading, spacing: 2) {
                    TitleLine(name: title, host: worker.host, size: nested ? 14 : 15) {
                        if let s = worker.stateSince {
                            LiveNote(text: LiveNote.spent("开始", since: s, now: now))
                        }
                    }
                    Text(worker.title).font(.system(size: 13)).foregroundStyle(Theme.ink2).lineLimit(2)
                }
            }
            .padding(.leading, nested ? GlyphTile.size + 12 : 0)
            .background(alignment: .topLeading) {
                if nested {
                    WorkerConnector(isLast: isLast).stroke(Theme.ink3.opacity(0.55), lineWidth: 1.2)
                        .frame(width: GlyphTile.size + 8)
                        .padding(.vertical, -8)
                }
            }
        }
        .accessibilityLabel(spoken)
    }

    private var title: String {
        if !nested, let owner = worker.botName { return "\(worker.role) · 归 \(owner)" }
        return worker.role
    }

    private var spoken: String {
        [worker.role, worker.botName.map { "归 \($0)" }, worker.title].compactMap { $0 }.joined(separator: "，")
    }
}

/// 从 bot 图标往下、拐向工人名字的那根折线；后面还有工人时竖线一直画到底。
struct WorkerConnector: Shape {
    var isLast: Bool
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let x = GlyphTile.size / 2, elbowY: CGFloat = 8 + 9, r: CGFloat = 5
        p.move(to: CGPoint(x: x, y: rect.minY - 2))
        p.addLine(to: CGPoint(x: x, y: elbowY - r))
        p.addQuadCurve(to: CGPoint(x: x + r, y: elbowY), control: CGPoint(x: x, y: elbowY))
        p.addLine(to: CGPoint(x: rect.maxX, y: elbowY))
        if !isLast {
            p.move(to: CGPoint(x: x, y: elbowY - r))
            p.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        return p
    }
}

// MARK: - 最近刚忙完

/// 最近忙完的 bot：图标、名字、多久前，下面一两行说它做完了什么（哪段聊天 + 最后一句）。
/// 鼠标移上去，右边的时间换成一个小按钮：归档收起（或从归档里放回）。
struct IdleBotRow: View {
    let bot: BotStatus, now: Date
    var archived = false
    let action: () -> Void
    /// 归档 / 放回
    let toggleArchive: () -> Void
    @State private var hovering = false
    private var hover: Bool { hovering || DebugFlags.hoverBot == bot.name }

    /// 行里最多两行；悬停提示给完整的最后一句（不截断）。守卫：`PanelNoticesTests`。
    static func hoverText(_ lastSaid: String?) -> String {
        lastSaid.map { Summary.oneLine($0, max: .max) } ?? "点一下，在 Orca 里打开"
    }

    var body: some View {
        let detail = RecentDetail.parts(bot)
        PanelRow(help: Self.hoverText(bot.lastSaid), keepHighlight: hover, action: action) {
            HStack(alignment: .top, spacing: 12) {
                GlyphTile(glyph: .forBot(bot.name))
                VStack(alignment: .leading, spacing: 2) {
                    TitleLine(name: bot.name, host: bot.host) {
                        TrailingNote(text: TimeText.ago(bot.lastActivity, now: now)).opacity(hover ? 0 : 1)
                    }
                    if detail.topic != nil || detail.said != nil {
                        detailText(detail).font(.system(size: 13)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minHeight: GlyphTile.size, alignment: .center)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hover {
                RowIconButton(symbol: archived ? "arrow.uturn.backward" : "archivebox",
                              help: archived ? "放回「最近刚忙完」" : "归档：先从这里收起来（Orca 里的对话不动；它有新动静会自动回来）",
                              action: toggleArchive)
                    .padding(.trailing, 7).padding(.top, 5)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(archived ? "放回「最近刚忙完」" : "归档（从这里收起来）", action: toggleArchive)
            Button("在 Orca 里打开", action: action)
        }
    }

    private func detailText(_ d: (topic: String?, said: String?)) -> Text {
        let topic = d.topic.map { Text($0).fontWeight(.medium).foregroundStyle(Theme.ink) }
        let said = d.said.map { Text($0).foregroundStyle(Theme.ink2) }
        switch (topic, said) {
        case let (t?, s?): return t + Text("  ·  ").foregroundStyle(Theme.ink3) + s
        case let (t?, nil): return t
        case let (nil, s?): return s
        default: return Text("")
        }
    }
}

/// 行尾的小圆按钮（归档 / 放回）。
struct RowIconButton: View {
    let symbol: String, help: String, action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hover ? Theme.ink : Theme.ink2)
                .frame(width: 24, height: 24)
                .background(Circle().fill(hover ? Theme.pressed : Theme.chipFill))
                .overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 卡片底部的折叠行：「更早 · N 个超过一天没动」「已归档 · N 个」。
struct FoldRow: View {
    let title: String, expanded: Bool, action: () -> Void
    var body: some View {
        PanelRow(help: expanded ? "收起" : "展开看看", action: action) {
            HStack(spacing: 12) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: GlyphTile.size)
                Text(title).font(.system(size: 13))
            }
            .foregroundStyle(Theme.ink2)
        }
    }
}

/// 面板里不显眼的「已过滤 N 条」折叠入口，点开可查看最近被智能过滤的未读回复，点一条直接跳到对应对话。
struct FilteredUnreadSection: View {
    let items: [FilteredUnreadItem]
    let now: Date
    @Binding var expanded: Bool
    var topPadding: CGFloat = 10
    let onSelect: (FilteredUnreadItem) -> Void
    @State private var hoverHeader = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("已过滤 \(items.count) 条")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                    Spacer()
                }
                .foregroundStyle(hoverHeader ? Theme.ink2 : Theme.ink3)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowHighlightStyle(hover: hoverHeader, radius: 7))
            .onHover { hoverHeader = $0 }
            .help(expanded ? "收起已过滤的未读回复" : "查看最近被智能过滤收起的未读回复（防误判）")

            if expanded {
                PanelCard {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        if i > 0 { RowDivider() }
                        FilteredUnreadRow(item: item, now: now) { onSelect(item) }
                    }
                }
            }
        }
        .padding(.top, topPadding)
    }
}

/// 「已过滤 N 条」展开后的单条记录：机器人名 + 判定类别 + 一句摘要；点一下跳到对应对话。
struct FilteredUnreadRow: View {
    let item: FilteredUnreadItem
    let now: Date
    let action: () -> Void

    var body: some View {
        PanelRow(help: "点一下，在 Orca 里打开这段对话", action: action) {
            HStack(alignment: .top, spacing: 12) {
                GlyphTile(glyph: .forBot(item.botName))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.botName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        HostTag(host: item.host)
                        Text(item.category.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.hairline))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        TrailingNote(text: TimeText.ago(item.filteredAt, now: now))
                    }
                    Text(item.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: GlyphTile.size, alignment: .center)
            }
        }
    }
}
