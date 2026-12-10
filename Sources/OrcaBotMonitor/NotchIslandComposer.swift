import SwiftUI
import OrcaMonitorCore

/// 展开卡顶部极简轻页签（约 26pt 高，无重边框）：只显示当前有内容的类别（拍板 / 未读 / 在忙 / 刚忙完），
/// 各带语义圆点和数量；只有一类时也显示这一个页签。
struct IslandTopTabs: View {
    let state: NotchIsland
    let activeTab: NotchIsland.Tab
    let decisionCountOverride: Int
    let unreadCountOverride: Int
    let onSelect: (NotchIsland.Tab) -> Void

    private struct TabItem: Identifiable {
        var id: NotchIsland.Tab { tab }
        var tab: NotchIsland.Tab
        var label: String
        var count: Int
    }

    private var tabs: [TabItem] {
        var out: [TabItem] = []
        let decCount = max(state.decisionPages.count, decisionCountOverride)
        let unrCount = max(state.unreadPages.count, unreadCountOverride)
        if decCount > 0 { out.append(TabItem(tab: .decision, label: "拍板", count: decCount)) }
        if unrCount > 0 { out.append(TabItem(tab: .unread, label: "未读", count: unrCount)) }
        if !state.busy.isEmpty { out.append(TabItem(tab: .busy, label: "在忙", count: state.busy.count)) }
        let recCount = max(state.recent.count, state.justDone != nil ? 1 : 0)
        if recCount > 0 { out.append(TabItem(tab: .recent, label: "刚忙完", count: recCount)) }
        return out
    }

    var body: some View {
        let items = tabs
        // 「派活」固定在最右，岛有内容时总在（所以这一行总出现）。
        Group {
            HStack(spacing: 3) {
                ForEach(items) { item in
                    IslandTabPill(tab: item.tab, label: item.label, count: item.count, active: activeTab == item.tab) {
                        onSelect(item.tab)
                    }
                }
                Spacer(minLength: 0)
                IslandDispatchTabPill(active: activeTab == .dispatch) { onSelect(.dispatch) }
            }
            .frame(minHeight: 26)
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.cCardStroke).frame(height: 1)
            }
            .padding(.bottom, 6)
        }
    }
}

