import SwiftUI
import AppKit
import ServiceManagement
import OrcaMonitorCore

/// 右上角齿轮：不常动的设置都收在这里（刷新频率、通知、智能过滤、开机自启、退出）。
struct SettingsMenu: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var login: LoginItemModel
    @ObservedObject var hotKeys: HotKeySettings
    @ObservedObject var captureHotKey: CaptureHotKeyController
    @ObservedObject var smartFilter: SmartFilterSettings
    @ObservedObject var alertSounds: AlertSoundController

    var body: some View {
        Menu {
            Button("立即刷新") { store.refreshNow() }
                .keyboardShortcut("r")
                .disabled(store.isRefreshing)
            Divider()
            Picker("定时检查（有变化随时更新）", selection: $store.refreshInterval) {
                ForEach(MonitorStore.intervals, id: \.self) { Text("每 \($0) 秒").tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("扫描 VPS", isOn: $store.scanVPS)
            Toggle("有变化时弹通知", isOn: $store.notificationsOn)
            if store.notificationsBlockedBySystem {
                Button("系统还没允许弹通知，去打开…") { Notifier.openSystemSettings() }
            }
            Toggle("开机自动启动", isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
            Toggle("菜单栏图标旁显示数字", isOn: $store.showMenuBarCounts)
            Toggle("显示刘海动态岛", isOn: $store.showNotchIsland)
            if store.showNotchIsland {
                Picker("刘海主题：\(store.islandTheme.label)", selection: $store.islandTheme) {
                    ForEach(IslandTheme.allCases) { Text($0.label).tag($0) }
                }
            }
            Divider()
            Toggle("提示音", isOn: $alertSounds.isEnabled)
            Menu("忙完：\(alertSounds.finished.label)") {
                ForEach(AlertSound.allCases) { sound in
                    Toggle(sound.label, isOn: Binding(
                        get: { alertSounds.finished == sound },
                        set: { _ in alertSounds.selectFinished(sound) }
                    ))
                }
            }
            .disabled(!alertSounds.isEnabled)
            Menu("等你拍板：\(alertSounds.needsYou.label)") {
                ForEach(AlertSound.allCases) { sound in
                    Toggle(sound.label, isOn: Binding(
                        get: { alertSounds.needsYou == sound },
                        set: { _ in alertSounds.selectNeedsYou(sound) }
                    ))
                }
            }
            .disabled(!alertSounds.isEnabled)
            Divider()
            Toggle("智能过滤", isOn: $smartFilter.isEnabled)
                .disabled(!smartFilter.hasKey)
            Text(smartFilter.hasKey ? "Gemini 钥匙：已设置" : "Gemini 钥匙：未设置（保存钥匙后可打开）")
            if let err = smartFilter.lastError {
                Text("⚠︎ 最近出错（\(SmartFilterTime.stamp(err.at))）：\(Summary.oneLine(err.message, max: 55))")
            }
            Button("智能过滤设置…") { store.smartFilterWindow.show() }
            Divider()
            Text("快速派活快捷键：\(hotKeys.combo.display)")
            if let p = hotKeys.problem { Text("⚠︎ " + p) }
            Button("更改快捷键…") { store.recorder.show() }
            Button("恢复默认（⌥ 空格）") { hotKeys.restoreDefault() }
                .disabled(hotKeys.combo == .standard && hotKeys.problem == nil)
            if store.showNotchIsland {
                Text("截屏丢给虎鲸：\(captureHotKey.combo.display)")
                if let cp = captureHotKey.problem { Text("⚠︎ " + cp) }
            }
            if !store.timingText.isEmpty {
                Divider()
                Text(store.timingText)
            }
            Divider()
            Button("退出 Orca Bot 监控") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink2)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Theme.chipFill))
                .overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: 1))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("设置")
        .accessibilityLabel("设置")
    }
}

/// 面板开着时 ⌘R 刷新、⌘Q 退出（菜单没点开时，菜单项上的快捷键不一定生效，这里兜底）。
struct PanelShortcuts: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        Group {
            Button("") { store.refreshNow() }.keyboardShortcut("r")
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        .buttonStyle(.plain)
        .focusable(false)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// 开机自启（登录项）的开关状态。以系统实际状态为准。
@MainActor
final class LoginItemModel: ObservableObject {
    @Published private(set) var isOn = LoginItem.isOn
    /// 没设成功或还需要用户去系统设置里点一下时的说明。
    @Published private(set) var note: String?

    func set(_ on: Bool) {
        note = LoginItem.set(on)
        isOn = LoginItem.isOn
    }

    /// 用户可能在系统设置里改过登录项：每次打开面板都重新看一眼。
    func sync() {
        isOn = LoginItem.isOn
        if isOn { note = nil }
    }
}

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on && SMAppService.mainApp.status == .requiresApproval {
                return "开机自启还需要在「系统设置 → 通用 → 登录项」里允许一下"
            }
            return nil
        } catch {
            return "设置开机自启没成功：\(error.localizedDescription)"
        }
    }
}
