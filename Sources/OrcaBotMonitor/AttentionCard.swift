import SwiftUI
import AppKit
import OrcaMonitorCore

/// 置顶的暖色卡片：等你拍板的事 / 没看的新回复。
/// 未读回复：整张卡可点，去 Orca 看。等你拍板：点卡片上半部分去 Orca；点「拍板」展开，直接在这里回答。
struct AttentionCard: View {
    let item: PanelModel.Attention
    @ObservedObject var replies: ReplyCenter
    var expanded: Bool = false
    var active: Bool = true
    var toggle: () -> Void = {}
    var markRead: (() -> Void)? = nil
    var onHoverCard: ((Bool, NSRect, NSWindow?) -> Void)? = nil
    let action: () -> Void
    @State private var hover = false
    @State private var hoverMarkRead = false

    private var answerable: NeedsYouItem? { item.kind == .needsYou ? item.item : nil }
    private var hasMarkRead: Bool { item.kind == .unread && markRead != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button(action: action) { summaryPart.contentShape(Rectangle()) }
                    .buttonStyle(PressDimStyle())
                    .help("点一下，在 Orca 里打开")
                trailingActions.padding(.top, 21)
            }
            if expanded, let it = answerable {
                DecisionPanel(item: it, replies: replies, active: active).padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 15)
        .background(shape.fill(LinearGradient(colors: [Theme.rustCardTop, Theme.rustCardBottom],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(shape.strokeBorder(Theme.rustStroke, lineWidth: 1))
        .background {
            if let onHoverCard {
                CardHoverSensor { inside, rect, win in
                    // 拍板卡片本身已展开显示全文时，不再叠加悬停浮卡
                    if inside && expanded && answerable != nil { return }
                    onHoverCard(inside, rect, win)
                }
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel([item.botName, item.headline, item.summary].compactMap { $0 }.joined(separator: "，"))
    }

    private var summaryPart: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle().fill(Theme.rust).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Theme.rust.opacity(0.25), lineWidth: 3))
                Text(item.kind == .needsYou ? "等你拍板" : (item.unreadMarkers.count > 1 ? "有 \(item.unreadMarkers.count) 段未读回复" : "有未读回复"))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.rust)
                HostTag(host: item.host)
            }
            HStack {
                Text(item.botName).font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: hasMarkRead ? 178 : 120)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let t = item.title {
                    Text(t).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(2)
                }
                if let s = item.summary, !(expanded && answerable != nil) {
                    Text(s).font(.system(size: 13.5)).foregroundStyle(Theme.ink2).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 右边的操作按钮：等你拍板的是「拍板 ⌄ / 收起」；未读的是「标为已读」（次要）+「查看回复 ›」（主要）。
    private var trailingActions: some View {
        HStack(spacing: 6) {
            if let markRead, item.kind == .unread {
                Button(action: markRead) {
                    Text("标为已读")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.rust)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule().fill(hoverMarkRead ? Theme.chipFill : Theme.cardFill))
                        .overlay(Capsule().strokeBorder(Theme.rustStroke, lineWidth: 1))
                        .fixedSize()
                        .contentShape(Capsule())
                }
                .buttonStyle(PressDimStyle())
                .onHover { hoverMarkRead = $0 }
                .help("只在本机收起，不动 Orca 里的对话；有新回复会再出现")
            }
            capsule
        }
    }

    /// 右边的胶囊按钮：等你拍板的是「拍板 ⌄ / 收起」，未读的是「查看回复」。
    @ViewBuilder private var capsule: some View {
        let isToggle = answerable != nil
        Button(action: isToggle ? toggle : action) {
            HStack(spacing: 5) {
                Text(isToggle ? (expanded ? "收起" : "拍板") : "查看回复").font(.system(size: 13, weight: .semibold))
                Image(systemName: isToggle ? (expanded ? "chevron.up" : "chevron.down") : "chevron.right")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.leading, 13).padding(.trailing, 11).padding(.vertical, 6)
            .background(Capsule().fill(Theme.rustButton))
            .brightness(hover ? 0.06 : 0)
            .fixedSize()
            .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hover = $0 }
        .help(isToggle ? "在这里直接回答" : "在 Orca 里看回复")
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous) }
}

/// 展开后的回答区：问题全文，每个问题一组选项和一个「自己写回复」框。
struct DecisionPanel: View {
    let item: NeedsYouItem
    @ObservedObject var replies: ReplyCenter
    var active: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let full = item.fullText {
                Text(full).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(0..<item.askCount, id: \.self) { i in
                QuestionBlock(item: item, index: i, replies: replies, active: active)
            }
        }
    }
}

