import SwiftUI
import AppKit

/// 「更改快速派活快捷键」小窗：按下新的组合 → 保存后立即生效；可恢复默认。
@MainActor
final class HotKeyRecorderController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let settings: HotKeySettings
    let capture = HotKeyCapture()
    /// 录键监听：开窗时装、关窗时拆；只处理录制窗自己的按键。
    private var monitor: Any?

    init(settings: HotKeySettings) { self.settings = settings }

    /// offscreen：只为截图画出来，不激活应用、不上屏（验收在背后进行，见 AGENTS.md）。
    func show(offscreen: Bool = false) {
        settings.pause()
        capture.reset()
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: HotKeyRecorderView(
                settings: settings, capture: capture, close: { [weak self] in self?.window?.close() })))
            w.styleMask = [.titled, .closable]
            w.title = "快速派活快捷键"
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            window = w
        }
        window?.center()
        if offscreen { window?.layoutIfNeeded(); return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self else { return e }
                let mine = e.window != nil && e.window === self.window
                return self.capture.handle(keyCode: e.keyCode, flags: e.modifierFlags, inRecorder: mine) ? nil : e
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        settings.resume()
    }
}

/// 录下的新组合。只吃录制窗自己的按键，别的窗口（面板回复框、派活条）照常打字。
@MainActor
final class HotKeyCapture: ObservableObject {
    @Published private(set) var captured: HotKeyCombo?

    func reset() { captured = nil }

    /// 返回 true 表示这个按键被录走了（不再往下传）。
    func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags, inRecorder: Bool) -> Bool {
        guard inRecorder else { return false }
        // 回车 / Esc 不带修饰键时留给「保存」「取消」。
        let plain = flags.intersection([.control, .option, .command]).isEmpty
        if plain && (keyCode == 36 || keyCode == 53) { return false }
        let c = HotKeyCombo(keyCode: UInt32(keyCode), flags: flags)
        if c.isUsable { captured = c } else { NSSound.beep() }
        return true
    }
}

struct HotKeyRecorderView: View {
    @ObservedObject var settings: HotKeySettings
    @ObservedObject var capture: HotKeyCapture
    let close: () -> Void
    private var captured: HotKeyCombo? { capture.captured }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("在任何 App 里按这个组合，就会弹出派活小条。")
                .font(.system(size: 13)).foregroundStyle(Theme.ink2)
            HStack(spacing: 10) {
                Text("现在用：").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                Text(settings.combo.display).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            }
            VStack(spacing: 4) {
                Text(captured?.display ?? "请按下新的组合…")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(captured == nil ? Theme.ink3 : Theme.ink)
                Text("比如 ⌃⌥ 空格、⇧⌘ K").font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
            if let p = settings.problem {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                    Text(p).font(.system(size: 12.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("恢复默认（⌥ 空格）") {
                    if settings.change(to: .standard) { close() }
                }
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let c = captured else { return }
                    if settings.change(to: c) { settings.pause(); close() } else { capture.reset(); settings.pause() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(captured == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.background)
    }
}
