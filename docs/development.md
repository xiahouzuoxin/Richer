# Developing Richer

[Back to Richer](../README.md)

## Build

Use macOS and XcodeGen. The deployment target is macOS 14. Use Xcode 26.4 or later for the test commands below. The first build resolves Swift packages.

```sh
xcodegen generate
xcodebuild -project Richer.xcodeproj -scheme Richer \
  -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

For a local Release build with a consistent identity, put your own values in the ignored `Config/LocalSigning.xcconfig` before generating the project.

```xcconfig
CODE_SIGN_STYLE = Manual
DEVELOPMENT_TEAM = <your team ID>
CODE_SIGN_IDENTITY = <Apple Development certificate SHA-1 fingerprint>
```

```sh
xcodegen generate
xcodebuild -project Richer.xcodeproj -scheme Richer \
  -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Richer.app
```

Keep the app and the embedded RicherOCR executable together. Debug uses `com.zuoxin.Richer.debug` and Release uses `com.zuoxin.Richer`. They share a single-instance lock. Quit other copies before launching. Switching signing identities can require a new authorization in **Settings → Privacy** or a provider reconnect. Local development signing is separate from Developer ID distribution and notarization.

For a signed archive, run `tools/package-local.sh build arm64` or `tools/package-local.sh build x86_64`. The script verifies both executables against the pinned certificate and requested architecture after extracting the ZIP. Keep the local signing file out of version control.

## Plugin registration

Register built-in tools in `PluginRegistry.swift`. Keep the existing `PluginKind` raw values and native UUIDs stable across upgrades because they identify saved permissions. Use the registry snapshot for selection and discovery. Keep installation and execution details in the owning adapter.

Custom HTTP and stdio MCP servers use the standard client. For a bundled remote service, define a host-owned `MCPProfile` with its endpoint and allowed tools. Keep service-specific argument checks and result formatting there. Never infer a privileged profile from a user-supplied name or URL. Browser and desktop adapters retain their own target checks.

## Offline tests

Run from the repository root after building Debug. If you set `-clonedSourcePackagesDirPath`, export `RICHER_PACKAGES` as that directory’s absolute path.

```sh
products="$PWD/build/Build/Products/Debug"
tools/tests/run-refine-tests.sh "$products"
tools/tests/run-away-tests.sh "$products"
tools/tests/run-agent-tests.sh "$products"
tools/tests/run-chatgpt-tests.sh
tools/tests/run-local-state-tests.sh "$products"
RICHER_SNAPSHOT="$TMPDIR/Richer.png" python3 tools/tests/run-loopback-tests.py "$products"
```

To check overlay ordering on a Mac with a logged-in desktop, run `tools/tests/run-fullscreen-tests.sh "$products"` separately. It uses a native full-screen application on the primary display with the Dock icon enabled in the test process. When Simplified Pinyin is selected, it also checks the system candidate window and commits a word before and after menu interaction. It checks the status menu, floating window, Save chat action, pin, skill picker and model picker against the on-screen window order. Leave the test app in front until it exits.

The writing tests seed a temporary store with the original history schema, then read and update it using the current app. The loopback suite runs the agent tests with scripted responses, temporary documents and an in-memory history store. Setting `RICHER_SNAPSHOT` also exercises the native interface with synthetic data. The windows can take focus. Browser sign-in, model eligibility and real external tools require separate manual checks.

You can also test settings navigation and speech synthesis in memory.

```sh
tools/tests/run-settings-tests.sh "$products"
swiftc -parse-as-library tools/tests/SpeechOutputTests.swift -o build/SpeechOutputTests
build/SpeechOutputTests
```

The Away suite uses a simulated Telegram API and a local model fixture. It exercises the actual 30-second Mac approval delay twice. Pass `--idle` after the products path for a separate short CPU sample with zero and 100 schedules. It does not measure network or whole-system power.

## Native benchmarks

See the [0.4.1 performance review](performance.md) for baseline measurements, constraints and remaining costs.

These tests open real windows. Leave the keyboard and mouse idle while they run.

```sh
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Release \
  -derivedDataPath build ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
