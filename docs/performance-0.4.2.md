# 0.4.2 background validation

## Interaction paths

- Open the floating window from the menu bar or its existing shortcut. Resume a background result from the checkmark in the menu bar or search for Resume last task in ⌘K. An approval request takes priority over the completion indicator.
- ⌘K searches actions, installed agents, configured models, plugins, settings and chats. The chat lookup waits 180 ms after typing and requests up to five results. ⌘F searches the current conversation, including earlier questions, answers and attachment names. Matches count turns. The sidebar keeps keyboard focus when it opens a search hit.
- The standard window keeps up to 32 approximate reading positions in memory. Positions are sampled on departure. Searching takes precedence over restoring an offset. Double-click a title to rename it. Select multiple stored chats to delete and use Undo within six seconds. Leaving the sidebar before the delayed save can cancel deletion. Active tasks are excluded.
- The last reply offers Copy & Close and Edit as follow-up. Earlier prompts have a context menu. Refine also offers Show changes. Very large comparisons show both texts without computing an edit script. Replace requires a matching editable Accessibility selection in the original process, with the same text, element and range. It expires after ten minutes. Failure offers a manual copy.
- Chat context can remove retained image data and excerpts for future Richer requests in the current window. This does not revoke previous transmissions or clear a CLI agent's session. Filename references remain available. Long drafts keep their original role and remain editable.
- During execution the latest tool step stays visible. Expand the progress row for intermediate steps. Completed turns retain recorded tool names, statuses, available run IDs and elapsed time. Older turns without timing data still decode. No new model calls are needed for this display.
- Use Quick Look from the attachment menu, double-click a picture to zoom, or copy a table, chart data or code from its context menu. Native tabular text also supports copying an individual cell. Wrapping grids retain text selection without allocating a menu per cell.

## Method

Baseline is 0.4.1 at ef5b3b8. Both source trees used the same NativeBench harness, optimized Swift compiler flags, arm64 dependencies and MallocSpaceEfficient=1. The harness bypasses the app entry point and status item. All test conversations, providers, images and tool responses were synthetic. The test panels were never ordered on screen. No real shortcuts, user documents, paid model calls, live plugin actions or microphone input were needed.

Run tools/tests/run-native-bench.sh with the Release products directory and one set of arguments per invocation.

- `--prepare-only` checks 100 warm preparations, ten retired-panel rebuilds and 111 local insertions. This measures layout, first responder readiness and editor insertion separately. It excludes global shortcut dispatch, app activation, rendering on a monitor and the IME.
- `--workloads --energy --hidden` measures five document batches and 20 streaming table batches. Process energy is a short accounting sample with high variance. It cannot predict battery life.
- `--pipeline --hidden` encodes four 2 MiB images, constructs a tool catalog, replays identical tool outputs and pages synthetic history.
- `--transcript --distinct --hidden` exercises 180 turns with 12 different 80-row tables, 60 size changes, settling, scrolling in both directions, long scrolls and a streaming visibility check. The offscreen contrast check draws over the system window background. A transparent bitmap alone can give a false blank result. No real trackpad events are injected.

The approval policy and tool call IDs are unchanged. Eight consecutive identical 384-byte outputs from the same tool previously retained 3,072 bytes of output text. The new regression checks seven 20-byte references and one full output, 524 bytes. This is a constructed duplicate case. It excludes argument and protocol bytes. Different tools and failed outputs cannot be substituted for the latest evidence. The 8 KiB repeated-output fixture already used deduplication in 0.4.1. Payload sizes are not token counts.

## Repeat the offscreen checks

Build the Debug target and set `RICHER_PACKAGES` if Swift packages are in a separate checkout directory. From the repository root run

```sh
set -eu
export RICHER_HEADLESS=1
unset RICHER_SNAPSHOT
products=build/Build/Products/Debug
tools/tests/run-refine-tests.sh "$products"
tools/tests/run-chatgpt-tests.sh "$products"
tools/tests/run-local-state-tests.sh "$products"
python3 tools/tests/run-loopback-tests.py "$products"
tools/tests/run-settings-tests.sh "$products"
```

