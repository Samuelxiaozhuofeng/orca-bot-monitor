import SwiftUI

/// 从「回复」进入快速派活时，显示在输入框上方的「它刚才说」引用区：
/// 样式弱于主输入框、左侧引用竖条区分；默认展示约 6～8 行高度，超长区内滚动，可一键收起成一行摘要再展开。
struct QuickReplyQuoteView: View {
    let quote: QuickDispatchModel.ReplyQuote
    let collapsed: Bool
    let maxBodyHeight: CGFloat
    let onToggle: () -> Void
    /// 记录引用区正文内容高度与当前可视高度（供自动化布局检查验证可滚动与不撑破）。
    var onMetricsChange: ((CGFloat, CGFloat) -> Void)? = nil

    @State private var bodyHeight: CGFloat = 24
    @State private var hoverToggle = false

    private var visibleBodyHeight: CGFloat {
        min(max(bodyHeight, 20), maxBodyHeight)
    }

    var body: some View {
        Group {
            if collapsed {
                collapsedRow
            } else {
                expandedBox
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.replyQuoteFill))
        .overlay(shape.strokeBorder(Theme.cardStroke, lineWidth: 1))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Theme.quoteBar)
                .frame(width: 3)
                .padding(.vertical, collapsed ? 6 : 8)
                .padding(.leading, 5)
        }
        .clipShape(shape)
        .onChange(of: collapsed) {
            if collapsed { onMetricsChange?(bodyHeight, 0) }
        }
        .onChange(of: quote.text) {
            bodyHeight = 24
        }
    }

    private var collapsedRow: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                Text("\(quote.botName) 刚才说：")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(quote.oneLineSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.replyQuoteInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                toggleLabel(title: "展开", icon: "chevron.down")
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hoverToggle = $0 }
        .help("展开查看刚才的回复全文")
    }

    private var expandedBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                    Text("\(quote.botName) 刚才说")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    toggleLabel(title: "收起", icon: "chevron.up")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hoverToggle = $0 }
            .help("收起成一行摘要")

            ScrollView(.vertical) {
                MarkdownView(text: quote.text, compact: true, bodyColor: Theme.replyQuoteInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 2)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { next in
                        if abs(bodyHeight - next) >= 0.5 {
                            bodyHeight = next
                        }
                        onMetricsChange?(next, min(max(next, 20), maxBodyHeight))
                    }
            }
            .id(quote.text)
            .scrollIndicators(.automatic)
            .frame(height: visibleBodyHeight)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
    }

    private func toggleLabel(title: String, icon: String) -> some View {
        HStack(spacing: 3) {
            Text(title)
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(hoverToggle ? Theme.ink : Theme.ink2)
        .fixedSize()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }
}
