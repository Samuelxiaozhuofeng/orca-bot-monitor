import SwiftUI
import AppKit

/// 岛上多行输入框的布局度量：12.5pt、1～4 行自动增高，上限 88pt，超出框内滚动。
enum IslandInputMetrics {
    static let font = NSFont.systemFont(ofSize: 12.5)
    static let verticalInset: CGFloat = 5
    static let maxLines = 4
    static let maxHeight: CGFloat = 88

    static func measure(text: String, width: CGFloat) -> QuickInputMetrics.Measurement {
        var m = QuickInputMetrics.measure(
            text: text,
            width: width,
            font: font,
            verticalInset: verticalInset,
            maxLines: maxLines
        )
        if m.height > maxHeight {
            m.height = maxHeight
            m.isScrollable = true
        }
        return m
    }
}

/// 岛内回复输入框：点进去才向岛申请接管键盘；⇧↵ 换行（中文选字时不误触发）；支持非激活面板里的 ⌘C/V/X/A/Z。
final class IslandReplyTextView: NSTextView {
    var placeholder: String = "" {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }
    var onRequestFocus: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onRequestFocus?()
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let origin = textContainerOrigin
        let rect = NSRect(
            x: origin.x,
            y: origin.y,
            width: max(0, bounds.width - origin.x * 2),
            height: max(0, bounds.height - origin.y * 2)
        )
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? IslandInputMetrics.font,
            .foregroundColor: Theme.nsCInk3,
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

/// 承载岛内多行输入并按需滚动的容器（上限 88pt，不越界）。
final class IslandReplyScrollView: NSScrollView {
    let textView: IslandReplyTextView

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: max(frameRect.width, 180), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let tv = IslandReplyTextView(
            frame: NSRect(x: 0, y: 0, width: max(frameRect.width, 180), height: max(frameRect.height, 26)),
            textContainer: container
        )
        tv.isRichText = false
        tv.importsGraphics = false
        tv.isEditable = true
        tv.isSelectable = true
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = IslandInputMetrics.font
        tv.textColor = Theme.nsCInk
        tv.insertionPointColor = Theme.nsCBrand
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 0, height: IslandInputMetrics.verticalInset)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.typingAttributes = [
            .font: IslandInputMetrics.font,
            .foregroundColor: Theme.nsCInk,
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
        let m = IslandInputMetrics.measure(text: textView.string, width: targetWidth)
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

/// 岛内多行输入框 SwiftUI 包装：默认不抢焦点，仅在 shouldFocus 为 true 且 focusToken 变化、或用户点击时成为第一响应者。
struct IslandReplyEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let shouldFocus: Bool
    let focusToken: Int
    var onRequestFocus: () -> Void
    var onEdit: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> IslandReplyScrollView {
        let scroll = IslandReplyScrollView()
        scroll.textView.delegate = context.coordinator
        scroll.textView.placeholder = placeholder
        scroll.textView.string = text
        scroll.textView.onRequestFocus = { [weak coord = context.coordinator] in
            coord?.parent.onRequestFocus()
        }
        return scroll
    }

    func updateNSView(_ scroll: IslandReplyScrollView, context: Context) {
        context.coordinator.parent = self
        let tv = scroll.textView
        tv.placeholder = placeholder
        tv.onRequestFocus = { [weak coord = context.coordinator] in
            coord?.parent.onRequestFocus()
        }

        // 中文输入法组字期间绝不覆盖 textView.string，免得打断选词。
        if !tv.hasMarkedText(), tv.string != text {
            context.coordinator.isProgrammaticUpdate = true
            tv.string = text
            let end = (text as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            context.coordinator.isProgrammaticUpdate = false
            if scroll.bounds.width > 1 {
                _ = scroll.syncDocumentLayout()
            }
            tv.needsDisplay = true
        }

        if shouldFocus, context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { [weak tv] in
                guard let tv, let window = tv.window, window.isVisible else { return }
                if window.firstResponder !== tv {
                    window.makeFirstResponder(tv)
                }
            }
        } else if !shouldFocus, let window = tv.window, window.firstResponder === tv {
            DispatchQueue.main.async { [weak tv] in
                guard let tv, let window = tv.window, window.firstResponder === tv else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IslandReplyScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 1 ? $0 : nil } ?? max(nsView.bounds.width, 280)
        let measuredText = nsView.textView.hasMarkedText() ? nsView.textView.string : text
        let m = IslandInputMetrics.measure(text: measuredText, width: width)
        return CGSize(width: width, height: m.height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: IslandReplyEditor
        var lastFocusToken = -1
        var isProgrammaticUpdate = false

        init(parent: IslandReplyEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let tv = notification.object as? IslandReplyTextView else { return }
            let next = tv.string
            if parent.text != next {
                parent.text = next
            }
            parent.onEdit(next)
            if let scroll = tv.enclosingScrollView as? IslandReplyScrollView, scroll.bounds.width > 1 {
                _ = scroll.syncDocumentLayout()
            }
            tv.scrollRangeToVisible(tv.selectedRange())
            tv.needsDisplay = true
        }
    }
}
