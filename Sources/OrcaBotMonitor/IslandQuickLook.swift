import AppKit
import Quartz

/// 刘海动态岛的系统快速查看（Quick Look）封装：
/// 给一组本机文件路径或 URL 与起始下标弹出原生预览（自动过滤不存在的文件并重对齐起始下标）；
/// 预览开着期间 `isOpen == true`，岛据此扣住不因鼠标移开而自动收起，关掉后（含点关闭按钮 / 切到别的应用）立即放开并通知岛重新评估收起。
@MainActor
final class IslandQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var items: [NSURL] = []
    private(set) var startIndex = 0
    private(set) var isOpen = false
    /// 预览显隐变化回调（关闭时控制器据此补一次 `scheduleCollapseIfFree()`）。
    var onOpenChanged: ((Bool) -> Void)?
    /// 单测 / 离屏可注入假打开器，避免测试期间真弹系统 Quick Look 窗口。
    var customPresenter: (([URL], Int) -> Void)?
    /// 离屏 / 截图模式：维护过滤后的预览列表与开关态，不真正弹窗或抢前台。
    var offscreen = false

    private var closeObserver: NSObjectProtocol?
    private var deactivateObserver: NSObjectProtocol?
    private var visibleObs: NSKeyValueObservation?

    var urls: [URL] { items.map { $0 as URL } }

    /// 检查本机路径是否存在（非目录）。
    nonisolated static func fileExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// 预览一组本机文件路径（跳过不存在的路径，并按原点击位置重新对齐起始下标）。
    @discardableResult
    func preview(paths: [String], startIndex: Int = 0) -> Bool {
        preview(urls: paths.map { URL(fileURLWithPath: $0) }, startIndex: startIndex)
    }

    /// 预览一组本机文件（自动跳过不存在的路径；至少有一条存在才打开）。
    @discardableResult
    func preview(urls rawURLs: [URL], startIndex: Int = 0) -> Bool {
        let normalized = rawURLs.map(\.standardizedFileURL)
        let selectedURL = normalized.indices.contains(startIndex) ? normalized[startIndex] : nil
        let valid = normalized.filter { $0.isFileURL && Self.fileExists($0.path) }
        guard !valid.isEmpty else { return false }

        let idx = selectedURL.flatMap { valid.firstIndex(of: $0) } ?? min(max(0, startIndex), valid.count - 1)
        items = valid.map { $0 as NSURL }
        self.startIndex = idx

        if let customPresenter {
            setOpen(true)
            customPresenter(valid, idx)
            return true
        }
        if offscreen {
            setOpen(true)
            return true
        }

        guard let panel = QLPreviewPanel.shared() else { return false }
        installObservers(for: panel)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = idx
        setOpen(true)
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    func close() {
        stopPanelObservers()
        if customPresenter == nil, !offscreen,
           QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared() {
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
            if panel.isVisible { panel.orderOut(nil) }
        }
        items = []
        startIndex = 0
        setOpen(false)
    }

    /// 供 `NotchIslandPanel` 转发系统 Quick Look 响应链协议。
    func beginControl(_ panel: QLPreviewPanel) {
        installObservers(for: panel)
        panel.dataSource = self
        panel.delegate = self
        setOpen(true)
    }

    func endControl(_ panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
        stopPanelObservers()
        items = []
        startIndex = 0
        setOpen(false)
    }

    func teardown() {
        stopPanelObservers()
        close()
    }

    private func installObservers(for panel: QLPreviewPanel) {
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSystemClose() }
            }
        }
        if visibleObs == nil {
            visibleObs = panel.observe(\.isVisible, options: [.new]) { [weak self] p, _ in
                let visible = p.isVisible
                MainActor.assumeIsolated {
                    if !visible { self?.handleSystemClose() }
                }
            }
        }
        if deactivateObserver == nil {
            deactivateObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isOpen else { return }
                    self.close()
                }
            }
        }
    }

    private func stopPanelObservers() {
        visibleObs?.invalidate(); visibleObs = nil
        if let o = closeObserver { NotificationCenter.default.removeObserver(o); closeObserver = nil }
        if let o = deactivateObserver { NotificationCenter.default.removeObserver(o); deactivateObserver = nil }
    }

    private func handleSystemClose() {
        stopPanelObservers()
        items = []
        startIndex = 0
        setOpen(false)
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
