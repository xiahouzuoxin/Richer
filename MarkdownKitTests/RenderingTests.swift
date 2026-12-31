import SwiftUI
import XCTest
@testable import RicherMarkdown

final class RenderingTests: XCTestCase {
    func testDisplayBoundariesAndContrast() throws {
        for source in ["\\[a+\nb\\]", "$$a+\nb$$", "```tex\n\\[a+\nb\\]\n```"] {
            let blocks = try XCTUnwrap(MarkdownBlock.parse(source,size:14))
            guard case .equation(let body,_) = blocks.first else { return XCTFail(source) }
            XCTAssertEqual(body,"a+\nb")
        }
        XCTAssertEqual(FlowGraph.contrastingInk(.blue),NSColor.white)
        XCTAssertEqual(FlowGraph.contrastingInk(.yellow),NSColor.black)
    }

    func testFences() throws {
        let code = "let 名字 = \"🙂\"\n  return 1"
        let source = "**前文**\n```swift\n\(code)\n```\nAfter"
        let parts = try XCTUnwrap(MarkdownBlock.parse(source,size:16))
        XCTAssertEqual(parts.count,3)
        guard case let .code(lang,body,style) = parts[1] else { return XCTFail() }
        XCTAssertEqual(lang,"swift")
        XCTAssertEqual(body,code)
        XCTAssertEqual(String(try XCTUnwrap(style).characters),code)
        let incomplete = "```swift\nlet x = 1"
        guard case .prose(let literal) = MarkdownBlock.parse(incomplete,size:16)?.first else { return XCTFail() }
        XCTAssertEqual(String(literal.characters),incomplete)
        XCTAssertNil(MarkdownBlock.parse("The price is $2.50.",size:16))
        XCTAssertNil(AnswerTable.blocks("```\n|a|b|\n|--|--|\n|1|2|\n```"))
    }
    func testStreaming() {
        let parser = MarkdownStream()
        let code = "```swift\nlet a = 1\n\nlet b = 2\n```"
        let first = "Intro **bold**\n\n"
        let answer = first + code + "\nNext **chunk"
        var prefix = ""
        for c in answer {
            prefix.append(c)
            let live = parser.read(prefix)
            let cold = MarkdownStream().read(prefix)
            XCTAssertEqual(live.completed,cold.completed)
            XCTAssertEqual(live.tail,cold.tail)
            XCTAssertEqual(live.fence,cold.fence)
        }
        XCTAssertEqual(parser.read(answer).completed,["Intro **bold**",code])
        XCTAssertEqual(parser.read(answer).tail,"Next **chunk")
        XCTAssertEqual(parser.read("replacement").completed,[])
        XCTAssertEqual(parser.read("```mermaid\nA -->").fence,"mermaid")
        XCTAssertEqual(parser.read("$$\nx^2\n$$\r\nMore").completed,["$$\nx^2\n$$"])
        XCTAssertEqual(parser.read("é\n\nEnd").completed.first?.utf8.count,2)
        XCTAssertEqual(parser.read("e\u{301}\n\nEnd").completed.first?.utf8.count,3)
        XCTAssertEqual(parser.read(String(repeating:"a\n\n",count:300)).completed.count,96)
    }

    func testStreamingFinalDelimiter() {
        for (open, close) in [("~~~mermaid","~~~"),("~~~svg","~~~~"),("$$","$$"),("\\[","\\]")] {
            let parser = MarkdownStream()
            let block = open + "\nx\n" + close
            XCTAssertEqual(parser.read(block).completed,[block])
            XCTAssertTrue(parser.read(block + "more").completed.isEmpty)
            XCTAssertEqual(parser.read(block + "\nnext").tail,"next")
        }
    }

