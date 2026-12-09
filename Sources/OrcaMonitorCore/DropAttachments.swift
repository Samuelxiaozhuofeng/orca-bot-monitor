import Foundation

/// 派活卡上的一条本机附件（截图、拖入的网页图片或访达本机文件）。
/// 加入附件条那一刻就定下绝对路径，确保撤销再发与失败重试的正文和防重发身份完全一致。
public struct DispatchAttachment: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case image
        case file
    }

    public var id: String { path }
    public var path: String
    public var kind: Kind
    public var displayName: String
    public var fileSize: Int64?
    /// true = 存放在本应用 `dropped/` 目录下的文件（截屏 / 无路径图片数据）；false = 访达原路径（不复制）。
    public var isManaged: Bool

    public init(path: String, kind: Kind, displayName: String? = nil, fileSize: Int64? = nil, isManaged: Bool) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        self.path = std
        self.kind = kind
        self.displayName = displayName ?? URL(fileURLWithPath: std).lastPathComponent
        self.fileSize = fileSize
        self.isManaged = isManaged
    }

    public var url: URL { URL(fileURLWithPath: path) }

    /// 文件扩展名角标（大写最多 4 字符；无扩展名显示「文件」）。
    public var typeBadge: String {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if ext.isEmpty { return "文件" }
        return String(ext.prefix(4))
    }

    /// 人类可读大小，如「18 KB」「2.4 MB」。
    public var sizeLabel: String? {
        guard let fileSize, fileSize >= 0 else { return nil }
        return Self.formatByteSize(fileSize)
    }

    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "icns"
    ]

    public static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    /// 直接引用访达等本机已有文件（绝不复制）。
    public static func fromExistingFile(_ url: URL, fileManager: FileManager = .default) -> DispatchAttachment? {
        let stdURL = url.standardizedFileURL
        guard stdURL.isFileURL, fileManager.fileExists(atPath: stdURL.path) else { return nil }
        let values = try? stdURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        let isDir = values?.isDirectory == true
        let kind: Kind = (!isDir && isImagePath(stdURL.path)) ? .image : .file
        let size: Int64? = isDir ? nil : values?.fileSize.map(Int64.init)
        return DispatchAttachment(path: stdURL.path, kind: kind, displayName: stdURL.lastPathComponent,
                                  fileSize: size, isManaged: false)
    }

    public static func formatByteSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return "\(Int(kb.rounded())) KB" }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1024.0
        return String(format: "%.1f GB", gb)
    }
}

/// 派活卡正文与拖入引用文字的纯函数拼装（绝不改写、绝不生成主人之外的话）。
public enum DropMessageFormatter {
    public static let attachmentHeader = "附件（本机文件，请直接打开查看）："

    /// 拼装最终发给 Orca 的正文：
    /// - 无附件：原话（去首尾空白）
    /// - 有话 + 附件：原话 + 空行 + 附件头 + 逐行 `- /绝对路径`
    /// - 纯附件：仅附件头 + 逐行 `- /绝对路径`
    public static func composeMessage(text: String, attachments: [DispatchAttachment]) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !attachments.isEmpty else { return trimmed }
        let lines = attachments.map { "- \($0.path)" }.joined(separator: "\n")
        let section = "\(attachmentHeader)\n\(lines)"
        if trimmed.isEmpty { return section }
        return "\(trimmed)\n\n\(section)"
    }

    /// 拖入选中文字：转成 `> ` 引用格式填入输入框；已有草稿则换行追加。
    public static func appendQuotedText(_ dropped: String, to existing: String) -> String {
        let normalized = dropped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return existing }
        let quoted = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let s = String(line)
                return s.isEmpty ? ">" : "> \(s)"
            }
            .joined(separator: "\n")
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return quoted
        }
        return existing.hasSuffix("\n") ? existing + quoted : existing + "\n" + quoted
    }
}

public enum DropAttachmentStoreError: Error, LocalizedError, Equatable {
    case directoryUnavailable
    case emptyImageData

    public var errorDescription: String? {
        switch self {
        case .directoryUnavailable: return "找不到本应用的附件保存目录"
        case .emptyImageData: return "图片数据为空，无法保存"
        }
    }
}

/// 本应用自管附件目录（`~/Library/Application Support/local.orca-bot-monitor/dropped/`）：
/// 负责保存截屏与网页拖入的无路径图片，并在启动时安全清理超过 7 天的过期文件。
/// 目录可注入，测试一律用临时目录，绝不碰真实目录。
public final class DropAttachmentStore: @unchecked Sendable {
    public static let defaultBundleFolder = "local.orca-bot-monitor"
    public static let droppedSubfolder = "dropped"
    public static let retentionDays = 7
    /// 日志回调（由 App 端接入 `AppLog.info`，与 `Navigator.log` 同风格）。
    nonisolated(unsafe) public static var log: ((String) -> Void)?

    private let directoryProvider: @Sendable () -> URL?
    private let fileManager: FileManager

