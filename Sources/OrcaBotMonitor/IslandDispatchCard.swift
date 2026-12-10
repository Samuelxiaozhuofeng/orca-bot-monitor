import SwiftUI
import OrcaMonitorCore

/// 刘海「派活」页与空闲主页卡新增的配色。只在这里定义，别处不写死色值。
/// 语义：锈红只给等你，绿只给正在干，深青给品牌和主按钮。
extension Theme {
    /// 下拉列表底 / 选择按钮展开时（原型 --m-surface-hover）。
    static let islandRowHoverFill = Color.dyn(0xFFFFFF, 0xFFFFFF, la: 0.96, da: 0.10)
    /// 下拉列表选中项（原型 --m-btn-hover）。
    static var islandPickFill: Color { IslandTheme.current == .pixel ? Color.dyn(0x6BFF95, 0x6BFF95, la: 0.16, da: 0.16) : Color.dyn(0x204F5C, 0x5BA3B5, la: 0.08, da: 0.18) }
    /// 深青文字（原型 --m-brand-text）：深色下提亮才看得清。
    static var islandBrandText: Color { IslandTheme.current == .pixel ? Color.dyn(0x6BFF95, 0x6BFF95) : Color.dyn(0x204F5C, 0x72C1D6) }
}

/// 刘海展开卡「派活」页（也是空闲主页卡的上半部分）。
/// 由与快速派活小窗**同一个** `QuickDispatchModel` 驱动（选机器人 / 目的地 / 模型 / 输入文字都在它身上），
/// 发送进度由岛自己的 `IslandDispatchPhase` 展示（3 秒倒数可撤销），视图本身不发送。
struct IslandDispatchCard: View {
    @ObservedObject var model: QuickDispatchModel
    var status: IslandDispatchPhase? = nil
    /// 倒数中显示的那句话（按回车那一刻定死的原始输入文字）。
    var pendingText: String? = nil
    var pendingAttachmentsCount: Int = 0
    var pendingBotName: String? = nil
    /// 派活卡当前挂载的本机附件（输入框正上方）。
    var attachments: [DispatchAttachment] = []
    /// 当前选中的机器人从最新列表消失时的提示名。
    var missingBotName: String? = nil
    /// 截屏或附件落盘失败时的提示。
    var dropError: String? = nil
    /// 空闲主页卡里用：不显示底部「键位提示 + 打开 Orca」一行（外接屏或带附件时照常显示）。
    var compact = false
    var isExternal = false
    var isFocused = false
    var focusToken = 0
    var undoDelay: TimeInterval = 3
    /// 下拉列表最高多高（原型 156pt，超出在卡片内滚动）。
    var listMaxHeight: CGFloat = 156
    var onRequestFocus: () -> Void = {}
    var onSubmit: (_ forceNew: Bool) -> Void = { _ in }
    var onUndo: () -> Void = {}
    var onRetry: () -> Void = {}
    var onEdited: () -> Void = {}
    var onOpen: (JumpTarget) -> Void = { _ in }
    var onRemoveAttachment: (DispatchAttachment) -> Void = { _ in }
    var onPreviewAttachment: (Int) -> Void = { _ in }
    var onSwitchLocalBot: () -> Void = {}
    var onCapture: () -> Void = {}
    var onPickFiles: () -> Void = {}
    var onBotChanged: () -> Void = {}

    @State private var listHeight: CGFloat = 0

