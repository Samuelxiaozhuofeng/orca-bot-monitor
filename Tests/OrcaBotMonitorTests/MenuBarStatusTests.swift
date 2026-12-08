import Testing
@testable import OrcaBotMonitor

@Suite("菜单栏图标与文字")
struct MenuBarStatusTests {
    @Test("全空闲：只有虎鲸，没有圆点也没有文字")
    func idleShowsIconOnly() {
        let s = MenuBarStatus.make(loaded: true, localDown: false, busy: 0, waiting: 0, showCounts: true)
        #expect(s.text.isEmpty)
        #expect(s.icon == .orca)
    }

    @Test("默认只有图标和圆点，不带数字")
    func noCountsByDefault() {
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 3, waiting: 1).text.isEmpty)
    }

    @Test("打开「显示数字」后带简短数字：几个在忙、几件等你")
    func countsShown() {
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 3, waiting: 0, showCounts: true).text == "3 忙")
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 0, waiting: 2, showCounts: true).text == "2 等你")
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 3, waiting: 1, showCounts: true).text == "3 忙 · 1 等你")
    }

    @Test("圆点区分三种情况：没事 / 有人在忙 / 有事等你（等你优先）")
    func dotTellsState() {
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 2, waiting: 0).icon == .orcaBusy)
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 2, waiting: 1).icon == .orcaWaiting)
        #expect(MenuBarStatus.make(loaded: true, localDown: false, busy: 0, waiting: 1).icon == .orcaWaiting)
    }

    @Test("本机 Orca 连不上：换成提醒图标，不显示过时的数字")
    func localDownShowsWarning() {
        let s = MenuBarStatus.make(loaded: true, localDown: true, busy: 2, waiting: 1, showCounts: true)
        #expect(s.icon == .warning)
        #expect(s.text.isEmpty)
    }

    @Test("还没读到第一轮：只有图标，不显示 0，也不亮圆点")
    func beforeFirstLoad() {
        let s = MenuBarStatus.make(loaded: false, localDown: false, busy: 0, waiting: 0, showCounts: true)
        #expect(s.text.isEmpty)
        #expect(s.icon == .orca)
    }

    @Test("不出现表情符号")
    func noEmoji() {
        let s = MenuBarStatus.make(loaded: true, localDown: false, busy: 1, waiting: 1, showCounts: true)
        #expect(!s.text.unicodeScalars.contains { $0.properties.isEmojiPresentation })
    }

    @Test("抬头那句现状：等你的事优先，其次说几个在干活，本机连不上时不报过时的数")
    func headerSummary() {
        #expect(HeaderSummary.text(loaded: true, localDown: false, busy: 1, waiting: 1) == "1 项待你处理")
        #expect(HeaderSummary.text(loaded: true, localDown: false, busy: 2, waiting: 0) == "没有要你处理的事 · 2 个在干活")
        #expect(HeaderSummary.text(loaded: true, localDown: false, busy: 0, waiting: 0) == "没有要你处理的事")
        #expect(!HeaderSummary.text(loaded: true, localDown: true, busy: 2, waiting: 1).contains("1"))
        #expect(HeaderSummary.text(loaded: false, localDown: false, busy: 0, waiting: 0) == "正在读取…")
    }

    @Test("底部的更新时间：「刚刚更新」「5 分钟前更新」")
    func footerText() {
        #expect(FooterView.updatedText("刚刚") == "刚刚更新")
        #expect(FooterView.updatedText("5 分钟前") == "5 分钟前更新")
    }
}
