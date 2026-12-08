import SwiftUI
import AppKit

/// 顶层容器：让 App 持有 MonitorStore 却不订阅它的变化，避免后台刷新牵连重建 MenuBarExtra 标签。
@MainActor
private final class StoreHolder: ObservableObject {
    let store = MonitorStore()
}

@main
struct OrcaBotMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var holder = StoreHolder()

    init() {
        // 打包脚本用：`--export-icon=<路径.png>` 只导出应用图标就退出，不启动界面。
        if let a = CommandLine.arguments.first(where: { $0.hasPrefix("--export-icon=") }) {
            let ok = (try? OrcaArt.appIconPNG()?.write(to: URL(fileURLWithPath: String(a.dropFirst("--export-icon=".count))))) != nil
            exit(ok ? 0 : 1)
        }
    }

    var body: some Scene {
        let store = holder.store
        MenuBarExtra {
            PanelView(store: store)
                .onAppear { delegate.store = store }
        } label: {
            MenuBarLabelView(model: store.menuBarModel)
                .onAppear { delegate.store = store; delegate.runDebugArgs() }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: MonitorStore?
    var debugWindow: NSWindow?
    var debugArgsDone = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
