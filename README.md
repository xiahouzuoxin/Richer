# Richer

A native macOS task panel for text, images and documents. Richer uses SwiftUI, AppKit, Vision, Speech and PDFKit. Requires macOS 14 or later.

## 0.4 preview

- **Skills → Translate, Refine, Reply** edits the prompts used by the task panel, selection shortcuts and comparisons. Translate supports `{{targetLanguage}}` and primary/secondary languages. Refine has optional tone and length prompts. Use the sliders in the input window for one-time options, including reply notes. Previous Writing preferences are imported when the skill library loads.
- Change a model for one task in the model menu, or save a default in **Providers**. Type an ID or use the list from **Refresh models** (ChatGPT) or **Test connection** (API or Ollama). Refreshing a saved connection caches model IDs for the same account and endpoint. Save to change the default model. The circular arrow in the task panel refreshes ChatGPT models without sending a prompt. Opening an editor or changing a label or model leaves Keychain alone. An empty key field keeps the saved key for the same endpoint. Connecting, testing or sending can require Keychain access.

The input window opens directly with model, skill, microphone and attachment controls. Press Down Arrow to see skills. Adding attachments keeps the skill picker closed. Only one copy of this version can own the menu bar and global shortcuts per user.

- Press **⌥A** to open the floating window. Supported applications expose selected text via Accessibility. Finder selection and dedicated action shortcuts can use the copy fallback. Enable **General → Open without selection** for an empty launch.
- Drop files on the panel or menu bar icon, use **＋**, or paste. Click an attachment to preview extracted text, select PDF pages or include a vision image. Use the context menu to reorder or retry. Vision images are converted to JPEG, up to 2048 pixels on the longest side.
- Choose a connection directly in the panel. Click its model name to switch models. The row’s **…** menu contains manual model entry, ChatGPT refresh and editing. Search appears with more than five connections or more than twelve model options on a connection. Sign in through ChatGPT’s browser authorization, enter an API token, or use Ollama. **Test connection** queries the model list without sending your draft. Availability depends on the account and endpoint. **Use as default** changes the persistent choice.
- Type a question and press Return, or use **/** to filter skills. Shift-Return inserts a newline. Escape dismisses the picker or hides an idle panel. Use the stop icon to cancel. During generation, Return submits more text. Richer schedules follow-ups after the current reply and pauses on errors or changed inputs. Use the queue menu to recover a draft. For a single active CLI task, compatible text goes to the running agent via Codex turn/steer, Claude Code streaming stdin or OpenCode ACP. Acceptance depends on the installed CLI. Unconfirmed messages can be moved back to the editor and are never automatically resent. Use **New task** to clear conversation context. Choose **… → Close** to discard the current task.
- To work on the latest answer, switch skills (for example, Refine → Translate), leave the field empty and press Return. A new draft takes precedence. Selecting the next skill during generation lets the current answer finish before the switch.
- Choose **Open Floating Window** for a fresh temporary task or **Open Standard Window** to focus the chat editor. The standard window shortcut is unassigned by default. Use the expand button to move the same editor to a standard window and back. Pin is in the floating window’s More menu. **⌘P** focuses search only in the active standard window. Other apps keep their Print shortcut. Use **⌘N** for a new task, **⇧⌘S** for the sidebar and **⌃⌘F** for full screen.
- Search and continue chats from the sidebar. Group by agent or date. Right-click to pin, rename, rerun, copy or delete. Completed answers are saved on this Mac by default, including MCP and attachment sessions. Earlier unsaved sessions cannot be recovered. **Settings → General → History** controls saving, file paths, expiration and deletion. The default is Forever. Expiry runs from the last saved answer. **More → Temporary chat** starts an unsaved Richer conversation.
- **Appearance** controls the app theme, background transparency and input and output text size. Captions follow the app by default. Turn off **Follow global appearance** to choose a caption tint, text color, size and transparency. Reduce Transparency in macOS takes precedence.
- Use **⌘V** for text, files and screenshots. The camera button captures an area into the current task. New image attachments include the image and OCR text by default. Change this in **General** or in the image preview. Clipboard prefill is off by default. If enabled it only runs on an empty Ask Richer invocation and skips marked concealed or transient data.
- **Automatic** recognizes plain text, Markdown, simple tables, JSON, code and supported inline raster images. Switch to **Source** to see the original text. Copy preserves source text. Images appear inside their original turn. Click to enlarge or use the context menu to copy or save the picture. Image results depend on provider support. HTTPS image links show the origin and load only on click. Trend and bar charts render with Swift Charts. Local SVG drawings can appear in the answer. Use Source for unsupported SVG. Vision connections receive the most recent visual answer alongside current attachments, up to eight images total.
- Stock Summarize and Compare documents templates are retired. Customized copies remain editable.
- Create skills in **Skills**, save, then record a global shortcut. Enable **Select multiple skills** or **Select multiple models** in the input panel to run them together.
- Long summaries use separate text batches followed by a merge. Failed steps can resume without regenerating completed steps.
- Run or Return sends the current attachments directly to the selected connection, including cloud providers. Long batched summaries and sharing existing conversation history with a different connection still ask for confirmation. History includes the question, visible answer, output pictures and attachment names. Reattach files to read their original contents. File paths are optional. Inputs, OCR payloads and tool responses are not copied as separate raw attachments. Visible answers may quote sensitive data. Dictation and captions default to on-device recognition. Optional network fallback for unsupported languages requires an explicit opt-in under General.

### Local agents on this Mac

Choose **Richer** (built in), **Codex**, **Claude Code** or **OpenCode** under **Settings → Agents**. This sets the default for new general tasks. Changing the active provider in Settings leaves this choice intact. To use Codex, install the CLI and run `codex login` once. Switch agents for one task in the input window’s connection menu.

Claude Code uses stream-json over stdio. OpenCode uses ACP. Both launch only on Run, use local CLI configuration and release the subprocess after the turn. Select the active agent again to enter a model ID or use the CLI default. Richer streams text, displays tool activity and forwards supported approval requests for a single decision. CLI policies and configured tools still apply. Only use trusted workspaces. These CLIs can run project hooks, edit files, access other paths or call external services under their own permissions.

Ordinary follow-ups resume the same agent session. Richer requests no session persistence from Claude Code for these tasks. OpenCode may retain its own history, including attachments. Deleting a Richer conversation does not erase CLI history. The input window supports workspace filename completion with @ and common commands such as /new and /history. CLI-specific interactive commands are not all available.

#### Local agent controls

- Type `/` for commands, `$` for installed Codex skills, or `@` to search the attached workspace. Use the arrow keys, Tab or Return, and Escape to dismiss. File selection inserts a relative reference. Codex can read the file on demand.
- `/model`, `/skills`, `/permissions` and `/status` open the task’s Codex controls. `/review` reviews workspace changes. Add text after `/review` for custom instructions.
- `/cli` opens the selected local agent in macOS Terminal. `/help` requests CLI help. `/resume` uses the Codex or Claude session picker, or continues the latest OpenCode session. For other interactive commands, enter the command in Terminal once the CLI starts. Your draft is never evaluated as a shell command. Terminal uses the CLI’s own configuration, permissions and history. It does not receive the temporary Richer tool connection.

Richer launches `codex app-server` over private stdio pipes on demand, with no listening port. It uses the CLI’s existing login and tool configuration. Model inference may run remotely. No OAuth tokens are imported into Richer. Click the selected Codex row in the input window’s model menu to adjust the current task. No additional Codex account setup in Richer is needed.

**Settings → Agents** checks for Codex, Claude Code, OpenCode, DeepSeek, Qwen Code and ZCode using executable names in standard installation directories, the app’s PATH, Node version directories and known macOS application bundles. Discovery does not execute these programs or inspect credentials. A match indicates installation only. Installed CLIs with native integrations appear alongside Richer. Detection does not verify login.

Skill, prompt, provider and MCP server configuration links open the standard Settings window. Task-only options stay in the input window.

- Attach one trusted local folder to set the CLI working directory. The default sandbox limits writes. It does not confine reads to that folder, filter secrets or restrict external MCP side effects. Codex may load repository instructions and configured integrations. Richer’s direct folder limits below do not apply to this engine.
- Enable **Allow workspace edits** for that attachment to use the CLI workspace-write sandbox. Within its sandbox Codex may make changes without additional prompts. For commands or patches requiring approval, inspect the details before allowing once. Stop interrupts the turn, without rolling back completed work. Additional permission grants, complex MCP forms and unsupported interaction requests are declined.
- Ordinary Richer history stores a Codex thread reference, so reopening it resumes the native thread. Codex manages its own history separately. Removing a Richer record does not delete the Codex thread. Attachment and comparison turns are ephemeral in Codex. Attachment follow-ups supply context from memory. Each completed turn releases its subprocess.
- Select Codex from the model picker to include it in a parallel run. The CLI handles native skills and MCP itself. The app does not implement desktop automation.

### Folders and repositories

Drop a local folder into the input panel, paste it from Finder, or select it with **＋**. Ask a concrete question such as “Where is the retry policy defined? Cite the file and lines.” Attaching a folder opens a read-only directory handle without indexing it. When you run the task, the chosen model can request directory listings, literal searches and numbered UTF-8 excerpts. Names, matches and excerpts are shared with the chosen provider. Planning requires structured JSON responses and can use additional quota. Remove the attachment to revoke access. New tasks start without folder access. Folder conversations stay in memory.

The built-in agent budgets 24 decisions per run. Status polling suspends between checks and does not spend model calls. Each folder result is about 8 KB or less. Search stops at 256 files, 8 MiB of text, 4,096 directory entries or depth 12. Text files larger than 2 MiB are skipped. Use a narrower subfolder for large repositories. Attach PDFs, images and Office documents individually.

Dotfiles, links, common build directories, key formats and certain sensitive filenames are excluded. Positive basename and relative path patterns in small local `.gitignore` files are best-effort filters, not full Git semantics. Other sensitive content may be readable. Only attach folders you can share. MCP calls require approval when a folder is attached.

### Attachment formats

Attachments are classified locally by content. UTF-8 text works with any filename, including source code, logs, CSV, JSON and extensionless files. Richer also recognizes Unicode BOMs, likely unmarked UTF-16 and selected GB18030 text files. It extracts text from RTF, binary property lists, DOCX, XLSX, PPTX and OpenDocument files. PDF and supported images retain their existing preview and OCR options. Inspect the preview before sharing.

Office extraction reads selected XML parts in memory (32 MiB total). It includes cached spreadsheet values and may include hidden cells or slides. It does not recalculate formulas, run macros, preserve page layout or extract embedded images. Encrypted documents, legacy binary Office files and general archives are unsupported.

**Settings → General → Document reading** controls the initial page limit for new file attachments. The default is 10. Choose Unlimited to read all pages within the existing file and extraction budgets. PDF pages, slides and worksheets count as individual units. Text documents use explicit page breaks where present, otherwise 4,000 characters per logical page. Direct text selections and folder searches are independent of this setting. Attachments show the selected range and total. Open the attachment to choose any valid range or read the whole PDF. Explicit requests like “read the entire PDF” and “阅读全文” expand automatic previews before sending. A manually selected range takes precedence. Long text-only document tasks use a reviewed sequence of requests with cumulative notes, so detail can be lost. For exact wording, select the relevant pages. Only image-only pages need OCR. Richer starts a local Vision helper for OCR and closes it after three idle seconds. Images travel through memory pipes.

Limits per task are 8 items, 20 MiB per file and 50 MiB combined. Working context uses model-family token estimates and compacts older exchanges separately from saved history. Single unbatched file payloads retain a 120,000-byte safety limit. Summaries can split up to 600,000 source bytes. Actual provider limits vary. The model generates citations. Use the source previews to verify them. Connected MCP tools may act outside Richer.

## Skill installation and MCP

Use **Settings → Skills → Install skill**. Paste a direct public HTTPS link to SKILL.md, a GitHub file or directory URL, or choose a local file or directory. Preview the instructions before installing. Existing names get a numbered copy. The original skill and its shortcut stay intact.

Richer reads the [Agent Skills](https://agentskills.io/specification) YAML name, description, compatibility and Markdown instructions. UTF-8 files up to 96 KB are supported. Installation snapshots the instructions only. Companion files, scripts, tool grants and automatic updates are excluded. Choose the installed skill from the task panel or assign a shortcut.

Use **Settings → MCP → Add MCP server** to register a trusted [MCP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) tools server.

- Streamable HTTP supports HTTPS or loopback HTTP with JSON and SSE responses. Use the Keychain-backed bearer token field or leave it blank and choose **Tools → Connect**. If the server responds with an OAuth challenge, verify the issuer and scopes, then choose **Sign in with browser**. Return to Richer after approval. The tool list reconnects automatically. HTTP transport redirects and MCP URLs with query strings are rejected.
- Browser authorization uses [MCP OAuth](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization) with S256 PKCE. Richer supports discovery and dynamic public client registration. If the server requires pre-registration, enter a public client ID under **Edit → OAuth**. Allow the loopback redirect `http://127.0.0.1:{port}/auth/callback` with a dynamic port. The authorization server may have its own origin. Resource metadata must share the MCP origin, and authorization, registration and token endpoints must share the issuer origin. Client secrets and custom callback schemes are not supported.
- Access and refresh tokens stay in Keychain. A refresh may retry initialization once, never a tool call. Use **Edit → Remove saved token** to disconnect locally. Local agent CLIs manage their own MCP logins independently.
- For stdio, enter the absolute executable path and one argument per line, without shell quoting. Connecting starts the program with your local account. Arguments are stored as plain text. Keep secrets out of them.
- Configure servers once. Give each service a descriptive name so agents can decide which tools to inspect. The input window has no server picker. Use **Settings → MCP → Tools** to test a service. Running a tool there can change external state immediately.
- MCP supports tool discovery and calls. MCP resources and prompts are not implemented. Existing context and attachment limits apply.

## Features

- **Translate** — auto-detect source, configurable primary/secondary languages
- **Refine** — Polish includes grammar, spelling, and punctuation fixes; combine Professional/Casual tone with Concise or Expand length. The input panel and comparisons share the same options.
- **Reply** — select a question or message and draft a ready-to-send answer, with optional reply notes. Available in the task panel, parallel comparisons, OCR actions, and the `⌥⇧P` selection shortcut. Customize its concise, polite, accurate default prompt in **Settings → Skills → Reply**.
- **Dictionary** — Eudic + macOS dictionary, with one-click "add to wordbook"
- **Read aloud (TTS)** — Apple's system voices on any input or result
- **Dictate (STT)** — live on-device speech-to-text in the input window
- **Live captions** — floating subtitle bar that transcribes mic audio in real-time, you can use anywhere
- **Screen OCR** — capture any region, OCR with Vision, then route to refine/translate/dictionary

### Skills, tools and parallel runs

Translate, Refine and Reply accept all supported input types. Custom skills can restrict attachment types and specify a minimum number of inputs.

- **Ask Richer** answers directly. Choose **Auto-select skill** to let the selected model pick one compatible skill or answer directly. Picking a skill explicitly skips routing.
- Richer, Codex, Claude Code and OpenCode decide when to inspect and use configured MCP servers. Service names are visible to the agent. Discovery can start the configured local executable or connect to a remote server. On Richer, standard Translate, Refine and Reply prompts run directly on provided content. Attached folders and edited workflows can still use planning. For tasks eligible for tools, configured servers can add a planning request even when no tool runs. Local agents see a temporary stdio server named `richer_task` through a private Unix socket. Their global settings stay unchanged.
- Review tool arguments and destination before allowing a call. Enabling **Trust read-only tools** in an individual server’s settings skips that review when the server marks a tool read-only and no folder is attached. Trust only services whose annotations you rely on. Tool results reach the selected agent. The built-in agent and CLI bridge share approval, duplicate prevention and a maximum of 24 unique MCP calls. When available, Data Copilot status checks follow the submitted run ID. Standard MCP tasks use tasks/get and tasks/result. After five minutes the app asks whether to continue waiting. Stop ends local waiting and may leave a remote job running. Stopping a task cannot undo completed calls. Richer saves tool names, status and remote run IDs with completed answers. Raw tool arguments and response payloads stay out of history. The CLI can retain its own session.
- Select a Richer skill from the menu or `/` completions with any integrated CLI. **Auto-select skill** exposes compatible enabled instructions on demand. Codex also supports its own skills through `$`.
- Both pickers default to one selection per new task. In the skill or model popover, enable multiple selection and check the options you want. Models on the same connection can run together. **Run ×4** means two skills on two models, four skills on one model, or one skill on four models. Each combination sends a separate request and may incur charges. Dictionary lookup uses its own service and remains single-select.
- Up to three combinations run concurrently. Stop, retry, copy or continue from an individual result. Continuing selects that skill and model for the next turn. Follow-ups keep each combination’s answers separate within a shared history entry. Temporary chats are excluded from Richer history. Saved comparison shortcuts are no longer active. The previous preferences remain on disk for rollback.
- Automatic selection and tool planning require a model that follows structured JSON instructions. Each step can use additional model quota.

### Selection popup

Dictionary lookup opens a compact popup. Writing shortcuts open the same task panel as Ask Richer. Disable immediate execution in Skills to attach files before running.

![Selection popup](image/selection-popup.png)
![Dictionary](image/dictionary.png)

### Default hotkeys

| Hotkey | Action |
|---|---|
| `⌥⇧T` | Translate selection (task panel) |
| `⌥⇧R` | Refine selection (task panel) |
| `⌥⇧P` | Reply to selection (task panel) |
| `⌥⇧D` | Look up selection (popup) |
| `⌥⇧S` | Capture a screen region, OCR, then pick an action |
| `⌥⇧C` | Toggle live captions |
| `⌥A` | Open Floating Window |
| Unassigned | Open Standard Window |
| `⌘P` | Search chats in the standard window |

All rebindable in *Settings → Hotkeys*.

### Reconnect after a signing change

Choose **Providers → ChatGPT → Reconnect ChatGPT**. Complete browser authorization, check the account and model, then **Save**. This creates a fresh Keychain item and retains the provider ID used by skills and comparisons. The old entry is untouched. Cancel before saving to keep the previous connection. Use **Refresh models** to update the list without running a task.

For local Release builds, put `CODE_SIGN_STYLE = Manual`, `DEVELOPMENT_TEAM = <team ID>` and `CODE_SIGN_IDENTITY = <Apple Development SHA-1 fingerprint>` on separate lines in the ignored `Config/LocalSigning.xcconfig`. Generate the Xcode project again and build Release without overriding signing on the command line. Keep the same bundle ID and app location. Use a separate distribution configuration for public releases.

### Use your ChatGPT subscription (no API key)

In the panel’s model menu, choose **Sign in with ChatGPT…**. Click **Continue with ChatGPT**, approve plan usage in your browser, select an available model, then **Save**. Comparison items can also select this provider directly.

This uses the official [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) flow and Responses API. Your account must be eligible for ChatGPT plan usage; plan and app limits apply. Credentials stay in macOS Keychain and refresh automatically. Each provider keeps its own account registration. **Sign out** clears local tokens and attempts to revoke the renewable session; you can also manage access in ChatGPT Settings. An existing OpenAI API provider still requires its own API key.

### Free LLM providers to get started

Richer supports API keys, local Ollama, and ChatGPT subscription sign-in. A few providers in the kind list offer genuinely free models:

| Provider | What's free |
|---|---|
| **Zhipu GLM** | `glm-4-flash`, `glm-4-flash-x` — free for everyone |
| **OpenRouter** | Free tier — [openrouter.ai/openrouter/free](https://openrouter.ai/openrouter/free) |
| **Ollama** (local) | Fully local, no key. Point Richer at `http://localhost:11434`. |
| **Google Gemini** (via OpenAI-compat) | Free tier on `gemini-2.0-flash`. Base URL: `https://generativelanguage.googleapis.com/v1beta/openai/` |

> Free quotas shift over time — verify on the provider's pricing page.

## Install

### Download the prebuilt release

1. Grab `Richer-x.y.z.zip` from [Releases](https://github.com/xiahouzuoxin/Richer/releases).
2. Unzip and move `Richer.app` to `/Applications`.
3. Open the app. This local preview is ad hoc signed and has not been notarized. For public distribution, use a consistent Developer ID Application identity, notarize the app and verify it on a clean Mac.

### First-run setup

1. Press **⌥A** and select a model in the input window. Typing, pasting and attaching files require no Accessibility, Screen Recording or audio access.
2. Open **Settings → Privacy** to enable only the features you need. Accessibility reads selected content, Screen Recording supports region capture, and Microphone plus Speech Recognition power dictation and captions.
3. After allowing a permission, return to Richer or click **Re-check**. If macOS asks you to restart, save your draft first. **Test for 5 seconds** uses local speech recognition only and does not save audio.
4. Optionally select several skills or models in the input window. Verify the count on Run before submitting.

### During upgrades

Keep one installed copy and quit prior versions. Debug uses `com.zuoxin.Richer.debug` for LaunchServices, preferences and permissions. Release keeps `com.zuoxin.Richer`. Both builds retain the same single-instance lock to avoid competing shortcuts. Ad hoc builds can have different signing requirements even with an unchanged bundle identifier. If a privacy entry is enabled but Richer still lacks access, verify that the entry is for the running build. Remove only the stale Richer entry and add the intended copy again. See [Apple’s instructions for resetting a single app’s access during development](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos). Richer does not reset macOS permissions automatically.

## Develop

Requires macOS 14+, Xcode 15+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate
open Richer.xcodeproj          # ⌘R to build & run
```

Release build:

```sh
xcodebuild -project Richer.xcodeproj -scheme Richer \
  -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/Richer.app /Applications/
```

ChatGPT sign-in security and streaming regression tests (offline):

```sh
tools/tests/run-chatgpt-tests.sh
```

The browser authorization flow and actual plan eligibility must be verified with your own ChatGPT account.

### Offline regression suite

After generating the project, build the Debug app and run the tests with Xcode 26.4 or later on macOS.

```sh
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
sh tools/tests/run-refine-tests.sh
sh tools/tests/run-chatgpt-tests.sh
tools/tests/run-agent-tests.sh "$PWD/build/Build/Products/Debug"
sh tools/tests/run-local-state-tests.sh "$PWD/build/Build/Products/Debug"
```

Agent tests link against the Debug app’s testable dylib and use generated local files, an in-memory history store and scripted model responses. They do not authorize a real account, send documents to a provider, or record audio.

### Local transport and performance checks

The loopback test covers streamed responses, a failed peer and cancellation. Set RICHER_SNAPSHOT to an absolute PNG path to test the native panel with Simplified Chinese resources. It writes empty, attachment, dark and skill-list snapshots using synthetic data.

~~~sh
RICHER_SNAPSHOT="$TMPDIR/Richer.png" python3 tools/tests/run-loopback-tests.py "$PWD/build/Build/Products/Debug"
~~~

The benchmark presents a real floating panel repeatedly and takes keyboard focus. Run it when you can leave the keyboard alone. Build Release first for KeyboardShortcuts and Yams. The script compiles optimized app sources with a benchmark entry point, without the production menu bar or global shortcuts.

~~~sh
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Release -derivedDataPath build ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
bash tools/tests/run-native-bench.sh "$PWD/build/Build/Products/Release"
bash tools/tests/run-native-bench.sh "$PWD/build/Build/Products/Release" --transcript
~~~

The transcript benchmark opens 180 synthetic turns including twelve 80-row tables in the standard window. It measures resize, scrolling in both directions, sustained scrolling and settled CPU usage. Each event sample includes a 16 ms yield. The results describe event-loop latency, not display frame times.

The default benchmark times 100 warm presentations, first characters, edits during scripted streaming, Escape handling and explicit cancellation through AppKit drawing and a Core Animation flush. A concurrent task reads generated images and PDFs. It also checks 50 complete window lifecycles. These timings exclude global event dispatch, display scanout, account authorization and remote inference. Measure hidden idle CPU separately on the packaged app.

Use the speech output check to synthesize English and Mandarin test phrases in memory. It does not record or play audio.

~~~sh
swiftc -parse-as-library tools/tests/SpeechOutputTests.swift -o build/SpeechOutputTests
build/SpeechOutputTests
~~~

### Project layout

```
Richer/
  App/                 # @main, AppDelegate, Coordinator
  Core/
    Input/             # hotkeys, selection capture (⌘C trick + AX fallback)
    LLM/               # protocol + streaming + per-provider adapters
    Dictionary/        # Eudic + macOS Dictionary bridge
    OCR/               # Vision wrapper
    Capture/           # screen-region grabber
    Speech/            # SFSpeechRecognizer (STT) + AVSpeechSynthesizer (TTS)
    Prompting/         # shared prompt templates
    Keychain/          # API-key storage
    Permissions/       # Accessibility / Screen Recording / Mic / Speech
  Features/
    Popup/             # selection-hotkey panel
    Agent/           # skills, materials, task planning, execution and confirmation
    InputWindow/       # input window with comparisons + dictation
    Caption/           # floating live-caption bar
    Refine/ Translate/ Dictionary/
    Screenshot/        # region picker + post-OCR action bar
    History/ Settings/
  Resources/           # Info.plist, Assets, Localizable.xcstrings, entitlements
```

## Thanks

- [**Bob**](https://bobtranslate.com/) — the original macOS translation utility this takes inspiration from.
