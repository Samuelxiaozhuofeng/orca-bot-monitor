import SwiftUI
import AppKit
import OrcaMonitorCore

/// 「智能过滤」设置小窗：开关、粘贴保存 Gemini 钥匙（写入系统钥匙串，不回显明文）、显示最近一次报错。
@MainActor
final class SmartFilterWindowController: NSObject {
    private var window: NSWindow?
    private let settings: SmartFilterSettings

    init(settings: SmartFilterSettings) {
        self.settings = settings
    }

    /// offscreen：只为截图画出来，不激活应用、不上屏（验收在背后进行，见 AGENTS.md）。
    func show(offscreen: Bool = false) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SmartFilterSettingsView(
                settings: settings,
                close: { [weak self] in self?.window?.close() }
            )))
            w.styleMask = [.titled, .closable]
            w.title = "智能过滤"
            w.isReleasedWhenClosed = false
            w.level = .floating
            window = w
        }
        window?.center()
        if offscreen {
            window?.layoutIfNeeded()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func snapshot() -> NSBitmapImageRep? {
        guard let view = window?.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
}

struct SmartFilterSettingsView: View {
    @ObservedObject var settings: SmartFilterSettings
    let close: () -> Void
    @State private var keyDraft = ""
    @State private var savedBanner = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("机器人对话来了新回复时，先请 Gemini Decision 1 判断要不要打扰你。需要补充信息、需要拍板、交付待验收的照常推送；开工通知、进度播报、内部处理会自动收起。")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)

            // 开关卡片
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("启用智能过滤")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(settings.hasKey ? "只判断机器人主页里的未读回复，不影响等你拍板。" : "保存 Gemini 钥匙后即可打开。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                }
                Spacer()
                Toggle("", isOn: $settings.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!settings.hasKey)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))

            // 钥匙串卡片
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Gemini 钥匙")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    if settings.hasKey {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.green)
                            Text("已设置")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.green)
                        }
                    } else {
                        Text("未设置")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                    }
                }

                SecureField(settings.hasKey ? "粘贴新钥匙以替换（当前钥匙不回显）" : "粘贴 Gemini API 钥匙…", text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitKey() }

                HStack(spacing: 8) {
                    Text(savedBanner ? "已保存到本机系统钥匙串。" : "仅存本机钥匙串，不回显、不写日志。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(savedBanner ? Theme.green : Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    if settings.hasKey {
                        Button("清除") {
                            savedBanner = false
                            _ = settings.clearKey()
                        }
                    }
                    Button("保存钥匙") { commitKey() }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let keyErr = settings.keyStoreError {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warning)
                        Text(keyErr)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))

            // 最近一次接口报错（不吞错）
            if let err = settings.lastError {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.warning)
                        Text("最近一次判定出错")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text(SmartFilterTime.stamp(err.at))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink2)
                    }
                    Text(err.message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("出错时对应未读会照常推送，不会漏掉。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.warning.opacity(0.45), lineWidth: 1))
            }

            HStack {
                Spacer()
                Button("完成", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(Theme.background)
    }

    private func commitKey() {
        let draft = keyDraft
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if settings.saveKey(draft) {
            keyDraft = ""
            savedBanner = true
        }
    }
}