    public init(directoryProvider: (@Sendable () -> URL?)? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directoryProvider = directoryProvider ?? {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent(Self.defaultBundleFolder, isDirectory: true)
                .appendingPathComponent(Self.droppedSubfolder, isDirectory: true)
        }
    }

    /// 解析附件目录；拿不到返回 nil（调用方必须停手，不回退到其他目录）。
    public func directoryURL() -> URL? {
        directoryProvider()?.standardizedFileURL
    }

    /// 确保附件目录存在并返回它。
    public func ensureDirectory() throws -> URL {
        guard let dir = directoryURL() else { throw DropAttachmentStoreError.directoryUnavailable }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 为一次截屏生成唯一目标文件路径（目录会提前创建好，供 `screencapture` 写入）。
    public func makeScreenshotURL(now: Date = Date()) throws -> URL {
        let dir = try ensureDirectory()
        return dir.appendingPathComponent(Self.uniqueFilename(prefix: "screenshot", ext: "png", now: now))
    }

    /// 把无文件路径的图片数据落盘到本应用附件目录，立刻得到稳定绝对路径。
    public func saveImageData(_ data: Data, preferredExtension: String = "png", prefix: String = "drop", now: Date = Date()) throws -> DispatchAttachment {
        guard !data.isEmpty else { throw DropAttachmentStoreError.emptyImageData }
        let dir = try ensureDirectory()
        let cleanExt = Self.sanitizedExtension(preferredExtension)
        let url = dir.appendingPathComponent(Self.uniqueFilename(prefix: prefix, ext: cleanExt, now: now))
        try data.write(to: url, options: .atomic)
        let stdPath = url.standardizedFileURL.path
        return DispatchAttachment(path: stdPath, kind: .image, displayName: url.lastPathComponent,
                                  fileSize: Int64(data.count), isManaged: true)
    }

    /// 把刚落盘的截屏文件包装成已托管的 `DispatchAttachment`。
    public func attachmentForCapturedFile(_ url: URL) -> DispatchAttachment? {
        let stdURL = url.standardizedFileURL
        guard fileManager.fileExists(atPath: stdURL.path) else { return nil }
        let size = (try? stdURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        guard (size ?? 0) > 0 else { return nil }
        return DispatchAttachment(path: stdURL.path, kind: .image, displayName: stdURL.lastPathComponent,
                                  fileSize: size, isManaged: true)
    }

    /// 清理本应用附件目录里超过 `days` 天的过期文件。
    /// 安全红线：
    /// 1. 拿不到目录、目录不存在或列目录出错：本轮直接不删（返回 0）。
    /// 2. 只删属于该目录的常规文件（不删子目录、不跟随符号链接删外部文件）。
    /// 3. 仍在附件条里使用的路径（`keeping`）一律不删。
    @discardableResult
    public func cleanupExpired(olderThan days: Int = DropAttachmentStore.retentionDays,
                               now: Date = Date(),
                               keeping inUsePaths: Set<String> = []) -> Int {
        guard days > 0, let rawDir = directoryURL() else { return 0 }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rawDir.path, isDirectory: &isDir), isDir.boolValue else { return 0 }

        let canonicalDir = rawDir.resolvingSymlinksInPath().standardizedFileURL
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: canonicalDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsSubdirectoryDescendants]
            )
        } catch {
            // 列目录出错：绝不猜测删除，记录日志后直接退出本轮清理。
            Self.log?("清理过期附件失败，列目录出错（\(canonicalDir.path)）：\(error.localizedDescription)")
            return 0
        }

        let protected: Set<String> = Set(inUsePaths.flatMap { path -> [String] in
            let u = URL(fileURLWithPath: path)
            return [u.standardizedFileURL.path, u.resolvingSymlinksInPath().standardizedFileURL.path]
        })

        let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
        var removed = 0
        for item in entries {
            let std = item.standardizedFileURL
            let resolved = item.resolvingSymlinksInPath().standardizedFileURL
            if protected.contains(std.path) || protected.contains(resolved.path) { continue }
            guard let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]) else {
                continue
            }
            // 不删符号链接、不删目录，且解析后必须在自管目录内。
            if vals.isSymbolicLink == true || vals.isRegularFile != true { continue }
            guard resolved.deletingLastPathComponent().path == canonicalDir.path else { continue }
            guard let mod = vals.contentModificationDate, mod < cutoff else { continue }
            do {
                try fileManager.removeItem(at: std)
                removed += 1
            } catch {
                Self.log?("清理过期附件失败，无法删除「\(std.lastPathComponent)」：\(error.localizedDescription)")
            }
        }
        return removed
    }

    private static func sanitizedExtension(_ raw: String) -> String {
        let lower = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        if lower.isEmpty { return "png" }
        return DispatchAttachment.imageExtensions.contains(lower) ? lower : "png"
    }

    private static func uniqueFilename(prefix: String, ext: String, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(prefix)-\(stamp)-\(suffix).\(ext)"
    }
}
