import SwiftUI
import AppKit

/// 刘海里长回复的「放大看」阅读窗：普通可拖大小的小窗，正文可选中复制；看完关掉回刘海接着验收 / 回复。
/// 只读，不发任何东西；同一时刻只有一个，再点别的「放大看」直接换内容。
@MainActor
final class IslandReaderWindow: NSObject, NSWindowDelegate {
    static let shared = IslandReaderWindow()

    private var window: NSWindow?
    private let content = ReaderContent()

    final class ReaderContent: ObservableObject {
        @Published var title = ""
        @Published var markdown = ""
    }

    var isShown: Bool { window?.isVisible == true }
    var currentTitle: String { content.title }
    var currentMarkdown: String { content.markdown }

    /// offscreen：只为测试 / 截图画出来，不激活应用、不上屏。
    func show(title: String, markdown: String, offscreen: Bool = false) {
        content.title = title
        content.markdown = markdown
        let firstOpen = window == nil
        if firstOpen {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: true)
            w.contentViewController = NSHostingController(rootView: IslandReaderView(content: content))
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.minSize = NSSize(width: 380, height: 300)
            w.delegate = self
            w.setContentSize(NSSize(width: 620, height: Self.defaultHeight()))
            window = w
        }
        window?.title = title.isEmpty ? "放大看" : title
        if firstOpen || window?.isVisible != true { window?.center() }
        if offscreen {
            window?.layoutIfNeeded()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func snapshot() -> NSBitmapImageRep? {
        guard let view = window?.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func defaultHeight() -> CGFloat {
        let h = NSScreen.main?.visibleFrame.height ?? 800
        return max(360, min(760, floor(h * 0.75)))
    }
}

struct IslandReaderView: View {
    @ObservedObject var content: IslandReaderWindow.ReaderContent

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                MarkdownView(text: content.markdown)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
            }
            Divider()
            HStack {
                Text("可选中复制 · 看完关掉回刘海接着验收或回复")
                    .font(.system(size: 11)).foregroundStyle(Theme.cInk3)
                Spacer()
                Button("复制全文") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content.markdown, forType: .string)
                }
                .buttonStyle(IslandTextButton(primary: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
