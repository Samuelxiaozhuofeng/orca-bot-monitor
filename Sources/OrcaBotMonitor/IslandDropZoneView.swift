import SwiftUI
import AppKit
import OrcaMonitorCore

/// 刘海屏拖拽靠近时展开的单一大接收区（376pt 宽，纯黑底 + 深青虚线框，零常驻动画）。
struct IslandDropZoneView: View {
    let preview: IslandDropPreview
    let targetBotName: String?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous)
                    .fill(Theme.islandDropBadgeFill)
                    .frame(width: 30, height: 30)
                Image(systemName: "arrow.down")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.islandDropAccent)
            }
            Text("松手丢给虎鲸 · \(preview.summary)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.islandInk)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.islandInk2)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Theme.r(14), style: .continuous)
                .fill(Theme.islandDropFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(14), style: .continuous)
                .strokeBorder(Theme.islandDropStroke, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
        .padding(.top, 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private var subtitle: String {
        if let name = targetBotName, !name.isEmpty {
            return "默认发给 \(name)，松手后可换"
        }
        return "松手后展开派活卡"
    }
}

/// 派活卡输入框正上方的附件条（44×44 圆角图片缩略图 + 44pt 紧凑文件胶囊混排 + 末尾虚线「+」按钮）。
/// 多张横向轻滚不折行；选中 VPS 机器人时整体降不透明度至 42% 并轻度灰阶。
struct IslandAttachmentStrip: View {
    let attachments: [DispatchAttachment]
    let dimmed: Bool
    var onRemove: (DispatchAttachment) -> Void
    var onPreview: (Int) -> Void
    var onCapture: () -> Void
    var onPickFiles: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { idx, item in
                    Group {
                        if item.kind == .image {
                            imageThumb(item, index: idx)
                        } else {
                            fileCapsule(item, index: idx)
                        }
                    }
                    .opacity(dimmed ? 0.42 : 1)
                    .saturation(dimmed ? 0.25 : 1)
                }
                addButton
            }
            .padding(.vertical, 2)
        }
        .frame(height: 50)
    }

    private func imageThumb(_ item: DispatchAttachment, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { onPreview(index) } label: {
                IslandThumbnailImage(url: item.url)
                    .frame(width: 44, height: 44)
                    .background(Theme.islandInputFill)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                            .strokeBorder(Theme.cCardStroke, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
            }
            .buttonStyle(.plain)
            .help("点一下放大查看（\(item.displayName)）")

            deleteBadge { onRemove(item) }
        }
        .frame(width: 44, height: 44)
    }

    private func fileCapsule(_ item: DispatchAttachment, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { onPreview(index) } label: {
                HStack(spacing: 7) {
                    Text(item.typeBadge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.islandBrandText)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: Theme.r(6), style: .continuous).fill(Theme.islandDraftPillFill))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.cInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let sz = item.sizeLabel {
                            Text(sz)
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.cInk3)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 22)
                .frame(height: 44)
                .frame(maxWidth: 160, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).fill(Theme.islandInputFill))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                        .strokeBorder(Theme.cCardStroke, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
            }
            .buttonStyle(.plain)
            .help(item.path)

            deleteBadge { onRemove(item) }
        }
        .frame(height: 44)
    }

    private func deleteBadge(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Theme.cOnBrand)
                .frame(width: 15, height: 15)
                .background(IslandDot().fill(Theme.islandThumbDeleteFill))
                .contentShape(IslandDot())
        }
        .buttonStyle(PressDimStyle())
        .padding(2)
        .help("移除附件")
    }

    private var addButton: some View {
        Menu {
            Button("框选截屏（⌃⇧A）") { onCapture() }
            Button("选取本机文件…") { onPickFiles() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.cInk2)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).fill(Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                        .strokeBorder(Theme.islandButtonStroke, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 44, height: 44)
        .help("继续截屏或选取本机文件")
    }
}

/// 选中 VPS 机器人且附件条非空时的柔和琥珀提示条 + 「换本机机器人」按钮。
struct IslandVPSAttachmentWarning: View {
    var onSwitchLocal: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("VPS 机器人读不到本机图片，请改选本机机器人或先删掉附件")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.islandAmberInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("换本机机器人", action: onSwitchLocal)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.cInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(RoundedRectangle(cornerRadius: Theme.r(6), style: .continuous).fill(Theme.islandInputFill))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.r(6), style: .continuous)
                        .strokeBorder(Theme.islandAmberStroke, lineWidth: 1)
                )
                .buttonStyle(PressDimStyle())
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous).fill(Theme.islandAmberFill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(9), style: .continuous)
                .strokeBorder(Theme.islandAmberStroke, lineWidth: 1)
        )
    }
}

/// 轻量缩略图缓存与渲染（同步缩放到 88px 供 2x 屏清晰显示，不把整张大图常驻内存）。
@MainActor
private enum IslandThumbCache {
    static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        return c
    }()

    static func thumbnail(for url: URL) -> NSImage? {
        let key = url.standardizedFileURL.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = NSImage(contentsOf: url) else { return nil }
        let target = NSSize(width: 88, height: 88)
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        defer { thumb.unlockFocus() }
        NSGraphicsContext.current?.imageInterpolation = .high
        let s = src.size
        guard s.width > 0, s.height > 0 else { return src }
        let scale = max(target.width / s.width, target.height / s.height)
        let w = s.width * scale, h = s.height * scale
        let rect = NSRect(x: (target.width - w) / 2, y: (target.height - h) / 2, width: w, height: h)
        src.draw(in: rect, from: NSRect(origin: .zero, size: s), operation: .copy, fraction: 1)
        cache.setObject(thumb, forKey: key)
        return thumb
    }
}

private struct IslandThumbnailImage: View {
    let url: URL

    var body: some View {
        if let img = IslandThumbCache.thumbnail(for: url) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "photo")
                .font(.system(size: 16))
                .foregroundStyle(Theme.cInk3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
