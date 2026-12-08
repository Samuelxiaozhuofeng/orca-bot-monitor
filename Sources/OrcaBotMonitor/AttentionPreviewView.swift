import SwiftUI
import AppKit
import OrcaMonitorCore

/// 鼠标悬停在「等你拍板 / 有未读回复」卡片上时，在面板旁浮出的完整内容预览卡。
struct AttentionPreviewView: View {
    @ObservedObject var model: AttentionPreviewModel
    let onMarkRead: () -> Void
    let onReply: () -> Void
    var onContentHeightChange: (CGFloat) -> Void = { _ in }
    @State private var bodyHeight: CGFloat = 120
    @State private var hoverMarkRead = false
    @State private var hoverReply = false

    var body: some View {
        if let item = model.attention {
            VStack(alignment: .leading, spacing: 0) {
                header(item)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                ScrollView(.vertical) {
                    bodyContent(item)
                        .padding(.horizontal, 15).padding(.vertical, 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { next in
                            if abs(bodyHeight - next) >= 0.5 {
                                bodyHeight = next
                            }
                        }
                }
                .scrollIndicators(.automatic)
                .frame(height: min(max(bodyHeight, 44), model.maxBodyHeight))
                Rectangle().fill(Theme.hairline).frame(height: 1)
                footer(item)
            }
            .frame(width: PreviewPlacement.width, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { h in
                onContentHeightChange(h)
            }
            .background(cardShape.fill(Theme.background))
            .overlay(cardShape.strokeBorder(Theme.rustStroke, lineWidth: 1))
            .clipShape(cardShape)
        }
    }

    private func header(_ item: PanelModel.Attention) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Circle().fill(Theme.rust).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Theme.rust.opacity(0.25), lineWidth: 3))
                Text(badgeText(item))
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.rust)
                HostTag(host: item.host)
                Spacer(minLength: 6)
                if let at = item.updatedAt {
                    Text(TimeText.ago(at))
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.ink3)
                }
            }
            Text(item.botName)
                .font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.ink).lineLimit(1)
            if let title = item.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Theme.rustCardTop.opacity(0.65), Theme.rustCardBottom.opacity(0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    @ViewBuilder
    private func bodyContent(_ item: PanelModel.Attention) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.content {
            case .loaded(let full):
                if full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("（没有更多正文内容）")
                        .font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                } else {
                    MarkdownView(text: full)
                }

            case .loading(let fallback):
                if let fallback, !fallback.isEmpty {
                    Text(fallback)
                        .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text("正在读取全文…").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                }
                .padding(.top, 2)

            case .failed(let fallback, let reason):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.warning)
                    Text(reason)
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))

                if let fallback, !fallback.isEmpty {
                    Text(fallback)
                        .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if item.kind == .unread && item.unreadMarkers.count > 1 {
                Text("共 \(item.unreadMarkers.count) 段未读，这里显示最新一段")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                    .padding(.top, 2)
            }
        }
    }

    private func footer(_ item: PanelModel.Attention) -> some View {
        HStack(spacing: 8) {
            if item.kind == .unread && !item.unreadMarkers.isEmpty {
                Text("只在本机收起，不动 Orca")
                    .font(.system(size: 11)).foregroundStyle(Theme.ink3).lineLimit(1)
            } else if item.kind == .needsYou {
                Text("选项请在卡片里点「拍板」")
                    .font(.system(size: 11)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.kind == .unread && !item.unreadMarkers.isEmpty {
                Button(action: onMarkRead) {
                    Text("标为已读")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.rust)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule().fill(hoverMarkRead ? Theme.chipFill : Theme.cardFill))
                        .overlay(Capsule().strokeBorder(Theme.rustStroke, lineWidth: 1))
                        .fixedSize()
                        .contentShape(Capsule())
                }
                .buttonStyle(PressDimStyle())
                .onHover { hoverMarkRead = $0 }
                .help("只在本机收起，不动 Orca 里的对话；有新回复会再出现")
            }
            Button(action: onReply) {
                HStack(spacing: 5) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("回复")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Theme.onBrand)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Theme.brand))
                .brightness(hoverReply ? 0.06 : 0)
                .fixedSize()
                .contentShape(Capsule())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hoverReply = $0 }
            .help("打开快速派活回复这段对话")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Theme.footer)
    }

    private func badgeText(_ item: PanelModel.Attention) -> String {
        if item.kind == .needsYou { return "等你拍板" }
        return item.unreadMarkers.count > 1 ? "有 \(item.unreadMarkers.count) 段未读回复" : "有未读回复"
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
    }
}

/// 浮卡窗口：不拿键盘焦点（`canBecomeKey = false`），以免菜单栏 `MenuBarExtraWindow` 失焦收起；
/// 类名不含 `MenuBarExtraWindow`，不会被 `PanelWindowObserver` 或 `PowerWatch` 误判成主面板。
final class AttentionPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 保证非 key 浮窗里的按钮第一次点击就能生效，同时通过 `NSTrackingArea(.activeAlways)` 可靠感知鼠标进出。
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

/// 挂在每张「等你拍板 / 有未读」卡片背景上的无害感应层：
/// 不参与布局尺寸，通过 `NSTrackingArea(.activeAlways)` 感知悬停，并算出卡片在屏幕上的精确位置。
struct CardHoverSensor: NSViewRepresentable {
    let onHover: @MainActor (Bool, NSRect, NSWindow?) -> Void

    func makeNSView(context: Context) -> SensorView {
        let v = SensorView()
        v.onHover = onHover
        return v
    }

    func updateNSView(_ nsView: SensorView, context: Context) {
        nsView.onHover = onHover
    }

    final class SensorView: NSView {
        var onHover: (@MainActor (Bool, NSRect, NSWindow?) -> Void)?
        private var area: NSTrackingArea?
        private var isInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(next)
            area = next
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil && isInside {
                isInside = false
                report(false)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            isInside = true
            report(true)
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            isInside = false
            report(false)
        }

        private func report(_ inside: Bool) {
            let win = self.window
            let rect = win.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
            Task { @MainActor [weak self] in
                self?.onHover?(inside, rect, win)
            }
        }
    }
}
