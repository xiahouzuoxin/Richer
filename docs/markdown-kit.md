# RicherMarkdown

RicherMarkdown is a macOS 14+ SwiftUI library. The root Swift package exports the same sources the app builds from Richer/MarkdownKit. It uses [SwiftMath 1.8.1](https://github.com/mgriebling/SwiftMath/tree/1.8.1) for native equation layout. Use a current Swift 6 toolchain with the macOS SDK. Run `swift test` from the repository root to test it without the app, signing, history, model access or credentials.

Add the repository as a local Swift package in Xcode and link the RicherMarkdown product. Another app can also copy Package.swift, Richer/MarkdownKit and MarkdownKitTests into an empty repository with the same directory structure.

```swift
import SwiftUI
import RicherMarkdown

struct MessageBody: View {
    let text: String
    let receiving: Bool
    let sourceMode: Bool

    var body: some View {
        RicherMarkdown(text, size: 16, streaming: receiving, showSource: sourceMode)
    }
}
```

Pass the complete text so far. Keep the view's identity stable while receiving a message. Change identity between different messages. Set streaming to false on completion or cancellation. Keep the original response as the canonical source for export and history.

## Streaming behavior

The [AI SDK streaming Markdown example](https://ai-sdk.dev/cookbook/next/markdown-chatbot-with-memoization) illustrates handling partial syntax and memoizing completed blocks. [Microsoft SwiftStreamingMarkdown](https://github.com/microsoft/SwiftStreamingMarkdown/blob/main/README.md) also accepts successive full snapshots. Its [manifest](https://github.com/microsoft/SwiftStreamingMarkdown/blob/main/Package.swift) targets macOS 14 and includes dependencies for syntax highlighting and math. The host already has native table selection, incremental text storage and chart controls. Keeping a local package preserves those integrations without a second parsing or styling stack. The regression workload below compares two versions of RicherMarkdown.

Richer uses Swift state per active message. It verifies the previous UTF-8 prefix, scans new line boundaries, and seals paragraphs on blank lines and fenced blocks on a complete closing line. A rewrite resets the cursor. Completed siblings are equatable SwiftUI views. Active tables reuse complete rows. Active code uses an incremental monospaced NSTextView. Diagram syntax waits for closure. Final rendering reconciles the complete document, so lists or cross-block references can change at completion. The prefix comparison still reads earlier bytes. No polling or extra inference is required.

## Scope

- Ordinary paragraphs use Foundation Markdown and SwiftUI Text. Multi-line fenced code retains source and supports copying. Highlighting chooses comment syntax by fence language. It uses a small lexical palette. Highlighting is bounded to 32,000 bytes and 1,500 styled runs per fence.
- Prose and table cells accept inline math in `\(x^2\)` or `$x^2$`. Use `\[...\]`, double dollars or a math fence for display equations. SwiftMath typesets boxed equations, integrals, stacked fractions, radicals and matrices. Each expression is limited to 2,048 bytes, 32 nested groups and 160 commands. On a layout error the original source remains visible. No WebView or TeX installation is needed.
- SwiftMath uses Latin Modern Math on demand. The Richer Xcode build removes unused fonts from the copied resource bundle before signing. Standalone SwiftPM consumers get the full upstream resource bundle. A memory-sensitive cache holds up to 64 equation layouts with an 8 KiB source budget.
- The SwiftUI Canvas renderer supports a small acyclic Mermaid flowchart subset with rectangular, rounded and decision nodes, short labels and adjacent levels. Unsupported diagrams including sequence diagrams remain code. No Mermaid scripts are executed.
- SVG fences pass through the native vector validator. External resources and script elements are rejected. Richer also has app-specific chart, image, download, Quick Look and save controls outside this module.
- Streaming structure is bounded to 96 committed blocks and 256,000 bytes. Oversize input falls back to text. Source mode always exposes the input directly.
- TextKit handles dense tables. A small wrapping SwiftUI grid remains available for prose, links and styles outside the dense path. The document cache belongs to the host transcript. It is never shared across conversations.

## Transcript reuse

The transcript owns a bounded reuse pool. Short completed paragraphs can be laid out once. Code fences, math and long text still go through deferred formatting. The live tail bypasses the transcript cache. A size change invalidates typography and preserves reusable structural parsing. The host purges the pool when leaving the view or receiving memory pressure.

| Cached value | Entry ceiling | Aggregate limit |
| --- | ---: | --- |
| Formatted runs | 64 | 32 KiB of source |
| Table block sequences | 12 | 96 KiB of source and 1,600 cells |
| TextKit sheet descriptions | 20 | 24,000 UTF-16 units |

These limits bound input complexity. They do not measure heap bytes. Only one detached text view is retained. Drawing layers are discarded. Tables with at least eight data cells can share a single selectable TextKit document when their content fits. Rich text, links and long cells can still use the wrapping grid.

## Reproducing a local comparison

Build an arm64 Release in Xcode. From the repository root, explicitly supply the products directory and a local SwiftData history store.

```sh
tools/tests/run-renderer-bench.sh build/Build/Products/Release "$HOME/Library/Application Support/default.store"
```

Use only on a trusted Mac. The sampling script reads the store in read-only mode and pipes message bodies to an offscreen process with network disabled. Do not log the sampler's stdout. The runner logs numeric metrics only. It substitutes placeholders for external media and SVG, tests one rendering of each selected response, sends 80 incremental updates, then rotates four fixed-height hosts through 180 positions. Run the same store on both revisions, with no concurrent builds. Compare medians over three or more interleaved runs.

Phase metrics follow this order: elapsed ms, CPU ms, process energy estimate in mJ, package idle wakeups, peak sampled MiB, ending MiB, sample count, P95 work ms, steps above 16.67 ms and max work ms. Cadence reports P95 time between step starts and count over 25 ms. Closed reports footprint one second after teardown. These offscreen measurements exclude display composition. Use run-native-bench.sh with --hidden --distinct --transcript for the actual 180-turn chat and --prepare-only for panel readiness.
