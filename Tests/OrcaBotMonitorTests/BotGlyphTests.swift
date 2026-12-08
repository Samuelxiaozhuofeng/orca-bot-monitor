import Testing
@testable import OrcaBotMonitor

@Suite("每个 bot 的小图标")
struct BotGlyphTests {
    @Test("同一个名字每次都分到同一个图标和底色（不随启动变化）")
    func stable() {
        for name in ["新来的帮手", "Atlas", "实验 7 号"] {
            #expect(BotGlyph.forBot(name) == BotGlyph.forBot(name))
        }
        // 写死一个结果：如果哪天换成了每次启动都变的哈希，这里会红。
        #expect(BotGlyph.forBot("Atlas") == BotGlyph(symbol: "lightbulb", tint: .sand))
    }

    @Test("名字里有线索的按线索挑：音视频用声波、阅读用书、VPS 上的用云/机柜")
    func byKeyword() {
        #expect(BotGlyph.forBot("视频剪辑助手").symbol == "waveform")
        #expect(BotGlyph.forBot("读书笔记助手").symbol == "book")
        #expect(BotGlyph.forBot("云端运维").symbol == "cloud")
        #expect(BotGlyph.forBot("远程服务器").symbol == "server.rack")
        #expect(BotGlyph.forBot("代码工程师").symbol == "square.3.layers.3d")
    }

    @Test("认不出的名字也有图标，而且不占用「正在干活」专用的绿色")
    func fallback() {
        for name in ["甲", "乙", "丙", "丁", "Atlas", "Nova", "小七"] {
            let g = BotGlyph.forBot(name)
            #expect(!g.symbol.isEmpty)
            #expect(g.tint != .mint)
        }
    }
}
