import SwiftUI
import OrcaMonitorCore

/// 快速派活小窗（收起式）：一行「机器人 ▾ / 对话 ▾」，需要时展开列表；下面输入框，再下面一行只在需要时出现的提示。
/// 全程键盘可用（见 QuickDispatchModel.handle），也能用鼠标点。
struct QuickDispatchView: View {
    @ObservedObject var model: QuickDispatchModel
    let submit: (Bool) -> Void
    let open: (JumpTarget) -> Void
    var onSizeChange: (CGSize) -> Void = { _ in }
    /// 记录输入框文字区与发送按钮在 inputBox 内的实际布局范围（供自动化检查验证永不重叠）。
    var onInputFrames: ((CGRect?, CGRect?) -> Void)? = nil
    /// 记录「它刚才说」引用区的范围与正文高度（供自动化检查验证展开、收起与可滚动）。
    var onQuoteMetrics: ((CGRect?, CGFloat?, CGFloat?) -> Void)? = nil
    /// 展开列表的内容高度（超过可用高度时限制高度、可滚动）。
    @State private var listHeight: CGFloat = 0

    private var effectiveListMaxHeight: CGFloat {
        guard model.replyQuote != nil else { return model.listMaxHeight }
        let reserved: CGFloat = model.quoteCollapsed ? 48 : (model.quoteMaxBodyHeight + 52)
        return max(120, model.listMaxHeight - reserved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            crumb
            switch model.menu {
            case .bot: menuCard(selection: "b\(model.selected)") { botRows }
            case .destination: menuCard(selection: "d\(model.destinationIndex)") { destinationRows }
            case nil: EmptyView()
            }
            if let quote = model.replyQuote {
                QuickReplyQuoteView(
                    quote: quote,
                    collapsed: model.quoteCollapsed,
                    maxBodyHeight: model.quoteMaxBodyHeight,
                    onToggle: {
                        model.toggleQuoteCollapsed()
                        model.requestFocus()
                    },
                    onMetricsChange: { contentH, visibleH in
                        onQuoteMetrics?(nil, contentH, visibleH)
                    }
                )
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .local) } action: { rect in
                    onQuoteMetrics?(rect, nil, nil)
                }
            }
            inputBox
            note
        }
        .padding(18)
        .frame(width: 600, alignment: .leading)
        .onGeometryChange(for: CGSize.self) {
            CGSize(width: ceil($0.size.width), height: ceil($0.size.height))
        } action: { size in
            onSizeChange(size)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { model.requestFocus() }
        .onChange(of: model.selected) { model.requestFocus() }
        .onChange(of: model.text) { model.edited() }
        .onChange(of: model.replyQuote) {
            if model.replyQuote == nil {
                onQuoteMetrics?(.zero, 0, 0)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("快速派活").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            Spacer()
            Text("esc").font(.system(size: 11)).foregroundStyle(Theme.ink2)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.cardStroke, lineWidth: 1))
        }
    }

    /// 「[● 机器人 ▾] / [对话 ▾] · 用 <模型>」。
    private var crumb: some View {
        HStack(spacing: 8) {
            if let bot = model.current {
                segment(open: model.menu == .bot, action: { model.toggleMenu(.bot) }) {
                    StateDot(bot: bot)
                    Text(bot.name).lineLimit(1)
                    HostTag(host: bot.host)
                }
                Text("/").foregroundStyle(Theme.ink2)
                segment(open: model.menu == .destination, action: { model.toggleMenu(.destination) }) {
                    Text(model.destination.shortLabel).lineLimit(1).truncationMode(.tail)
                }
                if model.destination == .newChat {
                    Text("·").foregroundStyle(Theme.ink2)
                    Button { model.cycleModel(1); model.requestFocus() } label: {
                        Text("用 \(model.modelLabel)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.brand)
                            .padding(.horizontal, 4).padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                    .help("点一下换这段新对话用的模型（列表开着时也能按 ←→）")
                }
            } else {
                Text("现在没有可以派活的机器人").font(.system(size: 14)).foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 0)
        }
    }

    private func segment<L: View>(open: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button { action(); model.requestFocus() } label: {
            HStack(spacing: 6) {
                label()
                Text(open ? "▲" : "▼").font(.system(size: 9)).foregroundStyle(Theme.ink2)
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.chipFill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PressDimStyle())
    }

    /// 列表卡片：高度跟内容走，超过 listMaxHeight 就限制高度、可滚动；键盘移动时选中项滚进视野。
    private func menuCard<C: View>(selection: String, @ViewBuilder content: () -> C) -> some View {
        let rows = content()
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) { rows }
                    .padding(6)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { next in
                        if abs(listHeight - next) >= 0.5 {
                            listHeight = next
                        }
                    }
            }
            .frame(height: min(max(listHeight, 1), effectiveListMaxHeight))
            .onChange(of: selection) { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(selection) } }
            .onAppear { proxy.scrollTo(selection) }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
    }

    private var botRows: some View {
        ForEach(Array(model.bots.enumerated()), id: \.element.id) { i, bot in
            menuRow(on: i == model.selected, action: { model.select(i) }) {
                StateDot(bot: bot)
                Text(bot.name).lineLimit(1)
                HostTag(host: bot.host)
                Spacer(minLength: 8)
                if i < 9 { Text("⌥\(i + 1)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink2) }
            }
            .id("b\(i)")
        }
    }

    @ViewBuilder private var destinationRows: some View {
        let all = model.destinations
        ForEach(Array(all.enumerated()), id: \.offset) { i, d in
            if case .chat = d, i == all.firstIndex(where: { if case .chat = $0 { return true }; return false }) {
                Text("\(model.current?.name ?? "") 的最近对话").font(.system(size: 11)).foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.cardStroke).frame(height: 1) }
            }
            let on = i == model.destinationIndex
            menuRow(on: on, action: { model.pickDestination(i) }) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(rowTitle(d)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        if on && d == .newChat {
                            Text("‹ 用 \(model.modelLabel) ›").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.rowSelectedBar)
                        } else if let p = model.preview(at: i), p.at != nil {
                            HStack(spacing: 5) {
                                Text(TimeText.ago(p.at)).font(.system(size: 11, weight: .regular)).foregroundStyle(Theme.ink2)
                                Text("✓").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.rowSelectedBar)
                            }
                        } else if on {
                            Text("✓").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.rowSelectedBar)
                        }
                    }
                    if let p = model.preview(at: i) { previewLines(p) }
                }
            }
            .id("d\(i)")
        }
    }

    /// 选中那段对话下面的两行短预览（各截成一行）。
    private func previewLines(_ p: ChatPreview) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let you = p.you { Text("你：\(you)").lineLimit(1).truncationMode(.tail) }
            if let it = p.it { Text("它：\(it)").lineLimit(1).truncationMode(.tail) }
        }
        .font(.system(size: 12, weight: .regular)).foregroundStyle(Theme.ink2)
    }

    private func rowTitle(_ d: DispatchDestination) -> String {
        switch d {
        case .home: return "主对话"
        case .newChat: return "＋ 新对话"
        case .chat(_, let title): return title
        }
    }

    private func menuRow<L: View>(on: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button { action(); model.requestFocus() } label: {
            HStack(spacing: 8) { label() }
                .font(.system(size: 14, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.ink : Theme.ink2)
                .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Theme.rowSelectedFill : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(on ? Theme.rowSelectedStroke : Color.clear, lineWidth: 1)
                )
                .overlay(alignment: .leading) {
                    if on {
                        Capsule()
                            .fill(Theme.rowSelectedBar)
                            .frame(width: 3)
                            .padding(.vertical, 5)
                            .padding(.leading, 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var inputBox: some View {
        HStack(alignment: .bottom, spacing: 8) {
            QuickInputEditor(
                text: $model.text,
                placeholder: model.current.map { "说一句要「\($0.name)」做的事，回车发出…" } ?? "现在没有可以派活的机器人",
                isDisabled: model.isSending || model.current == nil,
                focusRequest: model.focusRequest,
                onMultilineChange: { model.inputWrapped = $0 }
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("quickInputBox")) } action: {
                onInputFrames?($0, nil)
            }
            Button { submit(false) } label: {
                if model.isSending { ProgressView().controlSize(.small).frame(width: 52) } else { Text("发送 ↵") }
            }
            .buttonStyle(BrandButtonStyle())
            .fixedSize()
            .disabled(model.isSending || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("quickInputBox")) } action: {
                onInputFrames?(nil, $0)
            }
        }
        .coordinateSpace(name: "quickInputBox")
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.brand.opacity(0.45), lineWidth: 1))
    }

    /// 只在需要时出现：发完（可点开）/ 没发出去的原因 / 主对话在忙 / 新对话用了哪个模型 / VPS 限制。
    @ViewBuilder private var note: some View {
        switch model.phase {
        case .failed(let bot, let why, let canRetry, let uncertain):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                Text(SendErrorText.headline(bot: bot, uncertain: uncertain) + "：\(why)" + (canRetry ? "。按回车重试" : "")).font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .sent(let s):
            Button { open(s.open) } label: {
                HStack(spacing: 6) {
                    Image(systemName: s.warning == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(s.warning == nil ? Theme.green : Theme.warning)
                    Text(s.summary).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text("· 点这里打开").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
        default:
            if let h = model.hint {
                Text(h).font(.system(size: 12.5)).foregroundStyle(model.busyHint != nil ? Theme.green : Theme.ink2)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 机器人状态点：有新回复红色、在忙绿色、空闲灰色（与主面板一致）。
private struct StateDot: View {
    let bot: BotStatus
    var body: some View {
        Circle().fill(bot.hasUnread ? Theme.rust : bot.isBusy ? Theme.green : Theme.ink3).frame(width: 7, height: 7)
    }
}
