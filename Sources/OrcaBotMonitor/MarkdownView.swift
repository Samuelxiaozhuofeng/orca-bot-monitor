import SwiftUI
import OrcaMonitorCore

/// 浮卡与引用区共用的 Markdown 渲染视图：块级结构由 `MarkdownParser` 拆解，行内样式用 `AttributedString(markdown:)`。
struct MarkdownView: View {
    let text: String
    var muted: Bool = false
    var compact: Bool = false
    var bodyColor: Color? = nil

    var body: some View {
        MarkdownBlocksView(blocks: MarkdownParser.parse(text), muted: muted, compact: compact, bodyColor: bodyColor)
            .textSelection(.enabled)
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let muted: Bool
    var compact: Bool = false
    var bodyColor: Color? = nil

    private var baseFontSize: CGFloat { compact ? 12.5 : 13.5 }
    private var lineSpacing: CGFloat { compact ? 2.5 : 3 }
    private var primaryColor: Color { muted ? Theme.ink2 : (bodyColor ?? Theme.ink) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                blockView(block, isFirst: idx == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            InlineMarkdownText(raw: text, fontSize: headingSize(level), weight: .bold, color: primaryColor, lineSpacing: lineSpacing)
                .padding(.top, isFirst ? 0 : (level <= 2 ? (compact ? 2 : 4) : (compact ? 1 : 2)))

        case .paragraph(let text):
            InlineMarkdownText(raw: text, fontSize: baseFontSize, weight: .regular, color: primaryColor, lineSpacing: lineSpacing)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: compact ? 3.5 : 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        bulletMarker(checked: item.checked)
                            .frame(width: 12, alignment: .center)
                        InlineMarkdownText(raw: item.text, fontSize: baseFontSize, weight: .regular, color: primaryColor, lineSpacing: lineSpacing)
                    }
                    .padding(.leading, CGFloat(item.level) * 14)
                }
            }

        case .orderedList(let items):
            VStack(alignment: .leading, spacing: compact ? 3.5 : 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(item.number).")
                            .font(.system(size: compact ? 12 : 13, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Theme.ink2)
                            .frame(minWidth: 16, alignment: .trailing)
                        InlineMarkdownText(raw: item.text, fontSize: baseFontSize, weight: .regular, color: primaryColor, lineSpacing: lineSpacing)
                    }
                    .padding(.leading, CGFloat(item.level) * 14)
                }
            }

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 2)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(size: compact ? 11.5 : 12, design: .monospaced))
                        .foregroundStyle(primaryColor)
                        .lineSpacing(compact ? 2.5 : 3)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, language == nil ? (compact ? 7 : 9) : (compact ? 5 : 7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.codeBlockFill))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))

        case .quote(let nested):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Theme.quoteBar)
                    .frame(width: 3)
                MarkdownBlocksView(blocks: nested, muted: true, compact: compact, bodyColor: bodyColor)
            }
            .padding(.horizontal, 10).padding(.vertical, compact ? 5 : 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.quoteFill))

        case .table(let headers, let alignments, let rows):
            MarkdownTableView(headers: headers, alignments: alignments, rows: rows, compact: compact)

        case .divider:
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func bulletMarker(checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: compact ? 11 : 11.5))
                .foregroundStyle(checked ? Theme.brand : Theme.ink2)
        } else {
            Text("•").font(.system(size: baseFontSize, weight: .bold)).foregroundStyle(Theme.ink2)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        if compact {
            switch level {
            case 1: return 14.5
            case 2: return 13.5
            case 3: return 13
            default: return 12.5
            }
        }
        switch level {
        case 1: return 16.5
        case 2: return 15.5
        case 3: return 14.5
        default: return 13.5
        }
    }
}

/// 行内 Markdown 渲染：支持粗体、斜体、删除线、行内代码与可点击链接，保留段落内换行。
private struct InlineMarkdownText: View {
    let raw: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let color: Color
    var lineSpacing: CGFloat = 3

    var body: some View {
        Text(Self.attributed(raw, fontSize: fontSize, weight: weight))
            .font(.system(size: fontSize, weight: weight))
            .foregroundStyle(color)
            .lineSpacing(lineSpacing)
            .tint(Theme.markdownLink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func attributed(_ raw: String, fontSize: CGFloat, weight: Font.Weight) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var attr = try? AttributedString(markdown: raw, options: options) else {
            return AttributedString(raw)
        }
        for run in attr.runs {
            let range = run.range
            if run.inlinePresentationIntent?.contains(.code) == true {
                attr[range].font = .system(size: max(11.5, fontSize - 1), design: .monospaced)
                attr[range].backgroundColor = Theme.inlineCodeFill
                attr[range].foregroundColor = Theme.inlineCodeInk
            }
            if run.link != nil {
                attr[range].foregroundColor = Theme.markdownLink
                attr[range].underlineStyle = .single
            }
        }
        return attr
    }
}

/// GFM 表格：表头高亮、斑马底纹、按列对齐；过宽时可横向滚动。
private struct MarkdownTableView: View {
    let headers: [String]
    let alignments: [MarkdownBlock.TableAlignment]
    let rows: [[String]]
    var compact: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, h in
                        cell(h, col: col, header: true)
                    }
                }
                .background(Theme.tableHeaderFill)

                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, val in
                            cell(val, col: col, header: false)
                        }
                    }
                    .background(rIdx.isMultiple(of: 2) ? Color.clear : Theme.tableStripeFill)
                }
            }
            .frame(minWidth: compact ? 260 : PreviewPlacement.width - 30, alignment: .leading)
        }
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardFill))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
    }

    private func cell(_ text: String, col: Int, header: Bool) -> some View {
        let align = col < alignments.count ? alignments[col] : .leading
        return Text(InlineMarkdownText.attributed(text, fontSize: 12.5, weight: header ? .semibold : .regular))
            .font(.system(size: 12.5, weight: header ? .semibold : .regular))
            .foregroundStyle(header ? Theme.ink : Theme.ink2)
            .multilineTextAlignment(textAlignment(align))
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 64, maxWidth: 210, alignment: frameAlignment(align))
            .frame(maxWidth: .infinity, alignment: frameAlignment(align))
            .padding(.horizontal, 9).padding(.vertical, 6)
            .gridColumnAlignment(horizontalAlignment(align))
    }

    private func frameAlignment(_ a: MarkdownBlock.TableAlignment) -> Alignment {
        switch a {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func horizontalAlignment(_ a: MarkdownBlock.TableAlignment) -> HorizontalAlignment {
        switch a {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(_ a: MarkdownBlock.TableAlignment) -> TextAlignment {
        switch a {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}
