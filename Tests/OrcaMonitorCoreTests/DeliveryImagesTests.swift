import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("交付图片路径识别")
struct DeliveryImagesTests {
    let home = "/Users/tester"

    @Test("识别三种写法：Markdown 图片/链接、反引号、裸绝对路径（含空格、~/、file://）")
    func extractsAllThreeSyntaxes() {
        let text = """
        已经改完，请验收：
        1. ![浅色截图](/tmp/light.png)
        2. [深色对比](file:///tmp/my%20shots/dark%20mode.JPG "hover")
        3. ![尖括号](</tmp/with space/shot (1).webp>)
        4. 反引号写法：`~/Desktop/Screen Shot 1.heic` 和 `file:///var/tmp/anim.gif`
        5. 裸路径：截图放在 /Users/tester/Pictures/Final Output/preview.jpeg，还有 ~/Downloads/extra.PNG！
        """
        let got = DeliveryImages.extract(from: text, homeDirectory: home)
        #expect(got == [
            "/tmp/light.png",
            "/tmp/my shots/dark mode.JPG",
            "/tmp/with space/shot (1).webp",
            "/Users/tester/Desktop/Screen Shot 1.heic",
            "/var/tmp/anim.gif",
            "/Users/tester/Pictures/Final Output/preview.jpeg",
            "/Users/tester/Downloads/extra.PNG",
        ])
    }

    @Test("按首次出现顺序去重，~/ 与展开后路径、file:// 与裸路径视为同一张")
    func deduplicatesInOrderOfAppearance() {
        let text = """
        先看 `~/Desktop/a.png`，再看 ![图B](/tmp/b.jpg)。
        重复一次 file:///Users/tester/Desktop/a.png 和 [图A](/Users/tester/Desktop/a.png) 以及 /tmp/b.jpg。
        最后一张 /tmp/c.webp。
        """
        let got = DeliveryImages.extract(from: text, homeDirectory: home)
        #expect(got == [
            "/Users/tester/Desktop/a.png",
            "/tmp/b.jpg",
            "/tmp/c.webp",
        ])
    }

    @Test("只认支持的 6 种图片格式，不认其它文件、相对路径、网络网址")
    func ignoresNonImagesRelativePathsAndWebURLs() {
        let text = """
        - 网络图：https://example.com/images/shot.png 和 http://localhost:3000/a/b.jpg
        - Markdown 网图：![web](https://cdn.example.com/demo.webp) 和 [app](orca://bot/1/img.png)
        - 反引号网图：`https://example.com/c.png`
        - 非图片：`/tmp/crash.log`、[报告](/tmp/report.pdf)、/tmp/archive.zip、/tmp/note.md
        - 相对路径：assets/shot.png、./local.png、../parent.jpg
        - 假目录名：/tmp/a.png/subdir
        - 唯一真图：/tmp/real shot.heic
        """
        let got = DeliveryImages.extract(from: text, homeDirectory: home)
        #expect(got == ["/tmp/real shot.heic"])
    }

    @Test("同句前有普通目录或斜杠词时，不跨越并吞进后面的裸图片路径")
    func doesNotSwallowPrecedingDirectoriesOrSlashes() {
        let text = """
        已修改 /Users/tester/work/repo，并完成 A/B 测试；截图在 /tmp/final shot.png
        另外两张空格分隔：/tmp/one.png /tmp/two.jpg
        """
        let got = DeliveryImages.extract(from: text, homeDirectory: home)
        #expect(got == [
            "/tmp/final shot.png",
            "/tmp/one.png",
            "/tmp/two.jpg",
        ])
    }

    @Test("反引号里「命令 + 路径」能认出图片；反引号里纯路径仍只认一次不重复")
    func extractsImageInsideBacktickCommandWithoutDuplicatingPureBacktick() {
        let text = """
        点开看效果：`open /tmp/a.png` 或 `qlmanage -p "/tmp/my shot/b.jpg"`
        纯路径不重复：`/tmp/c.webp` 和 `~/Desktop/d.heic`
        非图片命令不误认：`open https://example.com/e.png` 与 `cat /tmp/run.log`
        """
        let got = DeliveryImages.extract(from: text, homeDirectory: home)
        #expect(got == [
            "/tmp/a.png",
            "/tmp/my shot/b.jpg",
            "/tmp/c.webp",
            "/Users/tester/Desktop/d.heic",
        ])
    }
}
