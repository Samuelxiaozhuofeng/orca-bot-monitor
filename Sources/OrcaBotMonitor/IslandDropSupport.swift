import AppKit
import UniformTypeIdentifiers
import OrcaMonitorCore

/// 拖拽悬停在刘海上方时，大接收区展示的轻量摘要（拖拽进入阶段只读剪贴板元信息，不写盘）。
struct IslandDropPreview: Equatable {
    enum Kind: Equatable {
        case images(Int)
        case files(Int)
        case mixed(Int)
        case text
    }

    var kind: Kind

    var summary: String {
        switch kind {
        case .images(let n): return "\(n) 张图片"
        case .files(let n): return "\(n) 个文件"
        case .mixed(let n): return "\(n) 项附件"
        case .text: return "选中文字"
        }
    }
}

/// 松手后从拖放剪贴板落盘 / 解析出的结果。
enum IslandDropPayload: Equatable {
    case attachments([DispatchAttachment])
    case text(String)
}

/// 解析拖拽剪贴板（支持访达文件/图片、浏览器拖图、选中文字）。
/// 优先级：本机文件 URL（绝不复制） > 无路径图片数据（落盘到 `dropped/`） > 纯文本（转 `> ` 引用）。
enum IslandDropPasteboard {
    static let jpegType = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    static let heicType = NSPasteboard.PasteboardType(UTType.heic.identifier)
    static let webpType = NSPasteboard.PasteboardType(UTType.webP.identifier)

    static let acceptedTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .png, .tiff, jpegType, heicType, webpType, .string
    ]

    /// `draggingEntered` 阶段快速判断剪贴板内容（不写盘）。不支持的内容返回 nil。
    static func preview(from pasteboard: NSPasteboard) -> IslandDropPreview? {
        let urls = localFileURLs(from: pasteboard)
        if !urls.isEmpty {
            let imgCount = urls.filter { DispatchAttachment.isImagePath($0.path) }.count
            if imgCount == urls.count { return IslandDropPreview(kind: .images(urls.count)) }
            if imgCount == 0 { return IslandDropPreview(kind: .files(urls.count)) }
            return IslandDropPreview(kind: .mixed(urls.count))
        }
        if hasImageData(in: pasteboard) {
            return IslandDropPreview(kind: .images(1))
        }
        if let str = pasteboard.string(forType: .string),
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return IslandDropPreview(kind: .text)
        }
        return nil
    }

    /// `performDragOperation` 阶段提取结果：本机文件直接引用原路径，无路径图片立即存入 `store`。
    static func materialize(from pasteboard: NSPasteboard, store: DropAttachmentStore) throws -> IslandDropPayload? {
        let urls = localFileURLs(from: pasteboard)
        if !urls.isEmpty {
            let items = urls.compactMap { DispatchAttachment.fromExistingFile($0) }
            guard !items.isEmpty else { return nil }
            return .attachments(items)
        }
        if let (data, ext) = extractRawImage(from: pasteboard) {
            let saved = try store.saveImageData(data, preferredExtension: ext, prefix: "drop")
            return .attachments([saved])
        }
        if let str = pasteboard.string(forType: .string),
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(str)
        }
        return nil
    }

    private static func localFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let objs = pasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL] else {
            return []
        }
        return objs.map(\.standardizedFileURL).filter { $0.isFileURL }
    }

    private static func hasImageData(in pasteboard: NSPasteboard) -> Bool {
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, jpegType, heicType, webpType, .tiff]
        if pasteboard.availableType(from: imageTypes) != nil { return true }
        return pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    private static func extractRawImage(from pasteboard: NSPasteboard) -> (Data, String)? {
        if let d = pasteboard.data(forType: .png), !d.isEmpty { return (d, "png") }
        if let d = pasteboard.data(forType: jpegType), !d.isEmpty { return (d, "jpg") }
        if let d = pasteboard.data(forType: heicType), !d.isEmpty { return (d, "heic") }
        if let d = pasteboard.data(forType: webpType), !d.isEmpty { return (d, "webp") }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        if let img = (pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage])?.first,
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        return nil
    }
}

/// 岛窗口的根容器视图（包在 `FirstMouseHostingView` 外面，既保持 `contentView !== host`，又负责接管刘海屏拖放事件）。
/// 仅在刘海屏启用拖放注册；外接屏注销拖放类型，绝不接拖放。
final class IslandDropContainerView: NSView {
    var onDragEntered: ((NSPasteboard) -> Bool)?
    var onDragUpdated: ((NSPasteboard) -> Bool)?
    var onDragExited: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onPerformDrop: ((NSPasteboard) -> Bool)?

    private(set) var dropEnabled = false

    func setDropEnabled(_ enabled: Bool) {
        guard dropEnabled != enabled else { return }
        dropEnabled = enabled
        if enabled {
            registerForDraggedTypes(IslandDropPasteboard.acceptedTypes)
        } else {
            unregisterDraggedTypes()
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard dropEnabled, onDragEntered?(sender.draggingPasteboard) == true else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard dropEnabled, (onDragUpdated ?? onDragEntered)?(sender.draggingPasteboard) == true else { return [] }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard dropEnabled else { return }
        onDragExited?()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        guard dropEnabled else { return }
        onDragEnded?()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard dropEnabled else { return false }
        return onPerformDrop?(sender.draggingPasteboard) ?? false
    }
}
