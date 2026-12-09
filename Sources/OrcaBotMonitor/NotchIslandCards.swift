import SwiftUI
import AppKit
import OrcaMonitorCore

/// 展开卡：等你拍板的一个问题。选项点了先倒数 3 秒可撤销（和面板共用同一个回答标识）；数字每秒变一次，倒数完就停。
struct IslandDecisionCard: View {
    let page: NotchIsland.Page
    @ObservedObject var ui: IslandUIState
    @ObservedObject var replies: ReplyCenter
    let act: IslandViewActions
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            IslandCardHeader(ui: ui, act: act) {
                Text(page.attention.botName).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.ink)
                Text("· " + (page.attention.title ?? "")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    .lineLimit(1).truncationMode(.tail)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(page.questionText).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let ctx = context {
                    Text(ctx).font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actionArea.padding(.top, 7)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LinearGradient(colors: [Theme.rustCardTop, Theme.rustCardBottom], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.rustStroke, lineWidth: 1))
            footer
            if ui.inputOpen { input }
        }
    }

    private var context: String? {
        let s = page.item?.summary
        return s == page.questionText ? nil : s.map { Summary.oneLine($0, max: 90) }
    }

    @ViewBuilder private var actionArea: some View {
        let entry = replies.entry(page.id)
        switch entry?.phase {
        case .counting(let until)?:
            TimelineView(.periodic(from: until.addingTimeInterval(-act.undoDelay), by: 1)) { ctx in
                let left = max(1, Int(ceil(until.timeIntervalSince(ctx.date))))
                HStack(spacing: 10) {
                    Text("已选「\(Summary.oneLine(entry?.answer ?? "", max: 24))」· \(left) 秒后发出")
                        .font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("撤销") { act.undo() }.buttonStyle(IslandOutlineButton(tint: Theme.rust))
                }
            }
            .modifier(IslandBar(stroke: Theme.rustStroke, fill: Theme.cardFill))
        case .sending?:
            Text("正在发给 \(page.attention.botName)…").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                .modifier(IslandBar(stroke: Theme.cardStroke, fill: Theme.cardFill))
        case .sent?:
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                Text("已发给 \(page.attention.botName)：「\(Summary.oneLine(entry?.answer ?? "", max: 24))」").lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.green)
            .modifier(IslandBar(stroke: .clear, fill: Theme.islandSentFill))
        case .failed(let why)?:
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                    Text("没发出去：\(why)").font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("重试") { act.retry() }.buttonStyle(IslandOutlineButton(tint: Theme.rust))
                }
                options
            }
        case nil:
            if ui.resolved.orphaned {
                Text("这件事已经不在等你拍板里了（可能在别处答过）").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
            } else {
                options
            }
        }
    }

    @ViewBuilder private var options: some View {
        if let d = page.decision, !d.options.isEmpty {
            IslandFlow(spacing: 7) {
                ForEach(Array(d.options.enumerated()), id: \.offset) { _, o in
                    Button { act.choose(o.label) } label: {
                        HStack(spacing: 5) {
                            Text(o.label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            if o.recommended {
                                Text("推荐").font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.islandRecTagFill))
                            }
                        }
                    }
                    .buttonStyle(IslandOptionButton(recommended: o.recommended))
                    .accessibilityLabel(o.recommended ? "\(o.label)（推荐）" : o.label)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(ui.inputOpen ? "收起输入框" : "自己写回复…") { act.toggleInput() }.buttonStyle(IslandTextButton())
            Spacer(minLength: 4)
            if act.busyCount > 0 {
                HStack(spacing: 4) {
                    Circle().fill(Theme.green).frame(width: 6, height: 6)
                    Text("另有 \(act.busyCount) 个在忙").font(.system(size: 11)).foregroundStyle(Theme.green)
                }
            }
            Button("在 Orca 打开 ↗") { act.open(page.attention.jump) }.buttonStyle(IslandTextButton(primary: true))
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ui.resolved.orphaned {
                Text("这件事已经不在等你拍板里了，草稿留着、不会发给别人。")
                    .font(.system(size: 12)).foregroundStyle(Theme.warning)
            }
            HStack(spacing: 6) {
                TextField("输入给 \(page.attention.botName) 的回复（回车发，3 秒可撤销）", text: Binding(
                    get: { ui.drafts[page.id] ?? "" }, set: { ui.drafts[page.id] = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.islandInputFill))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(inputFocused ? Theme.brand : Theme.islandButtonStroke, lineWidth: 1))
                    .focused($inputFocused)
                    .onSubmit { act.submit() }
                Button("发送") { act.submit() }.buttonStyle(BrandButtonStyle())
                    .disabled(ui.resolved.orphaned || (ui.drafts[page.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { inputFocused = true }
        .onChange(of: ui.focusToken) { _, _ in inputFocused = true }
    }
}

/// 展开卡：一个机器人的未读回复（全文复用浮卡的按需读取与缓存）。
struct IslandUnreadCard: View {
    let page: NotchIsland.Page
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            IslandCardHeader(ui: ui, act: act) {
                IslandTag(text: "有未读回复", fill: Theme.islandTagRust, ink: Theme.rust)
                Text(page.attention.botName).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(TimeText.ago(page.attention.updatedAt)).font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
            }
            content
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.rustCardTop, Theme.rustCardBottom], startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.rustStroke, lineWidth: 1))
            HStack(spacing: 6) {
                Button("标为已读") { act.markRead(page) }.buttonStyle(IslandOptionButton(recommended: false))
                Spacer(minLength: 4)
                Button("回复") { act.reply(page) }.buttonStyle(IslandOptionButton(recommended: false))
                Button("在 Orca 打开") { act.open(page.attention.jump) }.buttonStyle(IslandOptionButton(recommended: false, brand: true))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch ui.unreadContent[IslandUIState.unreadKey(page)] ?? .loading(fallback: page.attention.summary) {
        case .loaded(let text):
            ScrollView { MarkdownView(text: text, compact: true).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 168).fixedSize(horizontal: false, vertical: true)
        case .loading(let fallback):
            VStack(alignment: .leading, spacing: 5) {
                Text(fallback ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.ink).lineLimit(4)
                Text("正在读取全文…").font(.system(size: 11)).foregroundStyle(Theme.ink3)
            }
        case .failed(let fallback, let reason):
            VStack(alignment: .leading, spacing: 5) {
                Text(reason).font(.system(size: 11)).foregroundStyle(Theme.warning)
                Text(fallback ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.ink).lineLimit(4)
            }
        }
    }
}

/// 展开卡：正在干活的机器人（名下工人用折线挂着），点一行跳到对应机器人。
struct IslandBusyCard: View {
    let busy: [NotchIsland.Busy]
    let act: IslandViewActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                IslandTag(text: "正在干活", fill: Theme.islandTagGreen, ink: Theme.green)
                Text("共 \(busy.count) 个在处理").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                Spacer(minLength: 4)
                Button("打开 Orca ↗") { act.open(.appOnly) }.buttonStyle(IslandTextButton(primary: true))
            }
            VStack(spacing: 6) {
                ForEach(busy.prefix(6)) { b in
                    Button { act.open(b.jump) } label: { row(b) }.buttonStyle(PressDimStyle())
                }
            }
        }
    }

    private func row(_ b: NotchIsland.Busy) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(b.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if b.isRemote {
                        Text("VPS").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.islandButtonStroke))
                    }
                }
                Text(b.title).font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1)
                ForEach(Array(b.workers.prefix(3).enumerated()), id: \.offset) { _, w in
                    (Text(w.role).bold().foregroundColor(Theme.ink) + Text(" · " + w.title))
                        .font(.system(size: 11.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.cardStroke).frame(width: 1.5) }
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle().fill(Theme.green).frame(width: 6, height: 6)
                Text(IslandText.busyLong(b.minutes)).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.green)
            }
            .fixedSize()
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// 卡片抬头：左边内容，右边「‹ 1 / 3 ›」翻页器（只有多页时出现）。
struct IslandCardHeader<Lead: View>: View {
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions
    @ViewBuilder var lead: () -> Lead

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) { lead() }.frame(maxWidth: .infinity, alignment: .leading)
            if ui.resolved.total > 1 {
                HStack(spacing: 4) {
                    Button("‹") { act.previous() }.buttonStyle(IslandPagerButton())
                        .disabled((ui.resolved.index ?? 0) == 0 || ui.resolved.index == nil)
                    Text(ui.resolved.index.map { "\($0 + 1) / \(ui.resolved.total)" } ?? "— / \(ui.resolved.total)")
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.ink2).padding(.horizontal, 3)
                    Button("›") { act.next() }.buttonStyle(IslandPagerButton())
                        .disabled(ui.resolved.index.map { $0 >= ui.resolved.total - 1 } ?? true)
                }
                .fixedSize()
            }
        }
    }
}