The background suite covers offscreen AppKit layout, focus, synthetic scrolling, hotkey recorders, context and session restoration, OCR and attachments, local stubs for agent transports, approval and refusal, and the loopback stream. The separate speech check renders English and Mandarin voices to temporary memory buffers. These checks omit visible menu interaction, real full-screen Spaces, system IME candidates, real key events, foreground Settings navigation and live external services. The signed app is verified independently before installation.

## First candidate results (before list optimization)

Three-run medians on the same Apple Silicon Mac. The baseline was interleaved with a development build. After the final pagination fix the three candidate samples were rerun after compilation ended. P95 rows use the median of the per-run p95s. End-of-phase footprints are not peak memory. Small changes can be noise.

| Measure | 0.4.1 | 0.4.2 | Change |
| --- | ---: | ---: | ---: |
| Initial preparation (ms) | 99.747 | 93.866 | -5.9% |
| Warm preparation p95 (ms) | 4.646 | 4.464 | -3.9% |
| Rebuilt panel p95 (ms) | 32.454 | 28.722 | -11.5% |
| Editor insert p95 (ms) | 3.137 | 2.931 | -6.6% |
| Released panel (KiB) | 15,952.000 | 15,616.000 | -2.1% |
| Document CPU (ms) | 4.674 | 4.612 | -1.3% |
| Document energy estimate (mJ) | 23.357 | 22.053 | -5.6% |
| Table CPU (ms) | 28.764 | 27.710 | -3.7% |
| Table energy estimate (mJ) | 92.944 | 89.583 | -3.6% |
| Image encoding CPU (ms) | 6.277 | 5.840 | -7.0% |
| 10k history paging CPU (ms) | 56.107 | 56.047 | -0.1% |
| Resize incl. settle CPU (ms) | 506.000 | 514.000 | +1.6% |
| Scroll CPU (ms) | 579.000 | 611.000 | +5.5% |
| Long scroll CPU (ms) | 684.000 | 767.000 | +12.1% |
| Long scroll end (KiB) | 39,152.000 | 43,345.000 | +10.7% |
| Idle CPU (%) | 0.025 | 0.072 | +184.7% |
| Idle with conversation (KiB) | 36,272.000 | 37,569.000 | +3.6% |
| Short scroll paced p95 (ms) | 56.18 | 47.00 | -16.3% |
| Long scroll paced p95 (ms) | 49.89 | 50.34 | +0.9% |
| Arm64 signed app zip (bytes) | 3,476,300 | 3,589,871 | +3.3% |

### Interpretation

The warm preparation and insertion p95s pass the existing 8 ms offscreen thresholds. Rebuild p95 uses just ten rebuilds per run and is sensitive to individual outliers. All six transcript runs passed viewport visibility and bottom alignment checks. The catalog and large repeated result probes remained at 741 and 9,415 serialized bytes.

The first candidate regressed during long scrolling. The first development version used 961–1,004 ms CPU in this phase. Moving menu and disclosure state out of ordinary rows and reducing per-cell controls narrowed the difference. The final long-scroll phase still took 83 ms more CPU over 60 events, and used about 4.1 MiB more at phase end. The 3 s idle sample follows the streaming fixture with a loaded transcript. It is too short to infer sustained energy use. Test visible scrolling and profile view creation, text layout and layer allocations separately before attributing the remaining difference to any one component.

The first installed 0.4.2 build 17 was verified as a signed arm64 binary with the previous designated requirement. A normal exit and background launch left a single process. The fresh process measured 11.8 MiB physical footprint and 0.0% CPU with zero idle wakeups in the 10 s top sample. The outgoing 0.4.1 process had already been used and is not a comparable cold baseline.

## Follow-up on continuous scrolling