    func testGraph() throws {
        let g = try XCTUnwrap(FlowGraph("flowchart LR\nA[开始] -->|yes| B --> C[Finish]\nA --> D"))
        XCTAssertEqual(g.edges.count,3)
        XCTAssertGreaterThan(g.positions[1].x,g.positions[0].x)
        XCTAssertNotEqual(g.positions[1].y,g.positions[3].y)
        XCTAssertEqual(FlowGraph("flowchart TD\nA --> B --> A")?.routes.count,2)
        XCTAssertNil(FlowGraph("graph LR\nA --> B\nclick A href"))
        let decision = try XCTUnwrap(FlowGraph("graph TD\nA(Start) --> B{decision} -->|yes| C"))
        XCTAssertEqual(decision.shapes, [.rounded, .decision, .box])
        XCTAssertNil(FlowGraph("graph TD\nA --> B{decision)"))
        XCTAssertNil(FlowGraph("graph TD\n" + (0...25).map{"A\($0)"}.joined(separator:"-->")))
    }
    func testMermaidLabelsAndRouting() throws {
        let graph = try XCTUnwrap(FlowGraph("""
        flowchart TD
        A(["x[0] < 5<br/>中文"]) --> B{Ready}
        B -- yes --> C[Done]
        B -->|retry| A
        C -.-> C
        style A fill:#abc,color:#012345,stroke:#eee
        """))
        XCTAssertEqual(graph.names.first,"x[0] < 5\n中文")
        XCTAssertNotNil(graph.paints[0]?.ink)
        XCTAssertEqual(graph.edges.map(\.label),["","yes","retry",""])
        XCTAssertEqual(graph.routes.count,4)
        XCTAssertTrue(graph.routes.flatMap { $0 }.allSatisfy(CGRect(origin:.zero,size:graph.extent).contains))
        let reverse = try XCTUnwrap(FlowGraph("graph RL; A --> B"))
        XCTAssertGreaterThan(reverse.positions[0].x,reverse.positions[1].x)
    }

    func testMermaidFamiliesAndFallback() throws {
        let sequence = try XCTUnwrap(FlowGraph("sequenceDiagram\nparticipant A as Client\nA->>B: Hello\nB-->>A: OK"))
        XCTAssertEqual(sequence.names,["Client","B"])
        XCTAssertEqual(sequence.edges.last?.line,.dashed)
        XCTAssertEqual(FlowGraph("mindmap\n  root((Root))\n    Left\n    Right")?.edges.map(\.from),[0,0])
        XCTAssertEqual(FlowGraph("classDiagram\nCar <|-- Truck")?.edges.first?.line,.inheritance)
        XCTAssertEqual(FlowGraph("stateDiagram-v2\n[*] --> OK\nOK --> [*]")?.names.count,3)
        XCTAssertEqual(FlowGraph("pie title Test\n \"Yes\" : 3\n \"No\" : 2")?.values,[3,2])
        for code in ["pie\n\"A\" : nan","pie\n\"A\" : 0","gantt\nsection Work","graph TD\nA --> B\nclick B href","graph TD\nA --> B\nstyle B stroke:bad"] {
            guard case let .code(_,raw,_) = MarkdownBlock.parse("```mermaid\n\(code)\n```",size:16)?.first else { return XCTFail() }
            XCTAssertEqual(raw,code)
        }
        XCTAssertNil(FlowGraph(String(repeating:"x",count:8193)))
    }