struct IslandTag: View {
    let text: String, fill: Color, ink: Color
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(ink)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(fill)).fixedSize()
    }
}

/// 选项按钮：推荐项锈红实心，其余描边。
struct IslandOptionButton: ButtonStyle {
    let recommended: Bool
    var brand = false
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        let solid = recommended || brand
        configuration.label
            .font(.system(size: 12.5, weight: solid ? .semibold : .medium))
            .foregroundStyle(solid ? Theme.onBrand : Theme.ink)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(brand ? Theme.brand : recommended ? Theme.rustButton : (hover ? Theme.hover : Theme.islandButtonFill)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(solid ? Color.clear : Theme.islandButtonStroke, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .onHover { hover = $0 }
    }
}

struct IslandOutlineButton: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(tint, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1).contentShape(Rectangle())
    }
}

struct IslandTextButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Theme.markdownLink : Theme.ink2)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .opacity(configuration.isPressed ? 0.6 : 1).contentShape(Rectangle())
    }
}

struct IslandPagerButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12)).foregroundStyle(Theme.ink)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.islandButtonFill))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.islandButtonStroke, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
    }
}

private struct IslandBar: ViewModifier {
    let stroke: Color, fill: Color
    func body(content: Content) -> some View {
        content.padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }
}

/// 选项按钮自动换行排布。
struct IslandFlow: Layout {
    var spacing: CGFloat = 7
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 380
        return arrange(maxW, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (i, p) in arrange(bounds.width, subviews).points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y),
                              proposal: ProposedViewSize(width: min(subviews[i].sizeThatFits(.unspecified).width, bounds.width), height: nil))
        }
    }
    private func arrange(_ maxW: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var pts: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let ideal = v.sizeThatFits(.unspecified)
            let w = min(ideal.width, maxW)
            let h = v.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            if x > 0 && x + w > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += w + spacing; rowH = max(rowH, h); widest = max(widest, x - spacing)
        }
        return (pts, CGSize(width: widest, height: y + rowH))
    }
}