    private var vpsBlocked: Bool { Self.isVPSBlocked(bot: model.current, attachments: attachments) }
    private var canSend: Bool {
        guard model.current != nil, missingBotName == nil, !vpsBlocked else { return false }
        return !attachments.isEmpty || !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            pickerBar.padding(.bottom, 7)
            switch model.menu {
            case .bot: dropdown(selection: "b\(model.selected)") { botRows }.padding(.bottom, 7)
            case .destination: dropdown(selection: "d\(model.destinationIndex)") { destinationRows }.padding(.bottom, 7)
            case nil:
                if let p = collapsedPreview { previewLines(p).padding(.horizontal, 2).padding(.bottom, 7) }
            }
            if !attachments.isEmpty {
                IslandAttachmentStrip(
                    attachments: attachments,
                    dimmed: vpsBlocked,
                    onRemove: onRemoveAttachment,
                    onPreview: onPreviewAttachment,
                    onCapture: onCapture,
                    onPickFiles: onPickFiles
                )
                .padding(.bottom, 7)
            }
            if vpsBlocked {
                IslandVPSAttachmentWarning(onSwitchLocal: onSwitchLocalBot)
                    .padding(.bottom, 7)
            }
            if let missing = missingBotName {
                missingBotBar(missing).padding(.bottom, 7)
            }
            if let dropError {
                dropErrorBar(dropError).padding(.bottom, 7)
            }
            switch Self.shown(status, modelSending: model.isSending) {
            case .counting(let until)?: countingBar(until)
            case .sending?: sendingBar
            case .sent(let s)? where s.warning != nil:
                // 开新对话回执不对劲：警告留着可点开，下面照常能输入下一件（开始输入或发下一件时让位）。
                sentBar(s).padding(.bottom, 6)
                composer
            case .sent(let s)?: sentBar(s)
            case .failed(let bot, let why, let canRetry, let uncertain)?:
                errorBar(bot: bot, why: why, canRetry: canRetry, uncertain: uncertain).padding(.bottom, 6)
                composer
            case nil:
                composer
                if !vpsBlocked && missingBotName == nil, let n = Self.note(model) { noteRow(n) }
            }
            if !compact || isExternal || !attachments.isEmpty { footer.padding(.top, 6) }
        }
        .onChange(of: model.text) { model.edited(); onEdited() }
        .onChange(of: model.selected) { onBotChanged() }
    }

    /// 岛自己没有在途的派活、但共享模型正在发（小窗刚发出还没回执）：也显示「发送中」，不给可点的发送。
    static func shown(_ status: IslandDispatchPhase?, modelSending: Bool) -> IslandDispatchPhase? {
        if status?.isInFlight != true && modelSending { return .sending }
        return status
    }

    // MARK: - 顶部「● 机器人 ▾ / 对话 ▾ · 用 它自己 ▾」

    private var pickerBar: some View {
        HStack(spacing: 5) {
            if let bot = model.current {
                pickerButton(open: model.menu == .bot, action: { model.toggleMenu(.bot) }) {
                    Self.dot(bot)
                    Text(bot.name).lineLimit(1)
                    if bot.host.isRemote { IslandVPSBadge() }
                }
                Text("/").font(.system(size: 12)).foregroundStyle(Theme.cInk3)
                pickerButton(open: model.menu == .destination, action: { model.toggleMenu(.destination) }) {
                    Text(Self.title(model.destination)).lineLimit(1).truncationMode(.tail)
                }
                .layoutPriority(-1)
                if model.destination == .newChat {
                    Button { model.cycleModel(1) } label: {
                        Text("· 用 \(model.modelLabel) ▾").font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.islandBrandText).lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                    .help("点一下换这段新对话用的模型（对话列表开着时也能按 ←→）")
                    .fixedSize()
                }
            } else {
                Text("现在没有可以派活的机器人").font(.system(size: 12)).foregroundStyle(Theme.cInk2)
            }
            Spacer(minLength: 0)
        }
    }

    private func pickerButton<L: View>(open: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                label()
                Text("▾").opacity(0.6)
            }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cInk)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                .fill(open ? Theme.islandRowHoverFill : Theme.islandButtonFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                .strokeBorder(open ? Theme.cBrand : Theme.islandButtonStroke, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
        }
        .buttonStyle(PressDimStyle())
    }

    // MARK: - 卡片内下拉列表（限高可滚动）

    private func dropdown<C: View>(selection: String, @ViewBuilder content: () -> C) -> some View {
        let rows = content()
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) { rows }
                    .padding(4)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { h in
                        if abs(listHeight - h) >= 0.5 { listHeight = h }
                    }
            }
            .frame(height: min(max(listHeight, 1), listMaxHeight))
            .onChange(of: selection) { proxy.scrollTo(selection) }
            .onAppear { proxy.scrollTo(selection) }
        }
        .background(RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous).fill(Theme.islandRowHoverFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous).strokeBorder(Theme.cCardStroke, lineWidth: 1))
    }

    private var botRows: some View {
        let hasAtt = !attachments.isEmpty
        return ForEach(Array(model.bots.enumerated()), id: \.element.id) { i, bot in
            option(on: i == model.selected, action: { model.select(i) }) {
                HStack(spacing: 6) {
                    Self.dot(bot)
                    Text(bot.name).lineLimit(1)
                    if bot.host.isRemote { IslandVPSBadge() }
                    Spacer(minLength: 6)
                    let blocked = hasAtt && bot.host.isRemote
                    Text(Self.botRowTrailingText(bot, hasAttachments: hasAtt))
                        .font(.system(size: 11))
                        .foregroundStyle(blocked ? Theme.islandAmberInk : Theme.cInk3)
                }
            }
            .id("b\(i)")
        }
    }

    private var destinationRows: some View {
        let all = model.destinations
        return ForEach(Array(all.enumerated()), id: \.offset) { i, d in
            option(on: i == model.destinationIndex, action: { model.pickDestination(i) }) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(Self.title(d)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 6)
                        if Self.isBusy(d, bot: model.current, chats: model.chats) {
                            Text("在忙·会排队").font(.system(size: 10.5)).foregroundStyle(Theme.cGreen)
                        }
                    }
                    if let p = model.preview(at: i) { previewLines(p) }
                }
            }
            .id("d\(i)")
        }
    }

    private func option<L: View>(on: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label()
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.cInk)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.r(7), style: .continuous).fill(on ? Theme.islandPickFill : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 「你：…」「它：…」两行短预览（各一行截断）。
    private func previewLines(_ p: ChatPreview) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let you = p.you { Text("你：\(you)").lineLimit(1).truncationMode(.tail) }
            if let it = p.it { Text("它：\(it)").lineLimit(1).truncationMode(.tail) }
        }
        .font(.system(size: 11)).foregroundStyle(Theme.cInk2)
    }

    /// 列表收起时、无附件且选中的是主对话 / 已有对话：在选择行下面直接给两行短预览（＋新对话与带附件时收起让位）。
    private var collapsedPreview: ChatPreview? {
        guard attachments.isEmpty, model.destination != .newChat, status == nil else { return nil }
        return model.chats?.chat(for: model.destination)?.preview
    }

    // MARK: - 输入框与提示

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            HStack(alignment: .bottom, spacing: 4) {
                IslandReplyEditor(
                    text: $model.text,
                    placeholder: Self.placeholder(bot: model.current, destination: model.destination,
                                                  hasAttachments: !attachments.isEmpty),
                    shouldFocus: isFocused,
                    focusToken: focusToken,
                    onRequestFocus: onRequestFocus
                )
                .frame(maxWidth: .infinity)
                Button(action: onCapture) {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.cInk3)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressDimStyle())
                .padding(.bottom, 2)
                .help("框选截屏丢进来（⌃⇧A）")
            }
            .padding(.leading, 9).padding(.trailing, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandInputFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous)
                .strokeBorder(isFocused ? Theme.cBrand : Theme.islandButtonStroke, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                .strokeBorder(isFocused ? Theme.islandInputFocusRing : .clear, lineWidth: 2).padding(-1))
            Button("发送") { onSubmit(false) }
                .buttonStyle(IslandSendButtonStyle())
                .disabled(!canSend)
        }
    }

    private func missingBotBar(_ name: String) -> some View {
        HStack(spacing: 8) {
            Text("「\(name)」已不在列表里，草稿和附件已保留；请换一个机器人再发")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.islandAmberInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("选机器人") { model.toggleMenu(.bot) }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.cInk)
                .padding(.horizontal, 8).padding(.vertical, 3.5)
                .background(RoundedRectangle(cornerRadius: Theme.r(6), style: .continuous).fill(Theme.islandInputFill))
                .overlay(RoundedRectangle(cornerRadius: Theme.r(6), style: .continuous).strokeBorder(Theme.islandAmberStroke, lineWidth: 1))
                .buttonStyle(PressDimStyle())
                .fixedSize()
        }
        .modifier(DispatchBar(fill: Theme.islandAmberFill, stroke: Theme.islandAmberStroke))
    }

    private func dropErrorBar(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.cRust)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(DispatchBar(fill: Theme.islandErrorFill, stroke: Theme.cRustStroke))
    }

    private func noteRow(_ n: (text: String, busy: Bool)) -> some View {
        HStack(spacing: 5) {
            if n.busy { IslandDot().fill(Theme.cGreen).frame(width: 5.5, height: 5.5) }
            Text(n.text).font(.system(size: 11)).foregroundStyle(Theme.cInk2)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 5)
    }

    private func countingBar(_ until: Date) -> some View {
        let summary = Self.countingSummary(rawText: pendingText ?? model.text,
                                           attachmentsCount: pendingAttachmentsCount,
                                           botName: pendingBotName ?? model.current?.name)
        return TimelineView(.periodic(from: until.addingTimeInterval(-undoDelay), by: 1)) { ctx in
            let left = max(1, Int(ceil(until.timeIntervalSince(ctx.date))))
            HStack(spacing: 4) {
                Text(summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.cInk).lineLimit(1).truncationMode(.tail)
                Text("· \(left) 秒后发出")
                    .font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.cInk).fixedSize()
                Spacer(minLength: 4)
                Button("撤销", action: onUndo).buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .modifier(DispatchBar(fill: Theme.cCardFill, stroke: Theme.cRustStroke))
    }

    private var sendingBar: some View {
        Text("正在发出…").font(.system(size: 12.5)).foregroundStyle(Theme.cInk2)
            .modifier(DispatchBar(fill: Theme.cCardFill, stroke: Theme.cCardStroke))
    }

    private func sentBar(_ s: QuickDispatchModel.Sent) -> some View {
        Button { onOpen(s.open) } label: {
            HStack(spacing: 7) {
                Image(systemName: s.warning == nil ? "checkmark" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(s.warning == nil ? Theme.cGreen : Theme.warning)
                Text(s.summary).font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(s.warning == nil ? Theme.cGreen : Theme.cInk).lineLimit(2)
                Spacer(minLength: 4)
                Text("打开 ↗").font(.system(size: 11)).foregroundStyle(Theme.cInk2)
            }
            .modifier(DispatchBar(fill: Theme.islandSentFill, stroke: .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
    }

    private func errorBar(bot: String, why: String, canRetry: Bool, uncertain: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(SendErrorText.headline(bot: bot, uncertain: uncertain) + "：\(why)")
                .font(.system(size: 12)).foregroundStyle(Theme.cRust).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if canRetry {
                Button("重试", action: onRetry).buttonStyle(IslandSolidMiniButton(fill: Theme.cRustButton))
            } else if let bot = model.current {
                Button("去 Orca 看 ↗") { onOpen(bot.jump) }.buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .modifier(DispatchBar(fill: Theme.islandErrorFill, stroke: Theme.cRustStroke))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(Self.footerHint(isExternal: isExternal)).font(.system(size: 11)).foregroundStyle(Theme.cInk3).lineLimit(1)
            Spacer(minLength: 0)
            Button("打开 Orca ↗") { onOpen(model.current?.jump ?? .appOnly) }.buttonStyle(IslandTextButton(primary: true))
        }
    }

    // MARK: - 纯函数（便于单测）

    /// 机器人状态点：在忙绿、其余灰（锈红只给「等你」，这里不用）。
    static func dot(_ bot: BotStatus) -> some View {
        IslandDot().fill(bot.isBusy ? Theme.cGreen : Theme.cInk3).frame(width: 6.5, height: 6.5)
    }

    static func title(_ d: DispatchDestination) -> String {
        switch d {
        case .home: return "主对话"
        case .newChat: return "＋新对话"
        case .chat(_, let t): return t
        }
    }

    /// 这段对话本身在忙（发过去会排队）：主对话看主对话编号，已有对话看自己的编号；新对话永远不忙。
    static func isBusy(_ d: DispatchDestination, bot: BotStatus?, chats: ChatList?) -> Bool {
        guard let bot else { return false }
        switch d {
        case .home: return chats?.homeId.map { bot.workingChatIds.contains($0) } ?? false
        case .newChat: return false
        case .chat(let id, _): return bot.workingChatIds.contains(id)
        }
    }

    static func placeholder(bot: BotStatus?, destination: DispatchDestination, hasAttachments: Bool = false) -> String {
        guard let bot else { return "现在没有可以派活的机器人" }
        if hasAttachments { return "补充一句话（可选，直接回车也能发）…" }
        if destination == .newChat { return "给 \(bot.name) 开新对话派活（←→ 换人，↑↓ 换对话）" }
        return "发到 \(bot.name) · \(title(destination))…"
    }

    static func isVPSBlocked(bot: BotStatus?, attachments: [DispatchAttachment]) -> Bool {
        !attachments.isEmpty && bot?.host.isRemote == true
    }

    static func botRowTrailingText(_ bot: BotStatus, hasAttachments: Bool) -> String {
        if hasAttachments && bot.host.isRemote { return "无法收本机图" }
        return bot.isBusy ? "正在干活" : "空闲"
    }

    static func footerHint(isExternal: Bool) -> String {
        isExternal
            ? "外接屏用 ⌃⇧A 截屏丢进来 · Tab 换人 · Esc 收起"
            : "⌃⇧A 截屏丢进来 · Tab 换人 · Esc 收起"
    }

    static func countingSummary(rawText: String, attachmentsCount: Int, botName: String?) -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachmentsCount <= 0 {
            return "已写「\(Summary.oneLine(trimmed, max: 18))」"
        }
        if trimmed.isEmpty {
            if let botName, !botName.isEmpty { return "发给 \(botName)（附 \(attachmentsCount) 项）" }
            return "已附 \(attachmentsCount) 项"
        }
        return "已写「\(Summary.oneLine(trimmed, max: 10))」+ \(attachmentsCount) 附件"
    }

    /// 输入框下面那行提示：主对话在忙会排队（绿点）> 新对话说明 > VPS 限制。
    /// 已有对话的「你 / 它」两行预览在选择行下面（或下拉列表里）直接显示，不再重复「它上次回：…」。
    static func note(_ model: QuickDispatchModel) -> (text: String, busy: Bool)? {
        if let b = model.busyHint { return (b, true) }
        guard let bot = model.current else { return nil }
        if model.destination == .newChat {
            if model.helper.modelName != nil, let h = model.hint { return (h, false) }
            return ("将开启一段新对话 · ⌘↵ 也可随时开新对话发", false)
        }
        if bot.host.isRemote { return ("VPS 上的机器人暂不提供新对话，只能发到主对话或已有对话", false) }
        return nil
    }
}

private struct DispatchBar: ViewModifier {
    let fill: Color, stroke: Color
    func body(content: Content) -> some View {
        content.padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }
}
