import Foundation
import Testing
@testable import OrcaMonitorCore

/// 截图 / 拖放附件核心逻辑：正文拼装、选中文字引用追加、临时目录存取往返与 7 天安全清理。
@Suite("派活附件：正文拼装、引用格式与 7 天清理")
struct DropAttachmentsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-drop-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 正文拼装

    @Test("正文拼装：有话 + 单/多附件、纯附件、无附件、全空，绝不改写主人的话")
    func composeMessageFormats() {
        let a = DispatchAttachment(path: "/tmp/a.png", kind: .image, isManaged: true)
        let b = DispatchAttachment(path: "/tmp/b.pdf", kind: .file, isManaged: false)

        #expect(DropMessageFormatter.composeMessage(text: "  ", attachments: []) == "")
        #expect(DropMessageFormatter.composeMessage(text: "  帮我看一下  ", attachments: []) == "帮我看一下")

        #expect(
            DropMessageFormatter.composeMessage(text: "看看这两个文件", attachments: [a, b]) == """
            看看这两个文件

            附件（本机文件，请直接打开查看）：
            - /tmp/a.png
            - /tmp/b.pdf
            """
        )

        #expect(
            DropMessageFormatter.composeMessage(text: "   \n ", attachments: [a]) == """
            附件（本机文件，请直接打开查看）：
            - /tmp/a.png
            """
        )
    }

    // MARK: - 拖入选中文字引用

    @Test("拖入选中文字转引用：空草稿直接填入，已有草稿换行追加，保留多行结构")
    func quotedTextAppend() {
        #expect(DropMessageFormatter.appendQuotedText("第一行\n第二行", to: "") == "> 第一行\n> 第二行")
        #expect(DropMessageFormatter.appendQuotedText("第一行\n\n第三行", to: "") == "> 第一行\n>\n> 第三行")
        #expect(DropMessageFormatter.appendQuotedText("这段报错", to: "帮我查查") == "帮我查查\n> 这段报错")
        #expect(DropMessageFormatter.appendQuotedText("这段报错", to: "帮我查查\n") == "帮我查查\n> 这段报错")
        #expect(DropMessageFormatter.appendQuotedText("   \n ", to: "原草稿") == "原草稿")
    }

    // MARK: - 存取往返与访达原路径

    @Test("无路径图片数据存本应用目录往返一致；访达文件直接用原路径不复制")
    func saveRoundTripAndExistingFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DropAttachmentStore(directoryProvider: { dir })
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
        let saved = try store.saveImageData(bytes, preferredExtension: "png", prefix: "drop")
        #expect(saved.isManaged)
        #expect(saved.kind == .image)
        #expect(saved.url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(try Data(contentsOf: saved.url) == bytes)
        #expect(saved.fileSize == Int64(bytes.count))

        // 访达外部文件：直接引用原路径，绝不复制到 dropped 目录。
        let externalDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: externalDir) }
        let logURL = externalDir.appendingPathComponent("crash.log")
        try Data(repeating: 0x41, count: 18_432).write(to: logURL)
        let extAtt = try #require(DispatchAttachment.fromExistingFile(logURL))
        #expect(!extAtt.isManaged)
        #expect(extAtt.kind == .file)
        #expect(extAtt.path == logURL.standardizedFileURL.path)
        #expect(extAtt.typeBadge == "LOG")
        #expect(extAtt.sizeLabel == "18 KB")

        // dropped 目录里只有刚才那张图片，没有把 crash.log 复制进去。
        let filesInDrop = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(filesInDrop.count == 1)

        // 空数据或目录拿不到直接报错（Fail Fast）。
        #expect(throws: DropAttachmentStoreError.emptyImageData) {
            _ = try store.saveImageData(Data())
        }
        let brokenStore = DropAttachmentStore(directoryProvider: { nil })
        #expect(throws: DropAttachmentStoreError.directoryUnavailable) {
            _ = try brokenStore.saveImageData(bytes)
        }
    }

    // MARK: - 7 天清理安全红线

    @Test("7 天清理：只删自管目录里过期的常规文件；在用文件、7 天内文件、子目录、符号链接与外部文件一律不动")
    func cleanupSafetyRules() throws {
        let dir = try makeTempDir()
        let outsideDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: outsideDir)
        }

        let fm = FileManager.default
        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let threeDaysAgo = now.addingTimeInterval(-3 * 86_400)

        let expired = dir.appendingPathComponent("old-shot.png")
        let expiredInUse = dir.appendingPathComponent("still-attached.png")
        let fresh = dir.appendingPathComponent("recent-shot.png")
        let nestedDir = dir.appendingPathComponent("nested", isDirectory: true)
        let outsideFile = outsideDir.appendingPathComponent("important.txt")
        let symlink = dir.appendingPathComponent("link-out.txt")

        try Data("old".utf8).write(to: expired)
        try Data("inuse".utf8).write(to: expiredInUse)
        try Data("new".utf8).write(to: fresh)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: outsideFile)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: outsideFile)

        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: expired.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: expiredInUse.path)
        try fm.setAttributes([.modificationDate: threeDaysAgo], ofItemAtPath: fresh.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: nestedDir.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: outsideFile.path)

        let store = DropAttachmentStore(directoryProvider: { dir })
        let removed = store.cleanupExpired(olderThan: 7, now: now, keeping: [expiredInUse.path])

        #expect(removed == 1)
        #expect(!fm.fileExists(atPath: expired.path), "超过 7 天且不在用的自管文件应删除")
        #expect(fm.fileExists(atPath: expiredInUse.path), "仍在附件条里的文件绝不能删")
        #expect(fm.fileExists(atPath: fresh.path), "7 天内文件保留")
        #expect(fm.fileExists(atPath: nestedDir.path), "子目录不删")
        #expect(fm.fileExists(atPath: outsideFile.path), "外部文件绝不能删")
        #expect(fm.fileExists(atPath: symlink.path), "符号链接不删")
    }

    @Test("7 天清理：目录拿不到或路径异常（列目录出错）时直接不删，安全退出")
    func cleanupBailsOutWhenDirectoryInvalid() throws {
        let nilStore = DropAttachmentStore(directoryProvider: { nil })
        #expect(nilStore.cleanupExpired(olderThan: 7) == 0)

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let notADir = tmp.appendingPathComponent("plain-file.txt")
        try Data("x".utf8).write(to: notADir)

        let badStore = DropAttachmentStore(directoryProvider: { notADir })
        #expect(badStore.cleanupExpired(olderThan: 7) == 0)
        #expect(FileManager.default.fileExists(atPath: notADir.path))

        // 不可读目录（列目录抛错）：必须写日志且本轮不删。
        let lockedDir = tmp.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }
        var logs: [String] = []
        let prevLog = DropAttachmentStore.log
        DropAttachmentStore.log = { logs.append($0) }
        defer { DropAttachmentStore.log = prevLog }
        let lockedStore = DropAttachmentStore(directoryProvider: { lockedDir })
        #expect(lockedStore.cleanupExpired(olderThan: 7) == 0)
        #expect(logs.contains { $0.contains("列目录出错") })
    }
}
