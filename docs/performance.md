# Richer 0.4.1 performance review

Compared the signed universal macOS Release at f156c30 with the optimized build on the same Mac. Fixtures use synthetic data. The checks cover local computation, rendering, payload construction and packaging. No production model calls or user files were needed.

## Where the work happens

1. The floating and standard windows share task state. InputViewModel and TaskSession assemble a plan from the selected skill, model, history and attachments. TaskRuntime handles routing, validation and the compatibility path for models without native tool calling.
2. AgentLoop advertises capabilities, discovers schemas on demand and adds tool exchanges to the next model request. ToolExecutor checks authorization and dispatches through adapters. Job polling stays outside the model loop. External CLIs own their own sessions and use AgentBridge to reach Richer plugins. Approval rules and manual previews stay separate from model payload formatting.
3. Provider adapters serialize the request and read streaming events. FunctionBuffer assembles fragmented tool calls. UI updates coalesce before the transcript renders through SwiftUI and AppKit. History and image persistence are separate from live text updates.

## CPU and repeated work

Median process CPU time in milliseconds across five runs. Each row measures the full batch. The cross-builds separate compiler effects from implementation changes.

| Batch | Baseline -O | Baseline -Osize | Optimized -O | Shipped -Osize |
| --- | ---: | ---: | ---: | ---: |
| 200 parses of an 80 × 10 bilingual Markdown table | 29.708 | 30.872 | 12.298 | 13.074 |
| 20,000 chat delta events with tool parsing | 131.418 | 134.912 | 83.115 | 82.833 |
| 500 Responses request assemblies, 32 small schemas and 12 exchanges | 53.815 | 57.671 | 10.502 | 12.828 |

The event fixture compares two JSON parses with one shared result. The wire fixture ends before JSON encoding and HTTP. A bounded, request-local representation retains small discovered schemas at up to 4 KiB each. Large schemas stay on the parse-on-use path. Responses and Chat reuse argument strings. Claude and Ollama still get objects. Context trimming removes one range.

The table parser handles LF directly and falls back for other line boundaries. Streaming text decodes the appended UTF-8 suffix. Window-level preferences replace per-message observers. The prefix equality check and layout at a new width still scale with content.

## Memory and payloads

Four synthetic 2 MiB buffers with PNG signatures exercised Responses Base64 and JSON serialization. These measure transport costs only. Median increase over the fixture high-water mark from getrusage across three fresh processes per build, in KiB.

| Stage | Baseline | Optimized |
| --- | ---: | ---: |
| Message construction | 22,048 | 13,824 |
| Through JSON serialization | 33,504 | 25,104 |

The encoder builds one image part at a time. Avoiding slash escapes reduced this fixture from 11,359,940 to 11,185,172 bytes. Image billing depends on the provider. Retaining the complete HTTP body and conversation images still has a cost.

## Model input

Local o200k_base counts using encode_ordinary. These exclude protocol framing, user messages, images, cached input pricing and generated output.

| Fragment | Baseline | Optimized |
| --- | ---: | ---: |
| Agent grounding including chart instructions | 218 | 180 |
| Four default service hints combined | 109 | 85 |
| Structured result with 28 date, region, value and count rows | 1,158 | 593 |

Compact sorted JSON preserves structured values. The human approval view keeps readable formatting. Discovery avoids echoing tool names already in the model request. Replayed schemas, exchanges and model round trips still dominate long tool chains. Shorter prompts need live quality evaluation before drawing conclusions about model decisions or total spend.

## Distribution

Whole-module -Osize reduced the main executable from 13,230,592 to 12,008,432 bytes. Allocated bundle size from du -sk fell from 14,328 to 13,112 KiB. Both executables keep arm64 and x86_64. Symbols remain in a separate dSYM. The app executable dominates size. OCR stays in an on-demand helper.

Removed obsolete event types, unused router and popup accessors, and stale localization entries. Retained exercised history and settings migrations, provider compatibility handling, and regression fixtures.

## Native window latency

Run [the native benchmark](development.md#native-benchmarks) with `--transcript`. It uses 180 turns including 12 large tables, then checks viewport visibility during streaming. Each phase includes 60 events paced with a 16 ms yield. P95 here includes pacing and scheduling. Median of three completed runs per build in alternating groups.

| Phase | CPU ms before → after | Paced P95 ms before → after | Footprint KiB before → after |
| --- | ---: | ---: | ---: |
| Resize | 1,122 → 1,056 | 47.13 → 33.40 | 58,144 → 57,616 |
| Scroll both ways | 271 → 268 | 20.55 → 18.50 | 71,264 → 70,576 |
| Continuous long scroll | 506 → 519 | 20.98 → 21.49 | 76,512 → 75,728 |

One additional baseline attempt lost the bottom anchor after resizing and was repeated. All three optimized runs passed. This sample cannot establish that intermittent anchor loss is fixed. The settled synthetic window footprint was effectively unchanged at 99,617 → 99,553 KiB. Continuous scrolling was slightly slower in this sample and its tail latency varied. Prioritize profiling visible-row layout and TextKit invalidations before adding more caches. Wider caches can pin old answers and images.

## Regression and follow-up

174 offline checks passed across the main suite, writing skills, subscription transport, settings navigation and speech. The local suites exercise plugin approvals and isolation, streaming errors, context retention, history, IME and window lifecycles. Keep approval boundaries, full provider compatibility and cancellation tests in future comparisons.

Measure provider first-token time separately from UI presentation. For larger conversations, profile memory retained by decoded images versus layout objects and measure repeat requests with per-provider usage telemetry before increasing cache lifetimes. For energy comparisons, repeat sustained workloads under Instruments with fixed display and power settings.

After installation the signed app ran as one process. Physical footprint was 21.9 MiB at the first launch sample and 19.7 MiB settled, close to the 19.4 MiB baseline. A ten-second top sample reported 0.0% CPU and zero idle wakeups. The checked browser, desktop and search helpers were absent. This brief sample does not measure battery consumption. The history database passed SQLite quick_check.
