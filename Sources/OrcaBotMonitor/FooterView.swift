import SwiftUI
import OrcaMonitorCore

/// 面板底部只留最常用的两样：左边「什么时候更新的」（点一下立即刷新），右边「打开 Orca」。
struct FooterView: View {
    @ObservedObject var store: MonitorStore
    @State private var hoverRefresh = false
    @State private var hoverOpen = false
    @State private var hoverQuick = false
    @State private var tick = Date()
    @ObservedObject private var hotKeys: HotKeySettings

    init(store: MonitorStore) {
        self.store = store
        _hotKeys = ObservedObject(wrappedValue: store.hotKeys)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button { store.refreshNow() } label: {
                HStack(spacing: 7) {
                    Group {
                        if store.isPanelVisible && store.isRefreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium))
                        }
                    }
                    .frame(width: 14, height: 14)
                    statusText
                }
                .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
            }
            .buttonStyle(RowHighlightStyle(hover: hoverRefresh, radius: 8))
            .onHover { hoverRefresh = $0 }
            .disabled(store.isRefreshing)
            .help("立即刷新（有变化随时更新，另每 \(store.refreshInterval) 秒定时检查）")
            .accessibilityLabel("立即刷新")
            .padding(.leading, -8)
            Spacer()
            Button { store.openQuickDispatch() } label: {
                HStack(spacing: 6) {
                    Text("派活").font(.system(size: 13.5, weight: .semibold))
                    Text(hotKeys.combo.display).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.cardStroke, lineWidth: 1))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.chipFill))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
                .brightness(hoverQuick ? 0.03 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hoverQuick = $0 }
            .help("给某个 bot 派一句话（在任何 App 里按 \(hotKeys.combo.display) 也能打开）")
            Button { store.openOrca() } label: {
                HStack(spacing: 6) {
                    Text("打开 Orca").font(.system(size: 13.5, weight: .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: 10.5, weight: .bold))
                }
                .foregroundStyle(Theme.onBrand)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brand))
                .brightness(hoverOpen ? 0.06 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hoverOpen = $0 }
            .help("把 Orca 切到前台")
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 11)
        .background(Theme.footer)
    }

    @ViewBuilder private var statusText: some View {
        if let t = store.lastRefresh {
            Text(Self.updatedText(TimeText.ago(t, now: max(tick, store.panelNow)))).monospacedDigit()
                .task(id: store.isPanelVisible) {
                    guard store.isPanelVisible else { return }
                    tick = Date()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15), tolerance: .seconds(1))
                        guard !Task.isCancelled else { break }
                        tick = Date()
                    }
                }
        } else {
            Text("正在读取…")
        }
    }

    /// 「刚刚更新」「5 分钟前更新」
    static func updatedText(_ ago: String) -> String { ago + "更新" }
}