Settings and Plugins no longer include separate search fields. The command palette and the conversation search remain available. Rendering candidates are discussed in [Native answer rendering options](rendering-options.md). No new dependencies were added.

### What changed

The selected version retains local find state and the existing find bar placement. Plain messages avoid empty file controls, the question menu owns its draft subscriptions and the reply toolbar takes a small action descriptor. Completed cache hits skip the deferred paragraph’s render state. The existing table layout, full row count, selection, context menus and on-demand tool disclosure are retained.

### Isolation

In the 180-turn fixture the same wheel deltas could land over text in one build and a large horizontal table in another. Sampling showed more Core Animation display-list and layout work. Markdown parser samples were similar. The profiler alone cannot attribute this difference to any specific SwiftUI implementation detail.

The table below is a diagnostic run with unoptimized binaries, a 2× offscreen window and the same synthetic transcript. A separate observer read backing layer sizes and process memory totals. The document height is AppKit’s observed scroll extent, which includes lazy estimates. The IOSurface value is resident memory at one instant.

| Variation | Document height (pt) | Resident IOSurface (KiB) |
| --- | ---: | ---: |
| 0.4.1 | 47,078 | 128 |
| Candidate with per-row flags | 50,060 | 7,712 |
| Hide the reply menu | 50,076 | 7,712 |
| Restore only the old question bubble | 50,060 | 3,920 |
| Restore only the old reply actions | 50,051 | 7,712 |
| Pass constant flags to rows for diagnosis | 47,078 | 128 |
| Deliver both IDs through the environment, controls enabled | 47,078 | 128 |

The extra table content layer was visible in the first four experimental variants with higher scroll extents. The environment experiment restored the same scroll extent and removed the extra surface at this endpoint. This identifies a layout-dependent working set, not proof of a memory leak. Do not impose a constant height as an application rule. Layout also depends on the OS, fonts, display scale and the user's window size.

### Release replay procedure

All 125 Swift files under Richer in the 0.4.1 baseline matched the tagged sources. Run the same NativeBench source against each source tree with the same optimized arm64 flags and release dependencies. Separate compilation from timed runs. For local replay use `--hidden --local-history <store>` with an explicitly authorized local database. The harness opens SQLite read-only, decodes into an isolated in-memory model and prints only aggregate counts and measurements. Queries select the largest serialized transcript, most turns, an SVG match and an image-bearing entry. They can overlap. No history text, file links or pictures appear in the report. Each replay measures three bidirectional scrolls on the largest entry, three cycles through the other selections and three continuous 60-event sweeps on the longest by turn count. Compare movement as well as CPU. A 9-turn local conversation and a 180-turn synthetic conversation are different workloads.

The first two passes alternated the baseline and original build order, with the experimental environment variant between them. The retained local-state version was run twice separately after compilation. All measurements below were at 2×. Each CPU and memory cell is a median across available observations (six for each real workload, two for each synthetic workload). Latency cells average two per-run p95 values. The rebuilt-panel p95 is the slowest of only ten trials in each run. Paced timings include a deliberate 16 ms delay. These are offscreen measurements, not display frame times.