    private func inline(_ s:String) -> String? {
        MathText.inline(s,size:16)?.parts.map {
            switch $0 {
            case .prose(let text): return String(text.characters)
            case .formula(let tex,_): return tex
            }
        }.joined()
    }
    @MainActor func testBoxedPair() throws {
        let source = #"""
        **傅立叶变换公式：**
        \[
        \boxed{F(\omega)=\int_{-\infty}^{+\infty}f(t)e^{-i\omega t}\,dt}
        \]
        **傅立叶逆变换公式：**
        \[
        \boxed{f(t)=\frac{1}{2\pi}\int_{-\infty}^{+\infty}F(\omega)e^{i\omega t}\,d\omega}
        \]
        其中，\(f(t)\) 是时域信号，\(F(\omega)\) 是频谱。
        """#
        let format = AnswerFormat.parse(source,size:16)
        guard case .blocks(let blocks) = format else { return XCTFail() }
        var heights = [CGFloat]()
        for case .equation(let tex,let original) in blocks {
            XCTAssertTrue(original.contains(tex))
            let layout = try XCTUnwrap(MathText.layout(tex,size:16,display:true))
            XCTAssertTrue(layout === MathText.layout(tex,size:16,display:true))
            XCTAssertGreaterThan(layout.image.size.width,100)
            heights.append(layout.image.size.height)
        }
        XCTAssertEqual(heights.count,2)
        XCTAssertTrue(heights.allSatisfy { $0 > 32 })
        let view = AnswerBody(source:source,format:format).font(.system(size:16))
            .frame(width:560,alignment:.leading).padding()
            .foregroundStyle(Color.primary).background(Color(nsColor:.textBackgroundColor))
        let renderer = ImageRenderer(content:view.environment(\.colorScheme,.light))
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage:try XCTUnwrap(renderer.cgImage))
        XCTAssertGreaterThan(bitmap.pixelsHigh,200)
        if let path = ProcessInfo.processInfo.environment["RICHER_FORMULA_PREVIEW"] {
            let dark = ImageRenderer(content:view.environment(\.colorScheme,.dark))
            dark.scale = 2
            let darkBitmap = NSBitmapImageRep(cgImage:try XCTUnwrap(dark.cgImage))
            try XCTUnwrap(darkBitmap.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:path+".dark.png"))
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:path))
        }
    }
    func testStreamedMathAndTable() throws {
        let body = #"""
        其中卷积定义为：
        \[
        (x*y)(t)=\int_{-\infty}^{+\infty}x(\tau)y(t-\tau)\,d\tau
        \]

        |函数|时域 \(x(t)\)|频域 \(X(\omega)\)|
        |---|---|---|
        |冲激|\(\delta(t)\)|\(1\)|
        |时移|\(\delta(t-t_0)\)|\(e^{-j\omega t_0}\)|
        """# + "\n"
        let live = AnswerTable.Stream()
        var partial = ""
        for c in body {
            partial.append(c)
            _ = live.blocks(partial)
        }
        let blocks = try XCTUnwrap(AnswerTable.blocks(body))
        XCTAssertEqual(live.blocks(body),blocks)
        guard case .prose(let text) = blocks.first,
              case .blocks(let rendered) = AnswerFormat.parse(text,size:16),
              case .equation = rendered.last,
              case .table(let table) = blocks.last else { return XCTFail("Missing equation or table") }
        XCTAssertEqual(inline(table.headers[2]),"频域 X(\\omega)")
        XCTAssertEqual(inline(table.rows[1][2]),"e^{-j\\omega t_0}")
    }

    @MainActor func testFourier() throws {
        let source = #"""
        其中卷积定义为：
        \[
        (x*y)(t)=\int_{-\infty}^{+\infty}x(\tau)y(t-\tau)\,d\tau
        \]
        """#
        let blocks = try XCTUnwrap(MarkdownBlock.parse(source,size:16))
        guard case .equation(let value,let original) = blocks.last else { return XCTFail() }
        XCTAssertTrue(original.contains(value))
        XCTAssertNotNil(MathText.layout(value,size:16,display:true))
        let cells = [#"\(X(\omega)\)"#,#"\(\delta(t-t_0)\)"#,#"\(e^{-j\omega t_0}\)"#,
                     #"\(2\pi\delta(\omega-\omega_0)\)"#,#"\(\cos(\omega_0 t)\)"#,
                     #"\(\frac{\pi}{j}[\delta(\omega-\omega_0)-\delta(\omega+\omega_0)]\)"#,
                     #"\(\frac{1}{a+j\omega}\)"#]
        for cell in cells {
            let result = try XCTUnwrap(inline(cell))
            XCTAssertNotNil(MathText.layout(result,size:16,display:false),cell)
        }
        let table = AnswerTable(headers:["函数","频域"],rules:["---","---"],rows:(0..<8).map { ["sample",cells[$0%cells.count]] })
        XCTAssertNil(TabularText(table:table,rows:table.rows,size:16,alignments:[.leading,.leading]))
        XCTAssertEqual(inline(#"**频率** $x^2$ 和 \(\omega\)"#),#"频率 x^2 和 \omega"#)
        XCTAssertNil(inline("$12 and $20"))
    }
    @MainActor func testFormula() {
        XCTAssertEqual(inline(#"中文 \(x^2\) + \(\alpha\)"#),#"中文 x^2 + \alpha"#)
        XCTAssertNil(inline("A $5 price"))
        XCTAssertNil(inline(#"`\(x^2\)`"#))
        for bad in [#"\input{external}"#,#"\frac{a}{b"#,String(repeating:"{",count:200)+"z"+String(repeating:"}",count:200)] {
            XCTAssertNil(MathText.layout(bad,size:16,display:true))
        }
        for tex in [#"E=mc^{2}+\alpha_1"#,#"\frac{1}{2}"#,#"\sqrt{a^2+b^2}"#,#"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#] {
            XCTAssertNotNil(MathText.layout(tex,size:16,display:true),tex)
        }
    }
    func testVectorSafety() async {
        for text in [#"<svg><script/></svg>"#,#"<svg><image href="https://example.org"/></svg>"#] {
            let result = await VectorPreview.render(text,size:32)
            XCTAssertNil(result)
        }
    }
    @MainActor func testPublicAPI() {
        _ = RicherMarkdown("# Title")
        _ = RicherMarkdown("content",size:20,streaming:true,showSource:true)
    }
}

extension RenderingTests {
    @MainActor func testTranscriptBudgetAndRelease() throws {
        let layout = TranscriptLayout()
        let source = "| A | B |\n|---|---|\n|1|2|\n|3|4|\n|5|6|\n|7|8|"
        func sheet(_ key: Int) throws -> NSAttributedString {
            let blocks = try XCTUnwrap(layout.parsedBlocks(source.replacingOccurrences(of:"A",with:"A\(key)")))
            guard case .table(let t) = blocks.first else { throw NSError(domain:"Not a table",code:1) }
            return try XCTUnwrap(layout.sheet(t,size:16,alignments:t.headers.indices.map(t.alignment))).body
        }
        let first = try sheet(0)
        for i in 1...10 { _ = try sheet(i) }
        XCTAssertTrue(try sheet(0) === first)
        for i in 11...21 { _ = try sheet(i) }
        XCTAssertFalse(try sheet(0) === first)
        weak var body = try sheet(21)
        XCTAssertNotNil(body)
        layout.purge()
        XCTAssertNil(body)
        XCTAssertNotNil(layout.prepared("**Title**\n\nBody",size:16))
        XCTAssertNil(layout.lookup("**Title**\n\nBody",size:18))
        XCTAssertNil(layout.prepared(String(repeating:"x",count:1281),size:16))
        XCTAssertNil(layout.prepared("~~~swift\nlet x = 1\n~~~",size:16))
    }

    func testSyntaxBoundaries() throws {
        let table = "| A | B |\n|---|---|\n|1|2|"
        XCTAssertNil(AnswerTable.blocks("~~~~\n~~~\n" + table + "\n~~~~"))
        XCTAssertNotNil(AnswerTable.blocks("~~~~\n~~~\n~~~~\n" + table))
        XCTAssertNil(CodeStyle.highlight("x // y",language:"py"))
        XCTAssertNil(CodeStyle.highlight("x--",language:"js"))
        XCTAssertNotNil(CodeStyle.highlight("x -- comment",language:"sql"))
        XCTAssertNotNil(CodeStyle.highlight("/* note */",language:"swift"))
        let list = try XCTUnwrap(MarkdownAnswer.parse("1. parent\n   - child",size:16))
        XCTAssertTrue(String(list.characters).contains("    •  child"))
    }

    func testVectorBounds() async {
        let source = #"<svg xmlns="http://www.w3.org/2000/svg" width="96" height="64"><rect width="96" height="64" fill="red"/></svg>"#
        let image = await VectorPreview.render(source,size:48)
        XCTAssertEqual(image?.width,48)
        let invalid = await VectorPreview.render(source,size:0)
        XCTAssertNil(invalid)
        let remote = await VectorPreview.render(source.replacingOccurrences(of:"red",with:"URL(https://example.org/)"),size:32)
        XCTAssertNil(remote)
    }
}