/// 一个问题：没回答时给选项和输入框；回答后依次显示倒数（可撤销）→ 正在发 → 已发出 / 没发出去（可重试）。
struct QuestionBlock: View {
    let item: NeedsYouItem
    let index: Int
    @ObservedObject var replies: ReplyCenter
    var active: Bool = true
    @State private var draft = ""
    @State private var countdownTick = Date()

    private var key: String { item.answerKey(index) }
    private var decision: Decision? { index < item.decisions.count ? item.decisions[index] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let p = Self.promptText(item, index) {
                Text(p)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let entry = replies.entry(key)
            if let entry { status(entry) }
            if entry == nil || entry?.isFailed == true { choices }
        }
    }

    @ViewBuilder private var choices: some View {
        if let d = decision {
            ForEach(Array(d.options.enumerated()), id: \.offset) { _, o in
                OptionButton(option: o) { send(o.label) }
            }
        }
        HStack(spacing: 8) {
            TextField(decision?.options.isEmpty == false ? "或者自己写回复…" : "写下你的回复…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
                .onSubmit { send(draft) }
            Button("发送") { send(draft) }
                .buttonStyle(BrandButtonStyle())
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private func status(_ e: Outbox.Entry) -> some View {
        switch e.phase {
        case .counting(let until):
            countdownRow(e, until: until, now: countdownTick)
                .task(id: active) {
                    guard active else { return }
                    countdownTick = Date()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { break }
                        countdownTick = Date()
                    }
                }
                .modifier(StatusChrome())
        case .sending:
            HStack(spacing: 8) {
                if active {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "paperplane").font(.system(size: 11)).foregroundStyle(Theme.ink2)
                }
                Text("正在发给 \(e.target.botName)…").font(.system(size: 13)).foregroundStyle(Theme.ink2)
            }
            .modifier(StatusChrome())
        case .sent:
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.green)
                Text("已发给 \(e.target.botName)：「\(Summary.oneLine(e.answer, max: 30))」")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(1)
            }
            .modifier(StatusChrome())
        case .failed(let why):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                Text("没发出去：\(why)").font(.system(size: 13)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("重试") { replies.retry(key) }.buttonStyle(LinkLikeStyle())
            }
            .modifier(StatusChrome())
        }
    }

    private func countdownRow(_ e: Outbox.Entry, until: Date, now: Date) -> some View {
        HStack(spacing: 8) {
            Text("将回复：「\(Summary.oneLine(e.answer, max: 40))」· \(max(1, Int(ceil(until.timeIntervalSince(now))))) 秒后发出")
                .font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(2)
            Spacer(minLength: 4)
            Button("撤销") { replies.undo(key) }.buttonStyle(LinkLikeStyle())
        }
    }

    /// 卡片上要不要单独写出这个问题的题干（回复里引用的是题干，主人得看得到）。
    static func promptText(_ item: NeedsYouItem, _ index: Int) -> String? {
        guard index < item.decisions.count else { return nil }
        let d = item.decisions[index]
        if item.decisions.count > 1 { return "\(index + 1). \(d.prompt)" }
        // 正文里已经完整写了这个问题就不重复；否则单独写出来（发出去的回复引用的是题干）。
        if let full = item.fullText, full.contains(d.prompt) { return nil }
        return d.prompt
    }

    private func send(_ text: String) {
        let a = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return }
        let prompt = decision?.prompt ?? item.fullText ?? item.summary
        if replies.answer(key: key, answer: a, message: ReplyText.answer(title: item.title, prompt: prompt, answer: a),
                          target: item.replyTarget) {
            draft = ""
        }
    }
}

/// 一个选项按钮：白底圆角，推荐项带「推荐」小标。
struct OptionButton: View {
    let option: Decision.Option
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(option.label).font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if option.recommended {
                    Text("推荐").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.rust)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().strokeBorder(Theme.rustStroke, lineWidth: 1))
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? Theme.chipFill.opacity(1) : Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(option.recommended ? Theme.rustStroke : Theme.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hover = $0 }
        .accessibilityLabel(option.recommended ? "\(option.label)（推荐）" : option.label)
    }
}

private struct StatusChrome: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardFill))
    }
}

/// 深青色主按钮（发送）。
struct BrandButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.onBrand)
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brand))
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
    }
}

/// 像链接一样的小按钮（撤销、重试）。
struct LinkLikeStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.brand)
            .underline()
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// 按下时整体略暗。
struct PressDimStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.82 : 1)
    }
}
