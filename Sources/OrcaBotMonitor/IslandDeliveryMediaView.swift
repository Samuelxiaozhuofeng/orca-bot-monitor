import SwiftUI
import AppKit
import ImageIO

// MARK: - 交付截图缩略图缓存与按需解码

@MainActor
private enum IslandThumbnailCache {
    static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        return c
    }()

    static func load(_ path: String) -> NSImage? {
        guard IslandQuickLook.fileExists(path) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let key = "\(path)|\(mtime)|\(size)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - 交付缩略图条（单张宽幅 / 2～3 张等宽 / >3 张 +N 蒙层 / 缺失占位 / 静态加载灰块）

struct IslandDeliveryMediaView: View {
    enum MediaSlot: Equatable {
        case image(path: String, index: Int, extraCount: Int, single: Bool)
        case missing(extraCount: Int, single: Bool)
    }

    let paths: [String]
    var isLoading: Bool = false
    let onOpen: (_ paths: [String], _ startAt: Int) -> Void

    static func slots(for paths: [String], fileExists: (String) -> Bool = IslandQuickLook.fileExists) -> [MediaSlot] {
        guard !paths.isEmpty else { return [] }
        if paths.count == 1, let first = paths.first {
            if fileExists(first) {
                return [.image(path: first, index: 0, extraCount: 0, single: true)]
            }
            return [.missing(extraCount: 0, single: true)]
        }
        let visible = Array(paths.prefix(3))
        let extra = max(0, paths.count - 3)
        return visible.enumerated().map { idx, path in
            let badge = idx == 2 ? extra : 0
            if fileExists(path) {
                return .image(path: path, index: idx, extraCount: badge, single: false)
            }
            return .missing(extraCount: badge, single: false)
        }
    }

    var body: some View {
        let resolved = Self.slots(for: paths)
        if isLoading {
            staticLoadingBlock
        } else if resolved.count == 1, let first = resolved.first {
            HStack(spacing: 0) {
                slotView(first)
                Spacer(minLength: 0)
            }
        } else if resolved.count >= 2 {
            HStack(spacing: 6) {
                ForEach(Array(resolved.enumerated()), id: \.offset) { _, slot in
                    slotView(slot)
                }
            }
        }
    }

    @ViewBuilder
    private func slotView(_ slot: MediaSlot) -> some View {
        switch slot {
        case .image(let path, let index, let extra, let single):
            if let image = IslandThumbnailCache.load(path) {
                IslandShotThumbButton(image: image, extraCount: extra, single: single) {
                    onOpen(paths, index)
                }
            } else {
                missingSlot(extraCount: extra, single: single)
            }
        case .missing(let extra, let single):
            missingSlot(extraCount: extra, single: single)
        }
    }

    private var staticLoadingBlock: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 12, weight: .medium))
            Text("正在读取交付截图…")
                .font(.system(size: 11.5))
        }
        .foregroundStyle(Theme.cInk3)
        .frame(maxWidth: .infinity)
        .frame(height: 68)
        .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).fill(Theme.islandStaticLoadingFill))
        .overlay(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).strokeBorder(Theme.cCardStroke, lineWidth: 1))
    }

    private func missingSlot(extraCount: Int, single: Bool) -> some View {
        ZStack {
            VStack(spacing: 3) {
                BrokenImageGlyph()
                Text("图片找不到了")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.cInk3)
                    .lineLimit(1)
            }
            if extraCount > 0 {
                VStack {
                    HStack {
                        Spacer()
                        Text("+\(extraCount)")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(IslandPill().fill(Theme.islandMediaMoreOverlay))
                            .padding(4)
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: single ? 132 : .infinity)
        .frame(width: single ? 132 : nil, height: single ? 76 : 68)
        .background(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous).fill(Theme.cCardFill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                .strokeBorder(Theme.islandButtonStroke, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .help("原图片文件已被清理或移动")
    }
}

private struct IslandShotThumbButton: View {
    let image: NSImage
    let extraCount: Int
    let single: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                if extraCount > 0 {
                    Rectangle()
                        .fill(Theme.islandMediaMoreOverlay)
                        .overlay {
                            Text("+\(extraCount)")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                        }
                }
            }
            .frame(maxWidth: single ? 132 : .infinity)
            .frame(width: single ? 132 : nil, height: single ? 76 : 68)
            .clipShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous)
                    .strokeBorder(hover ? Theme.islandBrandText : Theme.cCardStroke, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.r(8), style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("交付缩略图")
        .help("点开快速查看（支持左右切换与缩放）")
    }
}

private struct BrokenImageGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let box = Path(roundedRect: CGRect(x: 2, y: 2.5, width: w - 4, height: h - 5), cornerRadius: 2.5)
            ctx.stroke(box, with: .color(Theme.cInk3), lineWidth: 1.3)
            var slash = Path()
            slash.move(to: CGPoint(x: 1.5, y: 1.5))
            slash.addLine(to: CGPoint(x: w - 1.5, y: h - 1.5))
            ctx.stroke(slash, with: .color(Theme.cInk3), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}
