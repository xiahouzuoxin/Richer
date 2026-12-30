# Native answer rendering options

This is the original selection note. See [RicherMarkdown](markdown-kit.md) for the implemented scope and remaining limitations.

Keep ordinary replies on SwiftUI Text with AttributedString. Long streaming segments switch to an AppKit NSTextView with incremental text storage. Richer currently uses NSTextView with TextKit layout for dense numeric tables and a SwiftUI grid for wrapped cells. SVG goes through XML validation and AppKit rasterization. No new rendering runtime ships in this performance pass.

| Content | First prototype | Tradeoffs to verify |
| --- | --- | --- |
| Code | [SwiftTreeSitter](https://github.com/tree-sitter/swift-tree-sitter) | Incremental parsing with per-language grammars and highlight queries. Compile only selected languages. Compare language coverage and package growth against [Highlightr](https://github.com/raspu/Highlightr), which uses JavaScriptCore. |
| Math | [SwiftMath](https://github.com/mgriebling/SwiftMath) | Native LaTeX typesetting. Measure font resources and verify licensing, macros, inline baselines and Chinese text. |
| Mermaid | [MermaidKit](https://2389-research.github.io/MermaidKit/) | Trial native flowcharts and sequence diagrams against actual model output. Check compiler and minimum OS compatibility, graph complexity limits and label sanitization before integration. |
| SVG | Existing VectorPreview, with [SwiftDraw](https://github.com/swhitty/SwiftDraw) as a comparison | Validate first. Compare text, viewBox, path and clipping fidelity with the same resource limits. Keep external references, scripting and network access disabled. |

Parse completed fenced blocks once. Maintain the unfinished tail separately and defer diagram layout until the block closes. Keep raw source available at every stage. Schedule work only for visible blocks, cancel it on reuse, and bound cached cost by decoded size. Keep the source selectable on failure. Renderers are presentation code and need no agent tools, permissions or model tokens. Test package delta, p95 first input and frame latency, memory after repeated scrolls, light and dark appearance, accessibility, copying, and unsupported syntax before selecting dependencies.

## Integration gate

The local compiler is Apple Swift 6.3.1 and Richer targets macOS 14. At review time the main-branch package manifests for [SwiftTreeSitter](https://raw.githubusercontent.com/tree-sitter/swift-tree-sitter/main/Package.swift), [SwiftMath](https://raw.githubusercontent.com/mgriebling/SwiftMath/main/Package.swift), [MermaidKit](https://raw.githubusercontent.com/2389-research/MermaidKit/main/Package.swift) and [SwiftDraw](https://raw.githubusercontent.com/swhitty/SwiftDraw/main/Package.swift) declared tools and macOS minimums within those limits. This is a manifest check. Pin and build a release tag before relying on compatibility. No third-party rendering engine was installed or benchmarked in this pass.

Start with a fenced-block parser shared by streaming and history. Preserve source byte ranges, including nested backticks, dollar amounts, CJK text and incomplete delimiters. Keep partial diagrams as a small progress indicator with source available. Apply only the most recent revision after a canceled render. Benchmark a representative mix of plain prose, long code, nested fractions, flowcharts and malformed SVG. Reject any engine that fetches external content, interprets executable directives, blocks the UI during a large layout, or breaks the existing source toggle.