products="$PWD/build/Build/Products/Release"
tools/tests/run-native-bench.sh "$products"
tools/tests/run-native-bench.sh "$products" --prepare-only
tools/tests/run-native-bench.sh "$products" --hidden --switch-history
tools/tests/run-native-bench.sh "$products" --hidden --plugin-catalog
tools/tests/run-native-bench.sh "$products" --hidden --quiet
tools/tests/run-native-bench.sh "$products" --hidden --quiet --tg --many
tools/tests/run-native-bench.sh "$products" --transcript
tools/tests/run-native-bench.sh "$products" --transcript --distinct
tools/tests/run-native-bench.sh "$products" --workloads
tools/tests/run-native-bench.sh "$products" --workloads --energy
tools/tests/run-native-bench.sh "$products" --pipeline --reference
tools/tests/run-native-bench.sh "$products" --pipeline
```

The hidden switch test cycles through four synthetic chats (1, 10, 100 and 1,000 turns), warms up once per chat and measures 100 selections through synchronous layout. It checks window release after closing. The quiet test samples two 51-second windows. Add `--tg --many` for a simulated Telegram long poll and 100 future schedules. The process energy counter excludes the real network and does not measure whole-device battery drain.

The script compiles optimized app sources with a benchmark entry point. It reads the packaged allocator preference and applies it to the benchmark process before launch. A direct invocation of the executable from a shell bypasses Launch Services. For comparisons use matching products for each revision. Use the same compiler options, display, text size and window position, and avoid running builds or other GUI tests while measuring. The default run exercises panel presentation, typing, cancellation and repeated window lifecycles. The transcript run resizes and scrolls 180 synthetic turns, including twelve 80-row tables, then checks for blank viewports while streaming. Use --distinct to vary every answer and table, so repeated fixtures cannot hide layout work. Paced timings include a 16 ms yield per event. Measure idle CPU and memory separately on the packaged app.

For an explicitly authorized local history comparison, run the following command on a Mac with the matching 0.4.1 schema. This opt-in benchmark displays private conversations in a visible window. Keep the display private. It opens the supplied SQLite file read-only and uses an isolated in-memory store for the test window. It selects the largest transcript, most turns, SVG text and stored images where available. Categories may overlap. The benchmark logs counts, movement, CPU and memory. It checks that the old root view is released after close and times a fresh presentation of the largest decoded transcript through the floating and standard windows. It then scrolls and resizes the session with the most turns separately. The reopen time includes the first synchronous display and excludes the later asynchronous content check. It makes no inference requests and saves no screenshots. The standard synthetic runs do not open local history.

~~~sh
tools/tests/run-native-bench.sh "$products" --local-history "$HOME/Library/Application Support/default.store"
~~~

Run each pipeline mode in a separate process for a fresh peak RSS counter. The reference mode uses full-image JSON serialization, one function per service, unmodified tool results and full-prefix history fetches. The optimized mode uses the production request builder, discovery and incremental page queries. Both verify the resulting 300 session IDs against a single fetch. Payload counts are serialized JSON bytes. These fixtures use synthetic inputs and an in-memory store without model calls.

The plugin catalog benchmark measures first lookup and repeated slash-command suggestions with 100 or 500 synthetic skills and 20 offline MCP servers. It excludes server startup and model calls.

## Source layout

| Directory | Responsibility |
|---|---|
| `Richer/App` | Menu bar, shortcuts, session navigation and app lifecycle |
| `Richer/Core` | Model transports, authentication, Keychain, capture, OCR and speech |
| `Richer/Features/Agent` | Skills, attachments, tool execution, chat turns and answer rendering |
| `Richer/Features/InputWindow` | Floating and standard windows, composer, follow-ups and parallel runs |
| `Richer/Features/Away` | Local schedules, Telegram pairing, delivery and chat commands |
| `Richer/Features/Codex` | Codex app-server integration and workspace controls |
| `Richer/Features/History` | SwiftData storage, search, retention and sidebar |
| `OCRWorker` | On-demand Vision helper |
| `tools/tests` | Offline fixtures, migration checks and native benchmarks |