| Workload | 0.4.1 | Original 0.4.2 | Updated 0.4.2 |
| --- | ---: | ---: | ---: |
| Warm preparation p95 (ms) | 4.49 | 4.85 | 4.94 |
| Rebuilt panel p95 (ms) | 28.41 | 37.74 | 31.05 |
| Editor insertion p95 (ms) | 3.09 | 3.26 | 3.24 |
| Released panel (KiB) | 15192.0 | 15600.0 | 15520.0 |
| Real, largest serialized chat, scroll CPU (ms) | 337.5 | 326.5 | 333.5 |
| Real, largest chat after scrolling (KiB) | 94793.0 | 95633.0 | 96201.0 |
| Real, switching CPU (ms) | 298.5 | 304.0 | 264.5 |
| Real, after switching (KiB) | 38929.0 | 39633.0 | 40225.0 |
| Real, most turns, continuous scroll CPU (ms) | 104.5 | 147.0 | 105.5 |
| Real, most turns after scrolling (KiB) | 35905.0 | 36857.0 | 37193.0 |
| Synthetic, resize CPU including settling (ms) | 1688.0 | 1966.5 | 1959.0 |
| Synthetic, bidirectional scroll CPU (ms) | 1855.5 | 1787.5 | 1754.0 |
| Synthetic, continuous scroll CPU (ms) | 2133.5 | 2340.5 | 2337.0 |
| Synthetic, end of continuous scroll (KiB) | 45544.0 | 52728.0 | 57240.0 |
| Synthetic, continuous scroll paced p95 (ms) | 116.16 | 117.14 | 114.3 |

The environment experiment cost 182.5 ms on the real continuous workload. Its unoptimized diagnostic improvement did not survive release optimization. It was discarded. With local find state the two per-run medians were 103 and 108 ms. Session switching also improved. The largest chat and warm preparation showed small increases over the original 0.4.2. Neither the offscreen experiment nor this sample size can establish perceptual equivalence.

The long synthetic workload remains more expensive than 0.4.1. Immediately after the sweep, footprint rose by 4,512 KiB versus original 0.4.2. After the streaming visibility check and idle period the respective readings were 42,049, 41,849 and 42,705 KiB in column order. The transient difference is larger than the later difference. The latter measurement includes a change of content and cannot prove the original surfaces were freed by waiting alone. The next diagnostic should align the viewport by turn and table position, then sample layer allocations before changing content. The current benchmark does not measure a true peak, physical trackpad latency, power draw or global hotkey latency.

## Native rendering and table drawing

This follow-up compares 0.4.1, the working tree before the Markdown package extraction and the updated 0.4.2 Release sources. The signed app and the optimized arm64 benchmark use the same app sources. The benchmark substitutes an offscreen entry point. No foreground interactions or real model requests were used.

### Drawing cost

A five-second sample on the synthetic fixture repeatedly reached Core Animation backing-store updates, Core Graphics glyph masks and rectangle fills. In separate diagnostic runs of the same unoptimized test executable, omitting the entire table paint cost 392 ms of CPU over a long sweep. Drawing glyphs only cost 958 ms and alternating rows alone cost 1,341 ms. The unchanged path took 2,421 ms. These tests isolate drawing cost, not shipping performance. A separate bitmap and transparency groups increased memory and were rejected. The no-paint control also passed the old whole-window contrast check, which cannot certify the contents of a particular cell. The package presentation test additionally checks actual text storage, first-character delivery, live editor identity, table identity and final text.

The shipping view uses the existing TextKit layout and selection. Opaque replacement of the backing pixels is limited to disjoint stripe rectangles before glyph drawing, with the original translucent source colors. This avoids reading and blending previous pixels in a transparent document layer. Printing still composites normally. Stripe lookup uses binary search over line geometry. The full-height SwiftUI overlay on paginated tables is gone. An AppKit border and a small footer replace it. Sheet cache hits skip repeated column inference. Identical attributed bodies reuse the existing glyph layout and a detached editor drops its layer before going into the one-document pool.

### Measurement

Two complete serial replays in opposite order, 2× backing scale. Times are CPU milliseconds except for paced latency and editor tests. Memory is process physical footprint, sampled at the indicated point, not a peak. The displayed p95 numbers are averages of the two per-run values. The ten-rebuild p95 is each run's maximum. A paced wheel interval includes an intentional 16 ms delay and is not a display frame time. The real workloads report the median of six observations per version. Only the second replay recorded a separate bottom-table sample, taken at the existing settled resize checkpoint. No synthetic jumps or extra wheel events were included in the timed sweeps. The harness reports visible table height because the lazy document's estimated extent changes across runs.

