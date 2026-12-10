import SwiftUI
import OrcaMonitorCore

/// 岛上的派活卡：把控制器的派活状态（倒数 / 发送 / 结果）和输入焦点接到 `IslandDispatchCard`。
struct IslandDispatchPane: View {
    @ObservedObject var state: IslandDispatchState
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions
    let compact: Bool

    var body: some View {
        IslandDispatchCard(
            model: state.model,
            status: state.send?.phase,
            pendingText: state.send?.request?.rawText ?? state.send?.request?.text,
            pendingAttachmentsCount: state.send?.request?.attachments.count ?? 0,
            pendingBotName: state.send?.request?.bot.name,
            attachments: state.attachments,
            missingBotName: state.missingBotName,
            dropError: state.dropError,
            compact: compact,
            isExternal: ui.isExternal,
            isFocused: ui.focusedDraftKey == IslandDispatchState.draftKey,
            focusToken: ui.focusToken,
            undoDelay: act.replyUndoDelay,
            onRequestFocus: { act.focusDispatchInput() },
            onSubmit: { act.submitDispatch($0) },
            onUndo: { act.undoDispatch() },
            onRetry: { act.retryDispatch() },
            onEdited: { act.dispatchEdited() },
            onOpen: { act.open($0) },
            onRemoveAttachment: { act.removeAttachment($0) },
            onPreviewAttachment: { act.previewAttachment(at: $0) },
            onSwitchLocalBot: { act.switchToLocalBot() },
            onCapture: { act.triggerScreenCapture() },
            onPickFiles: { act.pickAttachmentFiles() },
            onBotChanged: { act.dispatchSelectionChanged() }
        )
    }
}

/// 页签最右固定的「派活」入口：深青字，选中时深青底白字（深青只给品牌和主按钮）。
struct IslandDispatchTabPill: View {
    let active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text("派活")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? Theme.cOnBrand : Theme.islandBrandText)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: Theme.r(7), style: .continuous)
                    .fill(active ? Theme.cBrand : (hover ? Theme.islandTabHover : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("在刘海里直接给机器人派活（⌥ 空格也能呼出）")
    }
}
