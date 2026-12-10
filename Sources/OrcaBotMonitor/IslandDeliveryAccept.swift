import SwiftUI
import OrcaMonitorCore

// MARK: - 就地验收主体（Markdown 正文 + 缩略图 + 三按钮 + 折叠输入框 + 3 秒倒数）

struct IslandAcceptCardBody: View {
    struct Presentation: Equatable {
        var markdown: String
        var imagePaths: [String]
        var showStaticMediaLoading: Bool
        var unreadLoadingText: String?
        var errorReason: String?
    }

    let target: IslandReplyTarget
    let content: AttentionPreviewModel.Content
    let isUnread: Bool
    var showStaticMediaLoading: Bool = false
    /// 卡片高度预算；不传时按屏幕高度给（长回复卡片自动变高，见 IslandUIState.readingBudget）。
    var maxCardBudget: CGFloat? = nil
    var fixedChromeInCard: CGFloat = 56
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    static func canAccept(_ target: IslandReplyTarget) -> Bool {
        target.useHomeFallback || !(target.sessionId?.isEmpty ?? true)
    }

    static func present(content: AttentionPreviewModel.Content, isUnread: Bool, showStaticMediaLoading: Bool) -> Presentation {
        let markdown: String
        let paths: [String]
        var unreadLoadingText: String?
        var errorReason: String?
        switch content {
        case .loaded(let t):
            markdown = t
            paths = DeliveryImages.extract(from: t)
        case .loading(let fallback):
            let trimmed = fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            markdown = trimmed.isEmpty ? (isUnread ? "" : "刚刚忙完。") : trimmed
            paths = showStaticMediaLoading ? [] : DeliveryImages.extract(from: fallback ?? "")
            if !showStaticMediaLoading { unreadLoadingText = "正在读取全文…" }
        case .failed(let fallback, let reason):
            let trimmed = fallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            markdown = trimmed.isEmpty ? (isUnread ? "" : "刚刚忙完。") : trimmed
            paths = DeliveryImages.extract(from: fallback ?? "")
            errorReason = reason
        }
        return Presentation(
            markdown: markdown,
            imagePaths: paths,
            showStaticMediaLoading: showStaticMediaLoading,
            unreadLoadingText: unreadLoadingText,
            errorReason: errorReason
        )
    }

    private var draftKey: String { target.draftKey }
    private var draftText: String { ui.drafts[draftKey] ?? "" }
    private var hasDraft: Bool { !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var entry: IslandSendEntry? { ui.replySends[draftKey] }
    private var mode: IslandAcceptMode? { ui.acceptComposerMode[draftKey] }
    private var isFocused: Bool { ui.focusedDraftKey == draftKey }
    private var cannotResolveTarget: Bool { !Self.canAccept(target) }

    private var presentation: Presentation {
        Self.present(content: content, isUnread: isUnread, showStaticMediaLoading: showStaticMediaLoading)
    }

    private var bodyMarkdown: String { presentation.markdown }
    private var imagePaths: [String] { presentation.imagePaths }

    private var actionBudgetHeight: CGFloat {
        switch entry?.phase {
        case .counting?, .sending?, .sent?:
            return 40
        case .failed?:
            let composerH: CGFloat = mode == nil ? 0 : (6 + IslandInputMetrics.measure(text: draftText, width: 312).height + 6)
            return 30 + 6 + 46 + composerH
        case nil:
            let composerH: CGFloat = mode == nil ? 0 : (6 + IslandInputMetrics.measure(text: draftText, width: 312).height + 6)
            let warnH: CGFloat = cannotResolveTarget ? 20 : 0
            return 30 + composerH + warnH
        }
    }

    private var deliverBoxBudget: CGFloat {
        max(30, (maxCardBudget ?? ui.readingBudget) - fixedChromeInCard - actionBudgetHeight)
    }

    private var mediaHeightWithGap: CGFloat {
        if showStaticMediaLoading { return 74 }
        guard !imagePaths.isEmpty else { return 0 }
        return imagePaths.count == 1 ? 82 : 74
    }

    private var textMaxHeight: CGFloat {
        max(22, deliverBoxBudget - 16 - mediaHeightWithGap)
    }

    private var needsOuterBoxScroll: Bool {
        deliverBoxBudget < (16 + 20 + mediaHeightWithGap)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            deliverBox
            actionSection
        }
    }

