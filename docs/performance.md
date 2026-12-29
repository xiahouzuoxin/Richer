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

## Follow-up against 3116cb2

The next pass used the previous optimized build as its baseline. Both versions were compiled with whole-module -Osize. See [native benchmarks](development.md#native-benchmarks) for the commands. Tests ran offline on Apple Silicon.

| Isolated workload | Previous | Current | Reduction |
| --- | ---: | ---: | ---: |
| Preview a 16 MiB tab-separated ASCII log, CPU | 196.39 ms | 13.39 ms | 93.2% |
| Same preview, additional peak RSS | 17,840 KiB | 736 KiB | 95.9% |
| Parse 400 table rows in 1,600 streaming updates, CPU | 179.23 ms | 1.92 ms | 98.9% |
| Five previews, process energy | 3,441 mJ | 203 mJ | 94.1% |
| Twenty table streams, process energy | 11,137 mJ | 119 mJ | 98.9% |

CPU and incremental RSS are medians of three fresh native benchmark processes per version. The log is in memory before measurement. The preview reads ten pages of 4,000 characters each. The parser scans all bytes and only decodes selected pages for printable ASCII with tabs and LF. Other encodings, CRLF and form feeds retain the general decoder. The memory reduction concerns the additional decoding peak. The original file buffer is still present.

The streaming fixture checks the visible row count after each chunk. One live answer can reuse its completed table rows after a byte-exact prefix check. Edits and ambiguous boundaries fall back to full parsing. The final answer is always parsed normally. Elapsed UI rendering, layout and network time are outside this parser measurement. Separate tests compare the full and incremental results across rewrites, multiple tables, escapes and Unicode.

Energy figures are median batch deltas across three alternating runs per build, measured in a standalone process with the same parser sources and fixtures. macOS reports process energy through RUSAGE_INFO_V6 ri_energy_nj. Batching avoids zero readings on short operations. The numbers exclude window rendering, other processes and display power. They cannot predict whole-device battery life.

The sidebar now accepts Return during the 180 ms search debounce, checks cancellation before database work and hides stale results. A pending search no longer displays a false empty result. Agent pipe reads detach small remaining frames from large completed buffers. No plugin permissions changed.

### Local installation

The universal bundle measured 13,144 KiB versus 13,112 KiB previously. The arm64-only bundle measured 6,856 KiB, a 47.7% reduction relative to the previous installation. The savings come primarily from selecting one architecture. The universal build keeps Intel support. Use separate derived data directories for these builds and verify both Richer and RicherOCR before installing.

```sh
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Release \
  -derivedDataPath build-arm64 ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build
```

### Interaction and regression checks

176 offline checks passed. Settings navigation initially missed a field under concurrent load and passed on a separate run without changing its assertions. A native window test ran 100 wake, first-key, streaming-input and cancellation cycles alongside synthetic OCR and PDF work. It also exercised 50 close cycles, hidden draft restoration, keyboard focus and cancellation. Both builds retained zero closed view models after settling.

| Interaction P95 in ms | Previous | Current, first run | Current, no concurrent builds |
| --- | ---: | ---: | ---: |
| Warm wake | 8.22 | 59.84 | 8.68 |
| First key | 5.37 | 10.00 | 4.77 |
| Typing during generation | 4.38 | 4.90 | 4.37 |
| Explicit stop | 13.56 | 15.22 | 13.52 |

The first run overlapped other work. Its worst wake took 285 ms. The repeat peaked at 11 ms. This does not isolate a cause or establish a large improvement in overall interaction latency. Quiet-run median wake was 5.13 ms. Draft restoration took 50.86 ms versus 55.33 ms previously.

Across three completed transcript runs per version, median paced P95 changed from 47.55 to 39.36 ms for resizing, 19.46 to 18.15 ms for bidirectional scrolling and 20.71 to 20.05 ms for continuous scrolling. All viewport checks passed. Median settled footprint increased from 99,745 to 101,345 KiB. The installed arm64 app measured 20.1 MiB settled compared with 19.7 MiB previously. The ten-second sample reported 0.0% CPU and no idle wakeups. Whole-app memory remains an open optimization area.

## Performance pass against df41498

The baseline checkpoint has the same source tree as 677be94. The native benchmark used arm64, whole-module optimization and -Osize on both sides. Test data was synthetic. No paid provider or private conversation was needed.

### P0 — Working set and request construction

Hidden presentations can retire independently of a running task. A pending permission sheet, active recording, unsaved draft or running job retains its required state. Memory pressure can park saved sessions by ID. The transcript lays out the two latest completed turns eagerly and loads earlier turns lazily. Streaming updates compare exact UTF-8 prefixes and reuse TextKit attributes.

The pipeline reference replays the prior algorithms in the same benchmark executable. Both image bodies have the same byte count. Regression fixtures separately verify parsed JSON equality across four provider formats, including nonzero slice offsets and Base64 chunk boundaries. The catalog fixture uses six services. The repeated-result fixture represents a favorable case with eight identical 8 KiB replies. All call IDs and arguments survive. Only consecutive successful byte matches within one function qualify. Distinct output and errors remain separate. Byte counts exclude protocol framing and cannot establish a reduction in billed tokens.

| Pipeline workload | Reference | Final |
| --- | ---: | ---: |
| Four 2 MiB images, CPU ms | 23.019 | 4.773 |
| Additional peak RSS during encoding, KiB | 25,280 | 11,392 |
| Encoded request bytes | 11,185,136 | 11,185,136 |
| Discovery JSON bytes | 1,483 | 755 |
| Repeated exchange JSON bytes | 66,619 | 9,513 |
| Ten pages from 1,000 sessions, CPU ms | 85.340 | 20.418 |
| Ten pages from 10,000 sessions, CPU ms | 104.273 | 45.011 |

### P1 — Bounded I/O, storage and energy

Image decoding is serialized away from the UI. Canceled thumbnail work exits before decoding. MCP, OAuth, image and plugin downloads share a redirect-blocking transport with byte limits even for responses without a declared size. Incremental sidebar pages overlap by one ID and fall back to a fresh prefix on boundary changes. The in-memory fixture compares the final 300 IDs with a single fetch.

Three alternating runs per build, medians per batch. Process energy uses ri_energy_nj. Background system work and device power management affect readings.

| Batch | Baseline | Final |
| --- | ---: | ---: |
| Five 16 MiB TSV previews, CPU ms | 59.008 | 4.565 |
| Same previews, process mJ | 171.703 | 20.071 |
| Twenty streamed tables, CPU ms | 33.658 | 33.733 |
| Same tables, process mJ | 114.396 | 106.055 |

The first vectorized approach regressed to 133 ms and was discarded. The final path checks printable ASCII, tab and LF in parallel. Tests cover all 256 byte values across two vectors and a trailing byte. CRLF, non-ASCII and unsupported controls continue through the general decoder. Table CPU time was essentially unchanged.

### P2 — Presentation and distribution

Standard windows skip floating panel height updates. The Release bundle uses binary localized strings. All 700 Chinese entries matched the installed version. The asset catalog space setting increased allocated storage and was dropped. The signed arm64 app went from 6,844 to 6,796 KiB on disk. The main executable grew from 5,668,480 to 5,702,112 bytes. No architecture or feature was removed from the arm64 comparison.

One sequential run per version with no concurrent build. The transcript has 180 turns and twelve large tables. Each paced interval includes a 16 ms yield. Both versions passed the viewport checks during resize, scrolling and streamed output.

| Phase | CPU ms, before → after | Paced P95 ms, before → after | Footprint KiB, before → after |
| --- | ---: | ---: | ---: |
| Resize | 1,065 → 1,007 | 33.69 → 32.93 | 57,712 → 51,024 |
| Bidirectional scroll | 280 → 324 | 19.20 → 18.22 | 70,512 → 66,480 |
| Continuous scroll | 509 → 517 | 21.50 → 22.00 | 79,296 → 67,312 |

The shorter eager tail trades some scrolling CPU for lower peak working set during the measured phases. Settled footprint after the transcript moved from 99,681 to 98,289 KiB. Further work should profile row rematerialization. One run cannot establish the frequency of intermittent blank views.

The first key window appeared in 197.70 → 159.13 ms. Across 100 interactions the warm wake P95 was 7.27 → 7.93 ms, first key 4.54 → 4.24 ms, typing 4.31 → 4.23 ms and stop 13.75 → 13.20 ms. Agent switching P95 went from 9.96 to 10.42 ms. After 50 close cycles both builds retained zero closed view models. Settled footprint was 35,840 → 35,120 KiB, draft restoration 52.73 → 46.56 ms and idle after OCR 34,864 → 34,720 KiB. The test covered 100 Vision and PDF samples.

194 checks reported PASS across the offline loopback and local-state suites, writing, subscription transport, settings and speech. No live provider or billing benchmark was performed.

After a normal restart the signed 0.4.1 build 15 had one arm64 process. Its physical footprint settled at 19.4 MiB, matching the earlier installed baseline. The ten-second sample recorded 0.0% CPU and zero idle wakeups. No plugin helper was running. This sample and the batch energy figures do not measure whole-machine battery life.

## Scroll and memory follow-up against 0f04460

A two-turn eager tail deferred too much work to the first direction reversal. Keep up to eight recent turns ready, stop extending the tail when its byte budget runs out or an older message has a large answer or image, and leave earlier turns lazy. The initial scroll anchor and explicit jump button replace continuous tracking of a target ID on macOS 15 and later. The prior geometry fallback remains on macOS 14.

Dense tables now use a horizontal AppKit scroll view with one selectable TextKit document. Inline bold substrings share the same layout with regular text. Wider prose, links and unsupported styles still use the wrapping grid. A standalone sheet uses its native backing layer for the rounded border. A table with more rows keeps a single border around both sheet and expansion control. An experiment that tore down distant sheets and re-created them on demand increased scrolling CPU and was discarded. Reusing the entire editor host also failed to improve switching consistently.

### Local history

The explicitly requested test read four samples from a 55-entry store. The samples had 3, 9, 2 and 2 turns, covering the largest stored transcript, the most turns, SVG text and an image. All decoding took place locally. The isolated harness used a new window, read-only SQLite access, in-memory navigation and no model calls. Each cycle scrolled the largest transcript 3,000 points up and back in 60 wheel events, then switched to the remaining three samples. CPU measurements exclude loading the initial fixture. Results below are medians over three cycles unless otherwise stated.

| Metric | Before | After |
| --- | ---: | ---: |
| Round-trip CPU ms | 197 | 157 |
| CPU ms for three switches | 374 | 355 |
| Footprint after first scroll, KiB | 134,289 | 119,937 |
| Footprint after third scroll, KiB | 148,449 | 148,065 |
| Footprint after final switches, KiB | 93,505 | 84,241 |
| Six seconds after closing, KiB | 81,345 | 75,137 |

The third scroll showed little memory improvement. A separate vmmap sample four seconds after close measured 75.9 MiB of physical footprint, including 144 KiB of Core Animation and 640 KiB of IOSurface dirty memory. The default heap had 21.6 MiB allocated and 30.4 MiB reported as fragmentation. Allocator fragmentation and framework state remain significant. A settled post-close process cannot be expected to match a fresh launch from these measurements.

### Matched stress runs

Three alternating runs per build without concurrent compilation. Each synthetic session has 180 turns and twelve 80-row tables. Entries are medians across runs. Paced intervals include a 16 ms yield. Each phase reports its ending footprint, not the maximum over the run.

| Phase | Process CPU ms, before → after | Paced P95 ms, before → after | Footprint KiB, before → after |
| --- | ---: | ---: | ---: |
| Resize | 1,011 → 1,057 | 33.41 → 33.21 | 51,153 → 57,825 |
| Bidirectional scroll | 334 → 268 | 19.10 → 18.24 | 66,288 → 70,369 |
| Continuous scroll | 520 → 499 | 21.26 → 22.12 | 67,264 → 75,024 |

Bidirectional CPU was 370, 334, 328 ms before and 261, 277, 268 ms after. The longer ready tail trades transient layout memory and 4.5% more resize CPU for lower scroll CPU. Continuous P95 worsened by 0.86 ms. Median footprint after switching to the streaming fixture and settling dropped from 98,897 to 90,049 KiB. All six runs passed bottom-anchor and nonblank viewport checks. The offline suite reported 195 passing checks, including mixed bold spans, fallback formatting and narrow-window table selection.

The installed Apple Silicon Release settled at 19.5 MiB after a normal restart. The ten-second idle sample showed 0.0% CPU and zero idle wakeups. Signature verification, single-process verification and SQLite quick_check succeeded.

## Allocator and layout pass against 767b43f

### Separating live allocations from dirty pages

A controlled experiment used one unmodified benchmark executable on macOS 26.4.1 arm64. Only its process launch environment differed. Each run reopened four locally authorized transcripts in memory, scrolled the largest and cycled across the others three times. No network calls, writes to history or conversation snapshots were required.

| Same executable, separate processes | Default | Space-efficient allocation |
| --- | ---: | ---: |
| Physical footprint, vmmap after closing | 78.5 MiB | 35.6 MiB |
| Peak physical footprint | 172.9 MiB | 136.9 MiB |
| Default heap live allocations | 21.1 MiB | 20.9 MiB |
| Default heap dirty pages | 53.3 MiB | 20.4 MiB |
| Default heap reported fragmentation | 32.3 MiB | 0 KiB |
| Core Animation after closing | 128 KiB | 128 KiB |

The zero is vmmap's reported dirty fragmentation for a single sample. It does not imply a perfectly packed heap. Live allocations changed little. More of the allocator's resident pages became reclaimable. A separate heap sample identified Swift metadata, glyph advance caches and Objective-C method caches among remaining allocations. The app leaves those shared framework structures intact.

The app requests the space-efficient policy before launch via [Launch Services](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html) and clears the variable at startup to avoid passing it to external agents. [Apple libmalloc](https://github.com/apple-oss-distributions/libmalloc/blob/main/src/malloc.c) reads MallocSpaceEfficient during initialization. This is implementation-dependent and may have a different effect or no effect on other OS builds. The app continues to work with the default allocator. No private framework calls, allocator replacement, process restart on close or background polling are involved. A separately signed benchmark bundle opened through Launch Services settled at 36,497 KiB after closing.

### Matched measurements

Three runs per policy on the same Mac used the same optimized harness binary. The run order was default first, space-efficient first, default first. CPU time covers 60 events per phase. Paced p95 includes the 16 ms yield and is not frame rendering time. Memory is physical footprint sampled at the end of the phase. The 180-turn fixture includes 12 large tables.

| Median | Default CPU ms | New CPU ms | Default p95 ms | New p95 ms | Default MiB | New MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Resize | 1059 | 1071 | 34.44 | 33.77 | 56.7 | 50.1 |
| Scroll and reverse | 264 | 282 | 18.36 | 20.92 | 69.0 | 55.6 |
| Continuous scroll | 501 | 506 | 22.29 | 22.88 | 70.2 | 58.0 |
| Settled after streaming | | | | | 89.0 | 47.8 |

The tradeoff includes higher CPU for direction changes and a slightly higher resize CPU median. No consistent resize CPU win was established. The production layout stays unchanged. A separate hosting graph and viewport-dependent action buttons increased scrolling work. Reducing the prelaid tail to five items slowed direction changes. Grouped lazy layout lost the bottom anchor. None shipped.

With four real sessions (3, 9, 2 and 2 turns), each of three passes scrolled 3,000 points out and back, then switched through the other sessions. Final scroll footprint fell from 138.4 to 105.3 MiB. Six seconds after closing, footprint fell from 78.3 to 37.4 MiB. Reopening through the test coordinator and laying out the complex transcript took 507 and 512 ms respectively. Each process used its own in-memory store. The reopen timer includes switching to the standard window. It does not measure the global hotkey.

A separate history replay ran the new policy first and the default policy second. After reopening, three 60-event width sweeps included a 300 ms settling period each. Default CPU times were 580/595/578 ms and space-efficient times were 582/597/582 ms. Final footprints were 120.4 and 83.0 MiB. Before reopening, closed footprints were 75.1 and 36.3 MiB. Reopen times were 506 and 515 ms. These are small samples from one machine.

All 196 regression checks passed, including marked text and focus on resize. The installed signed arm64 Release started as a single process at 14.7 MiB and settled at 14.3 MiB with 0.0% CPU and zero idle wakeups in a ten-second sample. The live database passed SQLite quick_check. Cold launch measures the actual app, while history replay uses the benchmark process. Their footprints cannot be subtracted to measure leaks.

## Transcript layout and AppKit reuse against 8a5c68d

The retained design keeps the system scroll view and lazy message stack. Six recent short turns can remain eager within the existing byte budget. Each transcript can recycle one detached AppKit table document with no selection or first responder, three small table layouts, and up to 24 formatted paragraphs totaling at most 32 KiB of source. These limits bound the inputs, not the physical cost of attributed strings. Single-line completed paragraphs up to 1,280 UTF-8 bytes use one formatting pass. Longer or multiline cache misses still use the asynchronous renderer. The live reply bypasses the cache.

A custom AppKit canvas with per-message hosting views was rejected. Its first prototype took 2,156 ms of CPU during continuous scrolling. Grouping, retaining adjacent content and custom AppKit prose cells improved it, but reversing direction was still slower. A second framework would also need to preserve native text selection, IME, accessibility, live updates and table interaction. The retained implementation shares the existing components and avoids a second event or rendering loop.

### Preliminary measurements with a locked display

The Mac was locked during these optimized harness runs. Results below do not establish interactive foreground performance. Both binaries exercised the same read-only history and the same 180-turn fixture with --distinct, which changes all answers and tables. The initial synthetic viewport mounted one text view out of twelve tables. The visibility and bottom anchor assertions passed. Each synthetic median includes the initial smoke test and two alternating-order runs. CPU is total process time over 60 events. Paced p95 includes a 16 ms yield. Memory is the end-of-phase physical footprint, not the peak.

| Distinct synthetic workload | CPU ms before → after | Paced p95 ms before → after | MiB before → after |
| --- | ---: | ---: | ---: |
| Resize | 975 → 970 | 32.58 → 32.77 | 43.3 → 50.4 |
| Scroll and reverse | 223 → 208 | 18.36 → 18.26 | 58.3 → 57.1 |
| Continuous scroll | 376 → 309 | 18.70 → 18.19 | 53.9 → 52.4 |

Resize samples ranged from 43.3 to 52.3 MiB before and 41.3 to 50.8 MiB after. The higher median needs verification on an unlocked display. Settled footprint was 47.3 → 46.4 MiB. Short idle CPU samples were 0.073% → 0.086%. No direct energy measurement was made.

One run per build replayed four real sessions. The largest transcript had three turns, the longest by count had nine. The test switches across all four and separately scrolls and resizes both of those sessions.

| Local history | Before | After |
| --- | ---: | ---: |
| Largest content, round-trip CPU median of three passes | 137 ms | 140 ms |
| Three switches, CPU median of three passes | 326 ms | 307 ms |
| Largest content, resize CPU median of three passes | 562 ms | 561 ms |
| Most turns, round-trip CPU | 144 ms | 112 ms |
| Most turns, resize CPU | 559 ms | 561 ms |
| Footprint after third scroll | 138.9 MiB | 124.3 MiB |
| Footprint six seconds after close | 78.0 MiB | 77.8 MiB |
| Reopen through first layout | 510 ms | 516 ms |

The resize CPU difference is too small to claim an improvement. Closed footprints in this run are higher than in the earlier allocator pass for both binaries. The cause has not been isolated. Two attempts at foreground window regression stopped at the Settings key-window assertion with the console locked. Rerun the original focus check before installing.

The final candidate passed 156 checks in the independently runnable suites (97 agent and input, 49 local state and plugins, 3 writing, 2 provider, 3 Settings navigation, 2 speech). These runs do not replace the full foreground scenario. Both arm64 binaries and the signed Release bundle verified. The candidate occupied 6,812 KiB on disk compared with 6,796 KiB for the installed version.

## Foreground resize follow-up on Apple Silicon

A same-window diagnostic toggled AppKit frame autosaving, keeping the transcript and sidebar in place. Five 60-event sweeps including settling took 1,076 and 1,053 ms of CPU with autosave, 417 and 408 ms without it, and 1,064 ms after re-enabling it. This isolated the main cost of scripted window resizing in this app. Native mouse drags may have different event timing.

The workspace still reads and writes the AppKit RicherWorkspace record. It saves changed geometry on drag completion, loss of focus, before entering full screen and on release (including switching modes and normal termination). Intermediate frames and full-screen transitions are excluded. The last eight short messages can stay ready within the existing byte budget. At the end of a live resize the existing off-main allocator cleanup is coalesced and runs once after the transcript reflows. No polling or raster snapshots are used.

Both the installed baseline (8a5c68d) and final revision used the updated optimized harness, the same machine and --transcript --distinct. The three-run medians below were taken with the screen unlocked, without concurrent builds. An intermediate candidate was tested between the baseline and final series. The test includes 180 turns, twelve 80-row tables and 60 events per phase. The settled resize row includes final frame persistence and a 300 ms settling interval. Paced intervals include a 16 ms yield. Memory is physical footprint at phase end.

| Phase | CPU ms before → after | Paced p95 ms before → after | MiB before → after |
| --- | ---: | ---: | ---: |
| Resize | 1059 → 413 | 32.93 → 22.80 | 43.6 → 43.8 |
| Resize including settling | 1082 → 443 | | 48.1 → 48.5 |
| Scroll and reverse | 254 → 230 | 17.27 → 17.27 | 55.2 → 55.6 |
| Continuous scroll | 497 → 412 | 21.29 → 20.00 | 56.5 → 55.3 |

Settled resize footprint was 51.0 MiB in the intermediate candidate. The final median remains 351 KiB above the installed baseline. After streaming, median footprint was 47.7 → 47.3 MiB. The benchmark process sampled 0.054% → 0.074% idle CPU over short windows. CPU and wakeups are indirect indicators and do not measure battery draw.

The two builds each ran three foreground replays of four real sessions, alternating the build order. Each process exercised the largest decoded transcript three times and the session with most turns once. The figures pool the nine or three measurements per build respectively.

| Read-only local history | Before | After |
| --- | ---: | ---: |
| Largest transcript, resize CPU | 585 ms | 403 ms |
| Largest transcript, round trip CPU | 178 ms | 167 ms |
| Largest transcript, post-resize footprint | 83.1 MiB | 84.2 MiB |
| Most turns, resize CPU | 625 ms | 400 ms |
| Most turns, round trip CPU | 170 ms | 132 ms |
| Most turns, post-resize footprint | 39.9 MiB | 40.3 MiB |
| CPU for three session changes | 348 ms | 352 ms |
| Six seconds after close | 36.3 MiB | 36.2 MiB |
| Reopen through first synchronous display | 561 ms | 554 ms |

Resize CPU improved consistently. There is still a small memory difference after resizing. Reopen times ranged from 355 to 563 ms before and 530 to 598 ms after. These samples cannot establish a change in reopen or switching performance.

All 198 checks passed on the unlocked Mac, including Settings focus, IME composition, simulated fullscreen transition protection and restoration of the final frame across window modes. The signed Apple Silicon Release was installed and restarted normally. Its single process settled at 14.3 MiB. A ten-second idle sample reported 0.0% CPU and zero idle wakeups. The installed executable matched the build, SQLite quick_check succeeded and both binaries verified as arm64.

## Floating panel readiness and sidebar focus

The first input is a release priority. Run `bash tools/tests/run-native-bench.sh <Release-products-directory> --prepare-only` on an idle Mac. This runs a prohibited-activation AppKit process with synthetic data. Each sample lays out a hidden panel, assigns its editor as first responder and checks that the first character reaches the model. The runner checks the warm and first-character P95 independently against an 8 ms budget. Repeat on an idle machine before investigating a budget miss.

This covers application work inside the controller. The initial sample includes view model creation after store setup. It excludes process startup, the shortcut callback, selection capture, history discovery, actual key-window handoff and compositing. The existing foreground benchmark covers visible presentation when the desktop can be used. No Raycast comparison was measured.

Baseline 932c3e6 and candidate, arm64 -Osize, same harness and allocator. Medians of five interleaved runs per version. Each run includes 100 warm preparations, 10 rebuilds and 111 first characters.

| Hidden panel | Before | After |
| --- | ---: | ---: |
| Initial preparation, ms | 148.24 | 117.66 |
| Warm P50, ms | 4.22 | 4.23 |
| Warm P95, ms | 4.75 | 4.78 |
| First character P95, ms | 3.23 | 3.20 |
| Rebuild P50, ms | 26.42 | 35.44 |
| Released footprint, KiB | 15840 | 15824 |

Six more alternating runs per build with only panel work gave initial times of 126.57 and 111.56 ms, warm P95 of 4.99 and 4.88 ms, and rebuild P50 of 32.77 and 31.83 ms. Median batch maxima for rebuild rose from 37.68 to 42.92 ms. Two candidate batches peaked at 206 and 221 ms. Rebuild tail latency needs further profiling. All 1,221 first characters per version arrived. No persistent prewarmed window was added.

Twenty additional alternating runs per build isolated short workload variance. Process energy comes from ri_energy_nj. System power and battery life were not measured.

| Median per batch | Before | After |
| --- | ---: | ---: |
| 20 streamed tables, CPU ms | 38.67 | 28.56 |
| Streamed tables, mJ | 134.85 | 100.91 |
| Streamed tables, incremental peak KiB | 544 | 656 |
| Five document excerpts, CPU ms | 4.62 | 4.55 |
| Document excerpts, mJ | 27.46 | 27.49 |
| Document excerpts, incremental peak KiB | 688 | 720 |

In the five mixed runs, ten pages of 1,000 and 10,000 synthetic chats took 23.79 to 25.00 and 57.49 to 50.81 ms CPU respectively. The catalog went from 755 to 741 bytes and eight identical tool results from 9,513 to 9,415 bytes. These are payload bytes. No provider usage or billing was sampled. Permission checks still run for each invocation.

The headless suite passed 169 checks, including exact session identity, rapid selection and native arrow-key navigation. The sidebar test programmatically selects a row and sends keys to the actual responder. Visible lifecycle, menu and full-screen IME checks were excluded to avoid taking focus. The signed Apple Silicon app remained 6,728 KiB on disk. After background restart the single app process measured 11.7 MiB with 0.0% CPU and zero idle wakeups in a ten-second sample.

## Global shortcut latency and window retirement

Compared 05d3ae3 with signed arm64 measurement builds on the same Mac. The measurement app posted Option-A through the system event queue, used the registered global shortcut, waited until the visible key panel's first responder was the Richer editor and inserted one synthetic character through AppKit. The end time includes verification in the input model. Nothing was submitted. This excludes physical keyboard travel, display scan-out and IME conversion. The blank reference window was a native test window inside the measurement app. No Raycast measurement was made.

Each complete sequence had nine invocations per target. The first and the post-retirement samples are single observations. Warm medians use the other seven. Incomplete runs stopped on focus loss. The final build removes measurement instrumentation and adds checks before the clipboard fallback and before selection delivery.

| Option-A through accepted input, ms | Before | After |
| --- | ---: | ---: |
| Empty desktop, first | 1395 | 182 |
| Empty desktop, warm median | 1205 | 33 |
| Empty desktop, after retirement | 1312 | 127 |
| Blank window, warm median | 47 | 52 |
| Blank window, after retirement | 313 | 97 |

The old file-selection path waited for modifiers and pasteboard retries before opening. Ordinary Ask now opens immediately across sources. Direct plugins still wait for verified input. On the blank window, 175 ms of the old 313 ms preceded shortcut delivery. The replacement sample spent 14 ms there. That difference cannot be attributed to panel construction.

A separate hidden stress probe recorded elapsed and main-thread CPU time around hosting, panel construction, attachment and layout. In an exploratory 200-rebuild baseline under load, two slow rebuilds took 204 and 243 ms. Panel initialization consumed 190 and 228 ms elapsed with 5 ms thread CPU each. The probe collected the raw samples but its temporary summary attempted to index an empty warm subset. Subsequent runs collected raw phases separately. The slowdown was localized to AppKit construction. No specific system service was proven responsible. Window backing creation is now deferred until needed.

| Rebuild samples per version | Before P50 / P95 / max, ms | After P50 / P95 / max, ms |
| --- | ---: | ---: |
| 360 with concurrent work | 28 / 42 / 110 | 20 / 36 / 91 |
| 360 without concurrent builds | 23 / 33 / 51 | 17 / 26 / 38 |

Median main-thread CPU for idle rebuilds moved from 18 to 16 ms. With concurrent work both measured 19 ms. None of the paired runs reproduced a 200 ms outlier on either build. These results do not establish an upper bound.

The synthetic shortcut sequence went from 11,680 to 20,720 KiB on the old build and 11,872 to 20,208 KiB on the candidate. The separate older long-lived process measured 66 MiB after a 170.9 MiB peak. Its heap contained a task model, SwiftUI settings state, graphics and runtime allocations. No live Richer chat panel or standard chat window appeared in the heap summary. The short benchmark cannot establish long-session memory savings. The settings detail and decoded connection cache are now discarded on close or retirement. Drafts, active tasks and temporary conversations are preserved.

172 background checks passed. The installed arm64 Release measured 11.5 MiB shortly after launch, 0.0% CPU and zero idle wakeups over ten seconds. No battery energy comparison or foreground settings reopening test was performed.
