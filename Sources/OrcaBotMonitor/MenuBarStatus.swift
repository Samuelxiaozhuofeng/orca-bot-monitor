import SwiftUI
import AppKit

/// 菜单栏上那一小块：虎鲸图标 + 右上角一个状态小圆点。
/// 没事只有虎鲸；有 bot 在干活带绿点；有等你拍板 / 没看的回复带红点（红点优先）。
/// 数字（如「3 忙 · 1 等你」）默认不显示，齿轮菜单里可以打开。
/// 守卫：`Tests/OrcaBotMonitorTests/MenuBarStatusTests.swift`。
struct MenuBarStatus: Equatable {
    enum Icon: Equatable { case orca, orcaBusy, orcaWaiting, warning }

    var icon: Icon
    /// 图标旁的文字；空 = 只显示图标
    var text: String
    /// 读屏时念的整句
    var spoken: String

    static func make(loaded: Bool, localDown: Bool, busy: Int, waiting: Int, showCounts: Bool = false) -> MenuBarStatus {
        guard loaded else {
            return MenuBarStatus(icon: .orca, text: "", spoken: "Orca Bot 监控，正在读取")
        }
        if localDown {
            return MenuBarStatus(icon: .warning, text: "", spoken: "Orca Bot 监控，本机 Orca 暂时连不上")
        }
        var parts: [String] = []
        if busy > 0 { parts.append("\(busy) 忙") }
        if waiting > 0 { parts.append("\(waiting) 等你") }
        let spoken = parts.isEmpty ? "都空闲" : [
            busy > 0 ? "\(busy) 个在忙" : nil, waiting > 0 ? "\(waiting) 件等你" : nil,
        ].compactMap { $0 }.joined(separator: "，")
        return MenuBarStatus(icon: waiting > 0 ? .orcaWaiting : busy > 0 ? .orcaBusy : .orca,
                             text: showCounts ? parts.joined(separator: " · ") : "",
                             spoken: "Orca Bot 监控，" + spoken)
    }
}

/// 菜单栏独立状态：只在图标、数字或读屏说明真的变了时才发布，
/// 避免面板关着、后台刷新结果没变时反复重画双屏菜单栏图标。
@MainActor
final class MenuBarModel: ObservableObject {
    @Published private(set) var status: MenuBarStatus

    init(status: MenuBarStatus = .make(loaded: false, localDown: false, busy: 0, waiting: 0)) {
        self.status = status
    }

    /// 只有和当前不一样才赋值并发布；返回这次有没有真的更新。
    @discardableResult
    func update(_ next: MenuBarStatus) -> Bool {
        guard status != next else { return false }
        status = next
        return true
    }
}

struct MenuBarLabelView: View {
    @ObservedObject var model: MenuBarModel

    var body: some View {
        MenuBarLabel(status: model.status)
    }
}

struct MenuBarLabel: View {
    let status: MenuBarStatus

    var body: some View {
        HStack(spacing: 4) {
            switch status.icon {
            case .warning: Image(systemName: "exclamationmark.triangle")
            case .orca: Image(nsImage: MenuBarIcon.image(dot: nil, key: "plain"))
            case .orcaBusy: Image(nsImage: MenuBarIcon.image(dot: .systemGreen, key: "busy"))
            case .orcaWaiting: Image(nsImage: MenuBarIcon.image(dot: .systemRed, key: "waiting"))
            }
            if !status.text.isEmpty { Text(status.text) }
        }
        .accessibilityLabel(status.spoken)
    }
}