    @ViewBuilder
    private var deliverBox: some View {
        let boxContent = VStack(alignment: .leading, spacing: 6) {
            if case .failed(_, let reason) = content {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if case .loading = content, !showStaticMediaLoading {
                Text("正在读取全文…")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.cInk3)
            }

            if !bodyMarkdown.isEmpty {
                if needsOuterBoxScroll {
                    MarkdownView(text: bodyMarkdown, compact: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView {
                        MarkdownView(text: bodyMarkdown, compact: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: textMaxHeight)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            if showStaticMediaLoading || !imagePaths.isEmpty {
                IslandDeliveryMediaView(paths: imagePaths, isLoading: showStaticMediaLoading) { paths, idx in
                    act.openQuickLook(paths, idx)
                }
            }
        }

        Group {
            if needsOuterBoxScroll {
                ScrollView {
                    boxContent
                }
                .frame(maxHeight: max(18, deliverBoxBudget - 12))
                .fixedSize(horizontal: false, vertical: true)
            } else {
                boxContent
            }
        }
        .padding(.trailing, bodyMarkdown.isEmpty ? 0 : 14)
        .padding(.horizontal, 11)
        .padding(.vertical, needsOuterBoxScroll ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            if !bodyMarkdown.isEmpty {
                Button {
                    act.openReader(title: "\(target.botName) · \(target.chatTitle)", markdown: bodyMarkdown)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.cInk2)
                        .frame(width: 20, height: 20)
                        .background(IslandDot().fill(Theme.chipFill))
                        .contentShape(IslandDot())
                }
                .buttonStyle(.plain)
                .help("放大看全文（可复制）")
                .accessibilityLabel("放大看全文")
                .padding(4)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                .fill(isUnread
                    ? AnyShapeStyle(LinearGradient(colors: [Theme.cRustCardTop, Theme.cRustCardBottom], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(Theme.islandSurfaceFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                .strokeBorder(isUnread ? Theme.cRustStroke : Theme.cCardStroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var actionSection: some View {
        switch entry?.phase {
        case .sent(let label, _)?:
            sentBar(label, isAcceptance: entry?.isAcceptance ?? false)
        case .counting(let until)?:
            countingBar(until: until, text: entry?.text ?? "", isAcceptance: entry?.isAcceptance ?? false)
        case .sending?:
            sendingBar
        case .failed(let why, let canRetry, _)?:
            VStack(alignment: .leading, spacing: 6) {
                errorBar(why: why, canRetry: canRetry)
                acceptRow
                if mode != nil { inputRow }
            }
        case nil:
            VStack(alignment: .leading, spacing: 6) {
                if cannotResolveTarget {
                    Text("确定不了要发到哪段对话，先去 Orca 里回")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warning)
                }
                acceptRow
                if mode != nil { inputRow }
            }
        }
    }

    private var acceptRow: some View {
        HStack(spacing: 6) {
            Button("✓ 通过") {
                act.submitAcceptQuick(target, "通过")
            }
            .buttonStyle(IslandAcceptApproveStyle())
            .disabled(cannotResolveTarget)

            Button("要返工") {
                act.setAcceptMode(mode == .rework ? nil : .rework, for: target)
            }
            .buttonStyle(IslandAcceptButtonStyle(active: mode == .rework))
            .disabled(cannotResolveTarget)

            Button("可以合并") {
                act.submitAcceptQuick(target, "可以合并")
            }
            .buttonStyle(IslandAcceptButtonStyle(active: false))
            .disabled(cannotResolveTarget)

            Spacer(minLength: 4)

            Button(mode == .reply ? "收起" : "回复…") {
                act.setAcceptMode(mode == .reply ? nil : .reply, for: target)
            }
            .buttonStyle(IslandTextButton())
            .disabled(cannotResolveTarget)
        }
    }

    private var inputRow: some View {
        let placeholder = mode == .rework
            ? "哪里要返工？（回车发送，3 秒可撤销）"
            : "顺手回一句…（回车发送，3 秒可撤销）"
        return HStack(alignment: .bottom, spacing: 6) {
            IslandReplyEditor(
                text: Binding(
                    get: { ui.drafts[draftKey] ?? "" },
                    set: { act.updateReplyDraft($0, for: draftKey) }
                ),
                placeholder: placeholder,
                shouldFocus: isFocused,
                focusToken: ui.focusToken,
                onRequestFocus: { act.focusReplyInput(draftKey) }
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 9)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandInputFill))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous)
                    .strokeBorder(isFocused ? Theme.cBrand : Theme.islandButtonStroke, lineWidth: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.r(10), style: .continuous)
                    .strokeBorder(isFocused ? Theme.islandInputFocusRing : .clear, lineWidth: 2)
                    .padding(-1)
            )

            Button("发送") { act.submitAcceptComposer(target) }
                .buttonStyle(IslandSendButtonStyle())
                .disabled(!hasDraft || cannotResolveTarget)
        }
    }

    private func countingBar(until: Date, text: String, isAcceptance: Bool) -> some View {
        TimelineView(.periodic(from: until.addingTimeInterval(-act.replyUndoDelay), by: 1)) { ctx in
            let left = max(1, Int(ceil(until.timeIntervalSince(ctx.date))))
            let prefix = isAcceptance ? "已选「\(Summary.oneLine(text, max: 18))」· \(left) 秒后发回"
                                      : "已写「\(Summary.oneLine(text, max: 18))」· \(left) 秒后发出"
            HStack(spacing: 10) {
                Text(prefix)
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.cInk).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("撤销") { act.undoReply(draftKey) }
                    .buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.cCardFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cRustStroke, lineWidth: 1))
    }

    private var sendingBar: some View {
        Text("正在发给 \(target.botName)…")
            .font(.system(size: 12)).foregroundStyle(Theme.cInk2)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.cCardFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cCardStroke, lineWidth: 1))
    }

    private func sentBar(_ label: String, isAcceptance: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
            Text(label).lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.islandApproveText)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandApproveFill))
    }

    private func errorBar(why: String, canRetry: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(why)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.cRust)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if canRetry {
                Button("重试") { act.retryReply(draftKey) }
                    .buttonStyle(IslandSolidMiniButton(fill: Theme.cRustButton))
            } else {
                Button("去 Orca 看 ↗") { act.open(target.jump) }
                    .buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandErrorFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cRustStroke, lineWidth: 1))
    }
}

// MARK: - 按钮样式

private struct IslandAcceptApproveStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.islandApproveText)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                    .fill(Theme.islandApproveFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                    .strokeBorder(hover ? Theme.islandApproveText : Theme.islandApproveStroke, lineWidth: 1)
            )
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.38)
            .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
            .onHover { hover = $0 }
    }
}

private struct IslandAcceptButtonStyle: ButtonStyle {
    let active: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(active ? Theme.islandBrandText : Theme.cInk)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                    .fill(active ? Theme.islandReworkActiveFill : (hover ? Theme.islandRowHoverFill : Theme.islandSurfaceFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                    .strokeBorder(active || hover ? Theme.cBrand : Theme.islandButtonStroke, lineWidth: 1)
            )
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.38)
            .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
            .onHover { hover = $0 }
    }
}
