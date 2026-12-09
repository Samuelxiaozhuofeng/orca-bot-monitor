import Foundation
import AppKit

/// 框选截屏执行器（正式环境调 `/usr/sbin/screencapture -i -x <目标文件>`，单测可注入假实现）。
protocol ScreenCapturing: Sendable {
    /// 返回 nil 表示主人按 Esc 取消；返回 URL 表示截图已写入；抛出错误表示系统工具异常。
    func capture(to destination: URL) async throws -> URL?
}

enum ScreenCaptureError: Error, LocalizedError, Equatable {
    case launchFailed(String)
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let msg): return "没能启动系统截屏：\(msg)"
        case .captureFailed(let msg): return "截屏失败：\(msg)"
        }
    }
}

/// 系统自带截屏：`/usr/sbin/screencapture -i -x <目标文件>`（由系统自行弹屏幕录制权限）。
/// 主人按 Esc 取消时不会产生文件，返回 nil（什么都不做）。
struct SystemScreenCapturer: ScreenCapturing {
    static let executablePath = "/usr/sbin/screencapture"

    func capture(to destination: URL) async throws -> URL? {
        try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: Self.executablePath)
            proc.arguments = ["-i", "-x", destination.path]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = Pipe()
            proc.terminationHandler = { p in
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let fm = FileManager.default
                if fm.fileExists(atPath: destination.path),
                   let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                   size > 0 {
                    cont.resume(returning: destination.standardizedFileURL)
                    return
                }
                // 没生成文件：有明确报错就暴露（Fail Fast），否则视为主人按 Esc 取消。
                if p.terminationStatus != 0 && !errText.isEmpty {
                    cont.resume(throwing: ScreenCaptureError.captureFailed(errText))
                } else {
                    cont.resume(returning: nil)
                }
            }
            do {
                try proc.run()
            } catch {
                cont.resume(throwing: ScreenCaptureError.launchFailed(error.localizedDescription))
            }
        }
    }
}

/// 固定截屏快捷键（⌃⇧A）的生命周期管理：
/// 只在齿轮「显示刘海动态岛」开着时注册，关着时注销；与快速派活快捷键（⌥空格）各用各的 GlobalHotKey ID，互不干扰。
/// 注册不上时设置 `problem`，供齿轮菜单和面板顶部提示。
@MainActor
final class CaptureHotKeyController: ObservableObject {
    let combo: HotKeyCombo = .capture
    @Published private(set) var isRegistered = false
    @Published private(set) var problem: String?

    private let hotKey: GlobalHotKey
    private let registrar: (HotKeyCombo) -> Bool
    private let unregistrar: () -> Void
    private var desiredActive = false

    init(registrar: ((HotKeyCombo) -> Bool)? = nil,
         unregistrar: (() -> Void)? = nil,
         onPress: @escaping () -> Void = {}) {
        let hk = GlobalHotKey()
        hk.onPress = onPress
        self.hotKey = hk
        self.registrar = registrar ?? { hk.register($0) }
        self.unregistrar = unregistrar ?? { hk.unregister() }
    }

    func setOnPress(_ handler: @escaping () -> Void) {
        hotKey.onPress = handler
    }

    /// 随「显示刘海动态岛」开关同步注册 / 注销。
    func setActive(_ active: Bool) {
        desiredActive = active
        if active {
            if isRegistered { return }
            if registrar(combo) {
                isRegistered = true
                problem = nil
                AppLog.info("截屏快捷键 \(combo.display) 已生效")
            } else {
                isRegistered = false
                problem = "截屏快捷键「\(combo.display)」被系统或别的 App 占用了，按了没反应"
                AppLog.info("截屏快捷键 \(combo.display) 注册失败")
            }
        } else {
            unregistrar()
            isRegistered = false
            problem = nil
        }
    }
}