| Metric | 0.4.1 | Previous 0.4.2 | Updated 0.4.2 |
|---|---:|---:|---:|
| Warm preparation p95, ms | 4.47 | 4.57 | 4.71 |
| Panel rebuild p95, ms | 30.48 | 32.93 | 33.43 |
| Editor insertion p95, ms | 3.02 | 3.06 | 3.27 |
| Resize CPU with settling, ms | 1905.0 | 1963.5 | 1287.5 |
| Reverse scroll CPU, ms | 1856.5 | 1754.5 | 1066.0 |
| Long sweep CPU, ms | 2168.0 | 2299.5 | 1452.5 |
| Paced long sweep p95, ms | 112.96 | 112.37 | 70.35 |
| Long sweep end, MiB | 43.98 | 53.59 | 56.44 |
| Visible table height at end, pt | 0.0 | 411.0 | 353.5 |
| Visible table height at bottom, pt | 433.0 | 433.0 | 434.0 |
| Bottom table after resize, MiB | 35.98 | 36.91 | 36.92 |
| After stream check and idle, MiB | 40.58 | 41.2 | 42.15 |
| Largest real chat, scrolling CPU, ms | 351.0 | 318.5 | 232.5 |
| Largest real chat after scroll, MiB | 92.59 | 93.12 | 77.47 |
| Real chat switching CPU, ms | 305.0 | 302.5 | 312.0 |
| After real chat switches, MiB | 37.71 | 38.92 | 39.89 |
| Most turns, continuous CPU, ms | 176.0 | 139.0 | 148.5 |
| Most turns after scrolling, MiB | 34.99 | 35.78 | 36.26 |

The 180-turn CPU time fell by 33% versus 0.4.1 and 37% versus the previous working tree. The memory target remains open. Both baseline sweeps ended over prose. Both updated sweeps ended with part of a table onscreen. Even at the aligned bottom there was a 0.94 MiB difference from 0.4.1. The larger real document improved substantially, while the nine-turn session used slightly more memory and its CPU result varied between passes. P95 panel preparation, rebuilding and insertion all increased slightly versus the previous build. These tests do not measure a global keypress, a real display refresh or battery life.

A diagnostic attempt to return to the bottom after the long sweep by jumping to estimated geometry, followed by a bounded wheel replay, failed to reach the intended anchor reliably. Those incomplete comparisons were excluded. Both retained runs used the same standard long sweep and visibility assertions. The bottom checkpoint in the second pass only adds reporting before the wheel events. Functional validation covered 173 PASS lines in the background app suite and seven standalone Swift package tests, including a hidden hosting view. The signed arm64 executable grew from 6,025,072 to 6,096,880 bytes.

## Build 19 versus build 18, renderer isolation

