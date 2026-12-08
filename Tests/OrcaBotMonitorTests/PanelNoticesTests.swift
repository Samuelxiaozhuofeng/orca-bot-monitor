import Foundation
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

@Suite("提示条与空状态")
struct PanelNoticesTests {
    @Test("提示条：读取中配转圈，连不上/没读全配提醒")
    func noticeKinds() {
        let n = PanelNotice.forHosts(["VPS 读取中，先显示上次的结果", "VPS 暂时连不上", "本机 Orca 这次没读全，稍后再试"])
        #expect(n.map(\.kind) == [.loading, .warning, .warning])
        #expect(n.map(\.text) == ["VPS 读取中，先显示上次的结果", "VPS 暂时连不上", "本机 Orca 这次没读全，稍后再试"])
    }

    /// 用数据层真实整理出的结果来判断，保证「有机器没读到」这件事和提示条同源。
    private func kind(_ hosts: [HostSnapshot], loaded: Bool = true) -> EmptyKind {
        let panel = PanelModel.build(MonitorSnapshot(hosts: hosts, takenAt: Date()))
        return EmptyKind.decide(loaded: loaded,
                                localDown: hosts.first { $0.host == .local }?.reachable == false,
                                hasHostNotices: !panel.unreachableNotes.isEmpty)
    }

    @Test("本机没条目、VPS 超时：不能说「现在没什么事」")
    func vpsDownIsNotCalm() {
        let hosts = [HostSnapshot(host: .local, reachable: true),
                     HostSnapshot.unreachable(.remote("vps"), elapsed: 10, error: "超时")]
        #expect(kind(hosts) == .partial)
    }

    @Test("本机没条目、VPS 还在读取：不能说「现在没什么事」")
    func vpsLoadingIsNotCalm() {
        let hosts = [HostSnapshot(host: .local, reachable: true),
                     HostSnapshot(host: .remote("vps"), reachable: false, isLoading: true)]
        #expect(kind(hosts) == .partial)
    }

    @Test("所有机器都读到了且都没条目：才说「现在没什么事」")
    func allReadAndEmptyIsCalm() {
        #expect(kind([HostSnapshot(host: .local, reachable: true)]) == .calm)
        #expect(kind([HostSnapshot(host: .local, reachable: true),
                      HostSnapshot(host: .remote("vps"), reachable: true)]) == .calm)
    }

    @Test("本机 Orca 连不上：给「打开 Orca」的状态；第一轮没回来：读取中")
    func localDownAndLoading() {
        #expect(kind([HostSnapshot.unreachable(.local, elapsed: 1, error: "连不上")]) == .localDown)
        #expect(kind([], loaded: false) == .loading)
    }

    @Test("关掉「扫描 VPS」时的轻提示文案与样式，且本机空闲时仍判为「现在没什么事」")
    func vpsScanOffNotice() {
        #expect(PanelNotice.vpsScanOff == PanelNotice(kind: .info, text: "没在看 VPS（齿轮里可打开）"))
        // 关掉扫描 VPS 后只剩本机主机，unreachableNotes 为空，空状态不会误判成「还有机器没读到」
        #expect(kind([HostSnapshot(host: .local, reachable: true)]) == .calm)
    }

    @Test("最近忙完的行：悬停提示是完整的最后一句，不截断")
    func hoverShowsFullSentence() {
        let long = String(repeating: "这是很长的一句话，", count: 20) + "到这里才结束。"
        let hover = IdleBotRow.hoverText(long)
        #expect(hover.hasSuffix("到这里才结束。"))
        #expect(!hover.hasSuffix("…"))
        #expect(IdleBotRow.hoverText(nil) == "点一下，在 Orca 里打开")
    }
}
