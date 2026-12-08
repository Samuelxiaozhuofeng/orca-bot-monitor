import SwiftUI
import AppKit

/// 快速派活多行输入框的布局度量：单行基线高度、最多 5 行上限、实际折行后的高度与行数。
enum QuickInputMetrics {
    static let font = NSFont.systemFont(ofSize: 16)
    static let verticalInset: CGFloat = 5
    static let maxLines = 5

    struct Measurement: Equatable {
        var height: CGFloat
        var contentHeight: CGFloat
        var lineCount: Int
        var isScrollable: Bool
    }

    private static let defaultMinHeight: CGFloat = ceil(rawTextHeight(for: "汉", width: 400, font: font) + verticalInset * 2)
    private static let defaultMaxHeight: CGFloat = ceil(
        rawTextHeight(for: Array(repeating: "汉", count: maxLines).joined(separator: "\n"), width: 400, font: font) + verticalInset * 2
    )

    static func measure(
        text: String,
        width: CGFloat,
        font: NSFont = font,
        verticalInset: CGFloat = verticalInset,
        maxLines: Int = maxLines
    ) -> Measurement {
        let clampedWidth = max(width, 20)
        let useDefaults = font == Self.font && verticalInset == Self.verticalInset && maxLines == Self.maxLines
        let minHeight = useDefaults ? defaultMinHeight : ceil(rawTextHeight(for: "汉", width: clampedWidth, font: font) + verticalInset * 2)
        let maxHeight = useDefaults ? defaultMaxHeight : ceil(
            rawTextHeight(for: Array(repeating: "汉", count: maxLines).joined(separator: "\n"), width: clampedWidth, font: font) + verticalInset * 2
        )

        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let container = NSTextContainer(size: NSSize(width: clampedWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let used = layoutManager.usedRect(for: container)
        var lines = 0
        var glyphIndex = 0
        let glyphCount = layoutManager.numberOfGlyphs
        while glyphIndex < glyphCount {
            var range = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &range)
            lines += 1
            glyphIndex = NSMaxRange(range)
        }
        if layoutManager.extraLineFragmentRect.height > 0 {
            lines += 1
        }

        let contentHeight = ceil(used.height + verticalInset * 2)
        let height = min(max(contentHeight, minHeight), maxHeight)
        return Measurement(
            height: height,
            contentHeight: max(contentHeight, minHeight),
            lineCount: max(lines, 1),
            isScrollable: contentHeight > maxHeight + 0.5
        )
    }

    private static func rawTextHeight(for sample: String, width: CGFloat, font: NSFont) -> CGFloat {
        let storage = NSTextStorage(string: sample, attributes: [.font: font])
        let container = NSTextContainer(size: NSSize(width: max(width, 20), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return layoutManager.usedRect(for: container).height
    }
}

/// 支持自动折行、占位提示、纯文本粘贴以及非激活浮窗内常用快捷键（⌘C/V/X/A/Z）的输入框。
final class QuickInputTextView: NSTextView {
    var placeholder: String = "" {
        didSet {
            if placeholder != oldValue { needsDisplay = true }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let origin = textContainerOrigin
        let availableW = max(0, bounds.width - origin.x * 2)
        let availableH = max(0, bounds.height - origin.y * 2)
        let rect = NSRect(x: origin.x, y: origin.y, width: availableW, height: availableH)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? QuickInputMetrics.font,
            .foregroundColor: Theme.nsInk3,
            .paragraphStyle: style,
        ]
        (placeholder as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if !hasMarkedText(), (event.keyCode == 36 || event.keyCode == 76), flags == [.shift] {
            insertNewline(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "x": NSApp.sendAction(#selector(NSText.cut(_:)), to: self, from: self); return true
            case "c": NSApp.sendAction(#selector(NSText.copy(_:)), to: self, from: self); return true
            case "v": NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: self, from: self); return true
            case "a": NSApp.sendAction(#selector(NSText.selectAll(_:)), to: self, from: self); return true
            case "z":
                if undoManager?.canUndo == true { undoManager?.undo() }
                return true
            default: break
            }
        } else if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            if undoManager?.canRedo == true { undoManager?.redo() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 承载多行输入并按需开启垂直滚动的容器：最多约 5 行内随内容增高，超过后在框内滚动，不越界遮挡发送按钮。
final class QuickInputScrollView: NSScrollView {
    let textView: QuickInputTextView

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: max(frameRect.width, 200), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let tv = QuickInputTextView(frame: NSRect(x: 0, y: 0, width: max(frameRect.width, 200), height: max(frameRect.height, 32)), textContainer: container)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.isEditable = true
        tv.isSelectable = true
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = QuickInputMetrics.font
        tv.textColor = Theme.nsInk
        tv.insertionPointColor = Theme.nsBrand
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 0, height: QuickInputMetrics.verticalInset)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.typingAttributes = [
            .font: QuickInputMetrics.font,
            .foregroundColor: Theme.nsInk,
        ]
        self.textView = tv

        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        clipsToBounds = true
        documentView = tv
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func syncDocumentLayout(width: CGFloat? = nil) -> QuickInputMetrics.Measurement {
        let targetWidth = max(1, width ?? contentSize.width)
        textView.textContainer?.containerSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
        let m = QuickInputMetrics.measure(text: textView.string, width: targetWidth)
        if hasVerticalScroller != m.isScrollable {
            hasVerticalScroller = m.isScrollable
        }
        let docHeight = max(contentSize.height, m.contentHeight)
        textView.minSize = NSSize(width: targetWidth, height: max(contentSize.height, m.height))
        textView.maxSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
        if abs(textView.frame.width - targetWidth) > 0.5 || abs(textView.frame.height - docHeight) > 0.5 {
            textView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: docHeight)
        }
        if !m.isScrollable, contentView.bounds.origin != .zero {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
        return m
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1 else { return }
        _ = syncDocumentLayout()
    }
}

/// 快速派活多行输入框的 SwiftUI 包装：通过 sizeThatFits 直接返回折行高度，不触发布局循环。
struct QuickInputEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isDisabled: Bool
    let focusRequest: Int
    var onMultilineChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> QuickInputScrollView {
        let scroll = QuickInputScrollView()
        scroll.textView.delegate = context.coordinator
        scroll.textView.placeholder = placeholder
        scroll.textView.string = text
        scroll.textView.isEditable = !isDisabled
        scroll.textView.isSelectable = !isDisabled
        scroll.textView.alphaValue = isDisabled ? 0.55 : 1
        return scroll
    }

    func updateNSView(_ scroll: QuickInputScrollView, context: Context) {
        context.coordinator.parent = self
        let tv = scroll.textView
        tv.placeholder = placeholder
        tv.isEditable = !isDisabled
        tv.isSelectable = !isDisabled
        tv.alphaValue = isDisabled ? 0.55 : 1

        // 输入法正在组字时绝不覆盖 textView.string，避免打断中文选词。
        if !tv.hasMarkedText(), tv.string != text {
            context.coordinator.isProgrammaticUpdate = true
            tv.string = text
            let end = (text as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            context.coordinator.isProgrammaticUpdate = false
            if scroll.bounds.width > 1 {
                let m = scroll.syncDocumentLayout()
                onMultilineChange(m.lineCount > 1)
            }
            tv.needsDisplay = true
        }

        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            if !isDisabled {
                DispatchQueue.main.async { [weak tv] in
                    guard let tv, let window = tv.window, window.isVisible else { return }
                    if window.firstResponder !== tv {
                        window.makeFirstResponder(tv)
                    }
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QuickInputScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 1 ? $0 : nil } ?? max(nsView.bounds.width, 400)
        let measuredText = nsView.textView.hasMarkedText() ? nsView.textView.string : text
        let m = QuickInputMetrics.measure(text: measuredText, width: width)
        onMultilineChange(m.lineCount > 1)
        return CGSize(width: width, height: m.height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickInputEditor
        var lastFocusRequest = 0
        var isProgrammaticUpdate = false

        init(parent: QuickInputEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let tv = notification.object as? QuickInputTextView else { return }
            let next = tv.string
            if parent.text != next {
                parent.text = next
            }
            if let scroll = tv.enclosingScrollView as? QuickInputScrollView, scroll.bounds.width > 1 {
                let m = scroll.syncDocumentLayout()
                parent.onMultilineChange(m.lineCount > 1)
            }
            tv.scrollRangeToVisible(tv.selectedRange())
            tv.needsDisplay = true
        }
    }
}