Three interleaved runs per revision on the same Apple Silicon Mac. The SwiftPM Release probe used the same SwiftMath build and hidden AppKit hosts for both revisions. It sampled 17 distinct replies from 34 local sessions, including the longest conversation (9 turns), code, math and 16 tables. Only aggregate metrics were retained. [Workload and replay instructions](markdown-kit.md#reproducing-a-local-comparison).

| Median | Before | After |
| --- | ---: | ---: |
| First pass CPU over 17 replies, ms | 1002.90 | 921.85 |
| 80 streaming updates CPU, ms | 837.37 | 837.00 |
| Stream peak sampled footprint, MiB | 47.67 | 47.20 |
| 720 scroll steps CPU, ms | 12555.26 | 8594.36 |
| Scroll process energy estimate, J | 21.11 | 9.84 |
| Scroll P95 interval, ms | 70.80 | 47.25 |
| Intervals over 25 ms | 141 | 87 |
| Scroll peak sampled footprint, MiB | 89.95 | 89.88 |
| One second after closing, MiB | 23.52 | 24.03 |

The four-host stress test forces row identity changes. It does not measure the display frame rate or whole-device power. Peak memory varied by run, reaching 102.83 MiB before and 94.97 MiB after. The median post-close footprint increased by 0.51 MiB. Streaming CPU remained flat. The offscreen test still misses the 16.67 ms budget on complex row replacements. Simultaneous compilations and experimental layer variants were excluded from these medians.

The implementation keeps Foundation as the Markdown parser. A stripped arm64 link probe with swift-cmark 0.9.0, size optimization and dead stripping grew from 52,392 to 191,880 bytes when parsing and freeing a document. That isolated cost excludes extensions and any presentation bridge. The current renderer does not add a second parser, language grammars or a web runtime.

### Integrated checks

The hidden app replay used the same local store and the same deterministic 180-turn fixture in each arm64 build. Build and test processes overlapped some preliminary runs. The table uses only the subsequent comparisons with no concurrent compilation. The synthetic replay ran in new, old, old, new order. The separate panel run used four fresh processes per revision and reports medians of per-process P95 values.

| Hidden workload | Build 18 | Build 19 |
| --- | ---: | ---: |
| Warm panel preparation P95, ms | 4.73 | 4.62 |
| First character handling P95, ms | 3.17 | 3.07 |
| Rebuilt panel preparation P95, ms | 27.74 | 28.21 |
| After panel release, KiB | 15,752 | 15,568 |
| 180 turns, long scroll CPU, ms | 1,433 | 1,450 |
| Long scroll P95 paced step, ms | 68.37 | 66.90 |
| Long scroll ending footprint, KiB | 58,152 | 55,496 |
| 180 turns, resize CPU, ms | 1,218.5 | 1,215 |
| Signed app on disk, KiB | 8,548 | 8,548 |

The synthetic workload has one 80-row table every 15 turns and otherwise uses distinct prose. Whole-window long-scroll CPU was 1.2% higher in this small sample. The isolated renderer improvement does not translate into a corresponding CPU win across the entire app. Hidden editor timings exclude system hotkey dispatch. The arm64 main executable grew by 320 bytes. Both clean and incremental builds had identical allocated app sizes. The SwiftMath resource pruning phase explicitly depends on the copied package bundle.

### Real chat replay

Six adjacent build pairs ran without concurrent compilation. Each process repeated three cycles. The first four pairs suggested a 20% CPU increase on the nine-turn short conversation, so we added two pairs. Machine load varied enough for the old build alone to range from 115 to 289 ms across process medians. The comparison below takes the median percentage change between adjacent process medians, then reports the pooled median footprint of all 18 readings per build.

| Replay | Paired CPU change | Old KiB | New KiB |
| --- | ---: | ---: | ---: |
| Largest transcript, 3,000 pt | −8.1% | 79,217 | 76,865 |
| Switching among real transcripts | −2.9% | 40,833 | 39,537 |
| Nine short messages, 480 pt | +6.5% | 37,081 | 36,873 |

The largest transcript improved in five of six pairs. The nine-turn sample had no tables or multiline answers. It was slower in five pairs. Its CPU result remains open. A future pass should isolate the cost of viewport layout and wheel dispatch without changing the rendering of ordinary messages. The 173 background app PASS records and 13 package tests completed successfully. Actual display refresh, system-wide hotkeys, full-screen input methods and battery discharge were not measured.

### Background comparison

Run `tools/tests/run-native-bench.sh "$products" --background-suite` against each Release build. This compiles the harness once and uses a fresh process for each workload. Supply a third argument with the path of a local history store only for an authorized read-only replay. Do not compare continuous scrolling if the measured distances differ. Record three interleaved runs per build and repeat after other build processes stop.

Agent regressions in AgentTests cover discovery sizes 1, 2, 3, 6, 7 and 12, invalid indices, split protocol markers, bounded correction, grouped replies and context eviction. Compare tool directory bytes separately from actual usage. With `--measure-streams`, providers that supply token counts can report per-request usage. Cached input is a subset of input, not additional tokens. Never log credentials or raw tool payloads in a benchmark.
