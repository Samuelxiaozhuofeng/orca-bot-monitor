import AppKit
import Quartz

/// 刘海动态岛的系统快速查看（Quick Look）封装：
/// 给一组本机文件位置和起始下标弹出系统快速查看；预览窗口开着期间 `isOpen == true`，
/// 岛通过它扣住不因鼠标移开而自动收起，关掉预览后通知岛重新评估收起。
@MainActor
final class IslandQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var items: [NSURL] = []
    private(set) var isOpen = false
    /// 预览显隐变化回调（关闭时控制器据此补一次 `scheduleCollapseIfFree()`）。
    var onOpenChanged: ((Bool) -> Void)?
    /// 单测 / 离屏可注入假打开器，避免测试期间真弹系统 Quick Look 窗口。
    var customPresenter: (([URL], Int) -> Void)?
    private var closeObserver: NSObjectProtocol?

    override init() {
        super.init()
    }

    /// 预览一组本机文件（自动跳过不存在的路径；至少有一条存在才打开）。
    @discardableResult
    func preview(urls: [URL], startIndex: Int = 0) -> Bool {
        let valid = urls.map(\.standardizedFileURL).filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard !valid.isEmpty else { return false }
        let idx = min(max(0, startIndex), valid.count - 1)
        items = valid.map { $0 as NSURL }

        if let customPresenter {
            setOpen(true)
            customPresenter(valid, idx)
            return true
        }

        guard let panel = QLPreviewPanel.shared() else { return false }
        installCloseObserver(for: panel)
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = idx
        panel.reloadData()
        setOpen(true)
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    func close() {
        if customPresenter != nil {
            setOpen(false)
            return
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        setOpen(false)
    }

    /// 供 `NotchIslandPanel` 转发系统 Quick Look 响应链协议。
    func beginControl(_ panel: QLPreviewPanel) {
        installCloseObserver(for: panel)
        panel.dataSource = self
        panel.delegate = self
        setOpen(true)
    }

    func endControl(_ panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
        setOpen(false)
    }

    func teardown() {
        if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
        closeObserver = nil
        close()
    }

    private func installCloseObserver(for panel: QLPreviewPanel) {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.setOpen(false) }
        }
    }

    private func setOpen(_ next: Bool) {
        guard isOpen != next else { return }
        isOpen = next
        onOpenChanged?(next)
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            guard items.indices.contains(index) else { return nil }
            return items[index]
        }
    }
}
