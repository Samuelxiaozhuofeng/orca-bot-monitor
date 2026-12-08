import SwiftUI

/// 列表顶上的提示条：某台机器读取中 / 连不上、系统没允许通知等。
/// 守卫：`Tests/OrcaBotMonitorTests/PanelNoticesTests.swift`。
struct PanelNotice: Identifiable, Equatable {
    enum Kind { case loading, warning, info }
    var kind: Kind
    var text: String
    var id: String { text }

    /// 齿轮里关掉「扫描 VPS」时的轻提示（不是异常，不配警告三角）。
    static let vpsScanOff = PanelNotice(kind: .info, text: "没在看 VPS（齿轮里可打开）")

    /// 数据层给的是现成的一句话（「VPS 暂时连不上」「VPS 读取中…」）；这里只决定配转圈还是配提醒图标。
    static func forHosts(_ notes: [String]) -> [PanelNotice] {
        notes.map { PanelNotice(kind: $0.contains("读取中") ? .loading : .warning, text: $0) }
    }
}

/// 一条提示：不抢眼，但看得清。可带一个「去处理」的动作。
struct NoticeRow: View {
    let notice: PanelNotice
    var actionTitle: String?
    var action: (() -> Void)?
    @State private var hover = false

    var body: some View {
        if let action, let actionTitle {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    label
                    Spacer(minLength: 8)
                    Text(actionTitle).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                }
                .modifier(NoticeChrome(hover: hover))
            }
            .buttonStyle(PressDimStyle())
            .onHover { hover = $0 }
            .help(actionTitle)
        } else {
            label.modifier(NoticeChrome(hover: false))
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                switch notice.kind {
                case .loading: ProgressView().controlSize(.mini)
                case .warning:
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        .foregroundStyle(Theme.warning)
                case .info:
                    Image(systemName: "info.circle").font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                }
            }
            .frame(width: 14)
            Text(notice.text).font(.system(size: 13)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct NoticeChrome: ViewModifier {
    var hover: Bool
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Theme.pressed : Theme.hover))
            .contentShape(Rectangle())
    }
}

/// 整个列表没东西可显示时，该说哪句话。
/// 关键：只要还有机器没读到（读取中 / 连不上 / 没读全），就不能说「现在没什么事」——那台机器上可能正有事。
/// 守卫：`Tests/OrcaBotMonitorTests/PanelNoticesTests.swift`。
enum EmptyKind: Equatable {
    /// 第一轮还没读回来
    case loading
    /// 本机 Orca 连不上
    case localDown
    /// 读到的部分是空的，但还有机器没读到
    case partial
    /// 全都读到了，确实没事
    case calm

    static func decide(loaded: Bool, localDown: Bool, hasHostNotices: Bool) -> EmptyKind {
        if !loaded { return .loading }
        if localDown { return .localDown }
        return hasHostNotices ? .partial : .calm
    }
}

/// 整个列表没东西可显示时的样子：一个淡图标、一句话、可选一个按钮。
struct BigState: View {
    var symbol: String?
    let title: String
    var subtitle: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Theme.ink3)
                    .padding(.bottom, 4)
            } else {
                ProgressView().controlSize(.small).padding(.bottom, 4)
            }
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
            }
            if let action, let actionTitle {
                Button(action: action) {
                    Text(actionTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.onBrand)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brand))
                }
                .buttonStyle(PressDimStyle()).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 30)
    }
}
