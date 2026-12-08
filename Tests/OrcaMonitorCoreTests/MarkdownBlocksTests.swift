import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("Markdown 块级解析")
struct MarkdownBlocksTests {
    @Test("标题、段落与分隔线：区分等级、去掉尾部 #，不把 --- 当成列表")
    func headingsParagraphsAndDivider() {
        let md = """
        # 一级标题
        ## 二级标题 ##
        ### 三级标题

        第一段第一行
        第一段第二行

        ---

        第二段含 **粗体**、*斜体*、`行内代码` 和 [链接](https://example.com)
        """
        let blocks = MarkdownParser.parse(md)
        #expect(blocks == [
            .heading(level: 1, text: "一级标题"),
            .heading(level: 2, text: "二级标题"),
            .heading(level: 3, text: "三级标题"),
            .paragraph("第一段第一行\n第一段第二行"),
            .divider,
            .paragraph("第二段含 **粗体**、*斜体*、`行内代码` 和 [链接](https://example.com)"),
        ])
    }

    @Test("无序列表、缩进子项、任务勾选与有序列表")
    func lists() {
        let md = """
        - 第一项
          - 子项 A
          续行说明
        * [x] 已完成任务
        + [ ] 待办任务

        1. 第一步
        2. 第二步
          1) 细分步骤
        """
        let blocks = MarkdownParser.parse(md)
        #expect(blocks == [
            .bulletList([
                .init(text: "第一项", level: 0, checked: nil),
                .init(text: "子项 A\n续行说明", level: 1, checked: nil),
                .init(text: "已完成任务", level: 0, checked: true),
                .init(text: "待办任务", level: 0, checked: false),
            ]),
            .orderedList([
                .init(number: 1, text: "第一步", level: 0),
                .init(number: 2, text: "第二步", level: 0),
                .init(number: 1, text: "细分步骤", level: 1),
            ]),
        ])
    }

    @Test("代码块保留空行和缩进，支持反引号与波浪线围栏，不误判行内三反引号")
    func codeBlocks() {
        let md = """
        行内带 ```代码``` 的普通段落

        ```swift
        func greet() {

            print("hello")
        }
        ```

        ~~~bash
        echo "hi"
        ~~~
        """
        let blocks = MarkdownParser.parse(md)
        #expect(blocks == [
            .paragraph("行内带 ```代码``` 的普通段落"),
            .codeBlock(language: "swift", code: "func greet() {\n\n    print(\"hello\")\n}"),
            .codeBlock(language: "bash", code: "echo \"hi\""),
        ])
    }

    @Test("引用块支持嵌套段落和列表")
    func blockquoteNested() {
        let md = """
        > **注意**：只在本机收起
        >
        > - 不动 Orca
        > - 有新回复会再出现
        """
        let blocks = MarkdownParser.parse(md)
        #expect(blocks == [
            .quote([
                .paragraph("**注意**：只在本机收起"),
                .bulletList([
                    .init(text: "不动 Orca"),
                    .init(text: "有新回复会再出现"),
                ]),
            ]),
        ])
    }

    @Test("GFM 表格：支持对齐、单元格内转义竖线与行内代码里的竖线，缺列自动补齐")
    func tableParsing() {
        let md = """
        | 模块 | 状态 | 表达式 | 耗时 |
        | :--- | :---: | --- | ---: |
        | 解析器 | 通过 | `a | b` | 0.1s |
        | 渲染 | \\| 正常 | 仅两列
        """
        let blocks = MarkdownParser.parse(md)
        #expect(blocks == [
            .table(
                headers: ["模块", "状态", "表达式", "耗时"],
                alignments: [.leading, .center, .leading, .trailing],
                rows: [
                    ["解析器", "通过", "`a | b`", "0.1s"],
                    ["渲染", "| 正常", "仅两列", ""],
                ]
            ),
        ])
    }

    @Test("真实助手长回复同时包含多种块元素时顺序与内容完整保留")
    func realisticReplyFromFixture() throws {
        let parsed = try OrcaParser.parseLastAssistantMessage(Fixture.data("agent_read_ok"))
        let text = try #require(parsed)
        let blocks = MarkdownParser.parse(text)
        #expect(blocks.count == 4)
        #expect(blocks[0] == .heading(level: 2, text: "新版已安装完成"))
        if case .paragraph(let p) = blocks[1] {
            #expect(p.contains("[发布说明](https://example.com/release)"))
        } else {
            Issue.record("第 2 块应是段落")
        }
        if case .bulletList(let items) = blocks[2] {
            #expect(items.count == 2)
        } else {
            Issue.record("第 3 块应是无序列表")
        }
        if case .table(let headers, let aligns, let rows) = blocks[3] {
            #expect(headers == ["检查项", "结果"])
            #expect(aligns == [.leading, .center])
            #expect(rows.count == 2)
        } else {
            Issue.record("第 4 块应是表格")
        }
    }
}
