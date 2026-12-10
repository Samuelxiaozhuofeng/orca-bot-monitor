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
            IslandCardHeader(resolved: ui.decisionResolved, act: act) {
                Text(page.attention.botName).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.cInk)
                if page.attention.host.isRemote { IslandVPSBadge() }
                Text("· " + (page.attention.title ?? "")).font(.system(size: 12)).foregroundStyle(Theme.cInk2)
                    .lineLimit(1).truncationMode(.tail)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(page.questionText).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.cInk)
                    .fixedSize(horizontal: false, vertical: true)
                if let ctx = context {
                    Text(ctx).font(.system(size: 12)).foregroundStyle(Theme.cInk2).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actionArea.padding(.top, 7)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.r(11), style: .continuous)
                .fill(LinearGradient(colors: [Theme.cRustCardTop, Theme.cRustCardBottom], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(11), style: .continuous).strokeBorder(Theme.cRustStroke, lineWidth: 1))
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
                        .font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Theme.cInk).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("撤销") { act.undo() }.buttonStyle(IslandOutlineButton(tint: Theme.cRust))
                }
            }
            .modifier(IslandBar(stroke: Theme.cRustStroke, fill: Theme.cCardFill))
        case .sending?:
            Text("正在发给 \(page.attention.botName)…").font(.system(size: 12.5)).foregroundStyle(Theme.cInk2)
                .modifier(IslandBar(stroke: Theme.cCardStroke, fill: Theme.cCardFill))
        case .sent?:
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                Text("已发给 \(page.attention.botName)：「\(Summary.oneLine(entry?.answer ?? "", max: 24))」").lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.cGreen)
            .modifier(IslandBar(stroke: .clear, fill: Theme.islandSentFill))
        case .failed(let why)?:
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                    Text("没发出去：\(why)").font(.system(size: 12.5)).foregroundStyle(Theme.cInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("重试") { act.retry() }.buttonStyle(IslandOutlineButton(tint: Theme.cRust))
                }
                options
            }
        case nil:
            if ui.resolved.orphaned {
                Text("这件事已经不在等你拍板里了（可能在别处答过）").font(.system(size: 12.5)).foregroundStyle(Theme.cInk2)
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
                                    .background(RoundedRectangle(cornerRadius: Theme.r(4)).fill(Theme.islandRecTagFill))
                            }
                        }
                    }
                    .buttonStyle(IslandOptionButton(recommended: o.recommended))
                    .accessibilityLabel(o.recommended ? "\(o.label)（推荐）" : o.label)
                }
            }
        }
    }

    private var isDecisionInFlight: Bool {
        NotchIslandController.isDecisionItemInFlight(page, replies: replies)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button(ui.inputOpen ? "收起输入框" : "自己写回复…") { act.toggleInput() }.buttonStyle(IslandTextButton())
            Button("30 分钟后再提醒") { act.snoozeDecision() }
                .buttonStyle(IslandTextButton())
                .disabled(isDecisionInFlight)
            Spacer(minLength: 4)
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
                    .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Theme.cInk)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).fill(Theme.islandInputFill))
                    .overlay(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                        .strokeBorder(inputFocused ? Theme.cBrand : Theme.islandButtonStroke, lineWidth: 1))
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

/// 卡片抬头：左边内容，右边「‹ 1 / 3 ›」翻页器（只有多页时出现；单页时可选显示时间文字）。
struct IslandCardHeader<Lead: View>: View {
    let resolved: IslandPager.Resolved
    let act: IslandViewActions
    var trailingText: String? = nil
    @ViewBuilder var lead: () -> Lead

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) { lead() }.frame(maxWidth: .infinity, alignment: .leading)
            if resolved.total > 1 {
                HStack(spacing: 4) {
                    Button("‹") { act.previous() }.buttonStyle(IslandPagerButton())
                        .disabled((resolved.index ?? 0) == 0 || resolved.index == nil)
                    Text(resolved.index.map { "\($0 + 1) / \(resolved.total)" } ?? "— / \(resolved.total)")
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.cInk2).padding(.horizontal, 3)
                    Button("›") { act.next() }.buttonStyle(IslandPagerButton())
                        .disabled(resolved.index.map { $0 >= resolved.total - 1 } ?? true)
                }
                .fixedSize()
            } else if let trailingText, !trailingText.isEmpty {
                Text(trailingText).font(.system(size: 11)).foregroundStyle(Theme.cInk3).fixedSize()
            }
        }
    }
}

struct IslandTag: View {
    let text: String, fill: Color, ink: Color
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(ink)
            .padding(.horizontal, 7).padding(.vertical, 2).background(IslandPill().fill(fill)).fixedSize()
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
            .foregroundStyle(solid ? Theme.cOnBrand : Theme.cInk)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                .fill(brand ? Theme.cBrand : recommended ? Theme.cRustButton : (hover ? Theme.cHover : Theme.islandButtonFill)))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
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
            .overlay(RoundedRectangle(cornerRadius: Theme.r(7), style: .continuous).strokeBorder(tint, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1).contentShape(Rectangle())
    }
}

struct IslandTextButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Theme.cMarkdownLink : Theme.cInk2)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.35).contentShape(Rectangle())
    }
}

struct IslandPagerButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12)).foregroundStyle(Theme.cInk)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: Theme.r(6)).fill(Theme.islandButtonFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(6)).strokeBorder(Theme.islandButtonStroke, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
    }
}

private struct IslandBar: ViewModifier {
    let stroke: Color, fill: Color
    func body(content: Content) -> some View {
        content.padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(stroke, lineWidth: 1))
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