private struct IslandTabPill: View {
    let tab: NotchIsland.Tab
    let label: String
    let count: Int
    let active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                dot
                Text(label)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Theme.cInk : (hover ? Theme.cInk : Theme.cInk2))
                Text("\(count)")
                    .font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(active ? Theme.cInk2 : Theme.cInk3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: Theme.r(7), style: .continuous)
                    .fill(active ? Theme.islandTabActive : (hover ? Theme.islandTabHover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    @ViewBuilder private var dot: some View {
        switch tab {
        case .decision:
            IslandDot().fill(Theme.cRust).frame(width: 5.5, height: 5.5)
        case .unread:
            IslandDot().strokeBorder(Theme.cRust, lineWidth: 1.4).frame(width: 5.5, height: 5.5)
        case .busy:
            IslandDot().fill(Theme.cGreen).frame(width: 5.5, height: 5.5)
        case .recent:
            IslandDot().fill(Theme.cInk3).frame(width: 5.5, height: 5.5)
        case .dispatch:
            EmptyView()
        }
    }
}

/// 岛内统一回复输入区（未读直接回、在忙追加一句、刚忙完接话共用）：
/// 上方固定一行「回复 <机器人名> [VPS] · <对话名>」，支持 1～4 行自动增高、3 秒撤销、失败重试 / 结果不明去 Orca 看。
struct IslandReplyComposer: View {
    let target: IslandReplyTarget
    let placeholder: String
    var queueHint: String? = nil
    var inRow: Bool = false
    @ObservedObject var ui: IslandUIState
    let act: IslandViewActions

    private var draftText: String { ui.drafts[target.draftKey] ?? "" }
    private var hasDraft: Bool { !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var entry: IslandSendEntry? { ui.replySends[target.draftKey] }
    private var isFocused: Bool { ui.focusedDraftKey == target.draftKey }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if inRow {
                Rectangle().fill(Theme.cCardStroke).frame(height: 1).padding(.bottom, 2)
            }
            switch entry?.phase {
            case .sent(let label, _)?:
                sentBar(label)
            case .counting(let until)?:
                countingBar(until: until, text: entry?.text ?? "")
            case .sending?:
                sendingBar
            case .failed(let why, let canRetry, _)?:
                targetBar
                errorBar(why: why, canRetry: canRetry)
                inputRow
                if let queueHint { queueHintRow(queueHint) }
            case nil:
                targetBar
                inputRow
                if let queueHint { queueHintRow(queueHint) }
            }
        }
        .padding(.top, inRow ? 6 : 2)
    }

    private var targetBar: some View {
        HStack(spacing: 5) {
            Text("回复").font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
            Text(target.botName).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.cInk).lineLimit(1)
            if target.isRemote {
                Text("VPS").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.cInk2)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: Theme.r(4)).fill(Theme.islandButtonStroke))
            }
            Text("· \(target.chatTitle)").font(.system(size: 11.5)).foregroundStyle(Theme.cInk2)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if hasDraft {
                Text("草稿已保留")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.cMarkdownLink)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(IslandPill().fill(Theme.islandDraftPillFill))
                    .fixedSize()
            }
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            IslandReplyEditor(
                text: Binding(
                    get: { ui.drafts[target.draftKey] ?? "" },
                    set: { act.updateReplyDraft($0, for: target.draftKey) }
                ),
                placeholder: placeholder,
                shouldFocus: isFocused,
                focusToken: ui.focusToken,
                onRequestFocus: { act.focusReplyInput(target.draftKey) }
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

            Button("发送") { act.submitReply(target) }
                .buttonStyle(IslandSendButtonStyle())
                .disabled(!hasDraft)
        }
    }

    private func queueHintRow(_ hint: String) -> some View {
        HStack(spacing: 5) {
            IslandDot().fill(Theme.cGreen).frame(width: 5.5, height: 5.5)
            Text(hint).font(.system(size: 11)).foregroundStyle(Theme.cInk2).lineLimit(1)
            Spacer(minLength: 4)
            Text("Esc 收起").font(.system(size: 10.5)).foregroundStyle(Theme.cInk3).fixedSize()
        }
    }

    private func countingBar(until: Date, text: String) -> some View {
        TimelineView(.periodic(from: until.addingTimeInterval(-act.replyUndoDelay), by: 1)) { ctx in
            let left = max(1, Int(ceil(until.timeIntervalSince(ctx.date))))
            HStack(spacing: 10) {
                Text("已写「\(Summary.oneLine(text, max: 18))」· \(left) 秒后发出")
                    .font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.cInk).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button("撤销") { act.undoReply(target.draftKey) }
                    .buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.cCardFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cRustStroke, lineWidth: 1))
    }

    private var sendingBar: some View {
        Text("正在发给 \(target.botName)…")
            .font(.system(size: 12.5)).foregroundStyle(Theme.cInk2)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.cCardFill))
            .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cCardStroke, lineWidth: 1))
    }

    private func sentBar(_ label: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
            Text(label).lineLimit(1)
        }
        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.cGreen)
        .padding(.horizontal, 11).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandSentFill))
    }

    private func errorBar(why: String, canRetry: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(why)
                .font(.system(size: 12))
                .foregroundStyle(Theme.cRust)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if canRetry {
                Button("重试") { act.retryReply(target.draftKey) }
                    .buttonStyle(IslandSolidMiniButton(fill: Theme.cRustButton))
            } else {
                Button("去 Orca 看 ↗") { act.open(target.jump) }
                    .buttonStyle(IslandOutlineButton(tint: Theme.cRust))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandErrorFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).strokeBorder(Theme.cRustStroke, lineWidth: 1))
    }
}

struct IslandSendButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.cOnBrand)
            .frame(height: 30)
            .padding(.horizontal, 13)
            .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.cBrand))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

struct IslandSolidMiniButton: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.cOnBrand)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Theme.r(7), style: .continuous).fill(fill))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .contentShape(Rectangle())
    }
}
