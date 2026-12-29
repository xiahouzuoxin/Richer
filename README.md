# Richer

A native **macOS menu bar assistant** for quick tasks and longer conversations. Select text in any app and press **⌥A** to start a temporary chat. Expand the same conversation into a standard window to work with documents, explore a repository or compare answers across models.

![Richer showing a conversation about a CSV file with an inline chart and searchable chat history](image/chat.png)

## Features

- **Two windows, one conversation** — switch between a compact floating window and a resizable, full-screen chat. Keep your draft, attachments and running task as you switch.
- **Agents** — use Richer with a model of your choice, or connect an installed Codex, Claude Code or OpenCode CLI.
- **Prompt plugins** — translate, refine, draft replies and look up words. Edit prompts, install a `SKILL.md` or assign a global shortcut to a plugin.
- **Files and folders** — paste screenshots, drop documents or attach a repository. Richer can search a folder and read excerpts on demand.
- **MCP tools** — connect services once. The agent decides when to use them and shows tool activity alongside the answer.
- **Combined plugins** — apply several plugins to the same input in one chat turn.
- **Rich answers** — read formatted text, code, tables, images and charts inline. Toggle **Source** to inspect the original response.
- **Speech and OCR** — dictate, read answers aloud, transcribe microphone audio in a floating caption bar or capture part of the screen with Apple Vision.

## Install

Requires **macOS 14 or later**.

1. Download the app from [Releases](https://github.com/xiahouzuoxin/Richer/releases) and move `Richer.app` to `/Applications`. This guide covers **0.4.1**. If the latest release is older, [build from source](#develop) to try these features.
2. Launch Richer and press **⌥A**. Open the model menu to sign in with ChatGPT, add an API key or connect to Ollama. You can also choose an installed CLI agent.
3. Type a request and press **Return**. Use **Shift-Return** for a new line. To work with selected text, enable Accessibility in **Settings → Privacy**.

Typing, pasting and attaching files work without Accessibility, Screen Recording or microphone permissions. Richer requests additional access for the features you use. When an editor does not expose the selection through Accessibility, a writing shortcut may copy it to the clipboard. Direct shortcuts verify matching text across two fresh copies in the same foreground app. A single unconfirmed copy stays in the editor for review. Check the installed version in **Settings → About App**.

## Using Richer

### Quick tasks and saved chats

Open the floating window for a fresh temporary chat. For example, select an email, press **⌥⇧P** and add a note such as *Decline politely and suggest Friday*. Use the sliders to adjust writing options for one task. To translate the latest answer, switch to **Translate**, leave the editor empty and press **Return**.

Use the expand button to keep working in the same chat. **Switching windows preserves the chat’s temporary status.** Use the pin to keep the floating window visible while working in another app. Choose **Save chat** in the header after the first reply to keep an existing temporary conversation, or **Discard temporary chat** to clear it. To start a saved conversation, choose **Open Standard Window** from the menu bar and press **⌘N**. Change the floating window default in **Settings → General → History → Start floating windows in temporary chat**. Each reply shows its agent, model (when available) and skill. Search with **⌘P**, group chats by agent or date, and right-click a conversation to rename or pin it.

You can send a follow-up while an answer streams. Richer queues messages in order and forwards compatible follow-ups to a running CLI agent. Use the stop button to interrupt a task. Closing the standard window lets it continue in the background while Richer is running.

### Plugins and models

Type **/** at the start of a message or **$** at the cursor to find enabled plugins. Combine prompt plugins with a selection of tool plugins. Only selected Richer tools are offered when you specify a tool. Select **Ask** to return to automatic tool discovery. Tool calls still use your approval settings. CLI agents keep their own commands and tools.

In **Settings → Plugins → Installed**, open a prompt plugin to edit its prompt, shortcut and input options. Translate, Refine, Reply and Dictionary can be disabled but cannot be removed. The default Eudic entry stays available in Providers. Use **Add plugin → Create prompt plugin** to start from scratch or **Install plugin from URL or file** to import instructions. Richer accepts a local file or directory, a direct HTTPS link to `SKILL.md` or a GitHub file or directory URL. Review the instructions before installing. Richer imports the instructions without running scripts from the skill package.

Choose one agent and model. Turn on **Select multiple plugins** to apply several plugins to one input and get one answer. For example, combine **Translate** and **Refine** to polish a translation, or add **Local Shell** to read a document with your approval. Choose **Dictionary** alone for a direct lookup without a model request. In multi-selection, combine it with other plugins to let the agent look up words as needed.

### Agents and providers

Choose a default in **Settings → Agents**. Change the agent or model for a single task from the composer.

| Agent | Setup |
|---|---|
| **Richer** | Sign in with ChatGPT, use Ollama or configure an API provider in **Settings → Providers**. Supported options include OpenAI, Claude, DeepSeek, Qwen, Zhipu GLM and OpenAI-compatible endpoints. |
| **Codex** | Install and sign in to the Codex CLI. Use `$` for Codex skills, `@` for workspace files and `/review` for changes. |
| **Claude Code** | Install and authenticate the Claude Code CLI. Richer streams requests and responses over standard input and output. |
| **OpenCode** | Install and configure OpenCode. Richer connects through the Agent Client Protocol (ACP). |

Local agents use their own login, tools, permissions and session support. Attach a trusted folder to set the workspace. Type `/` to see available commands or use `/cli` to open the agent in macOS Terminal. Installing a CLI locally does not guarantee local inference.

### Files, screenshots and repositories

Drag files onto the window or menu bar icon, click **＋**, paste with **⌘V** or use the camera button. Click an attachment before sending to inspect extracted text, adjust the page range or choose OCR-only input.

- **Documents** — Richer reads the first 10 pages, slides or worksheets by default. Change this in **Settings → General → Document reading**, select a range or ask to read the entire document.
- **Folders** — drop a repository and ask *Where is the retry policy defined? Cite the file and line numbers.* The built-in agent requests listings, searches and excerpts as needed.
- **Follow-ups** — attachments belong to the message that sent them. Click a submitted file to open the original with its default macOS app, or right-click to reveal it in Finder. Vision models can refer to earlier uploaded images. Richer keeps short excerpts of documents in the active conversation. Reattach a document to read it again in full. Pasted images without a file path open in a preview.

### Plugins

**Settings → Plugins → Installed → Native tools** controls which built-in tools the agent can use. Agent access to Capture and Captions is off by default. Your keyboard shortcuts work independently of agent access.

- **Capture** reads text from a screen, a single visible app window, a region you select or an attached image. Screen captures require confirmation. Only recognized text is returned by the tool.
- **Captions** can start, pause or inspect the caption bar and change the recognition language. Starting the microphone and sharing up to 800 recent characters each require confirmation. Listening continues until you pause or close the bar.
- **Dictionary** uses local macOS definitions. Adding a word to an Eudic wordbook remains a manual action.

Fresh installs enable **Search & read the web**, **Browser automation**, **Cua Driver** and **Local Shell**. Upgrades preserve your choices. Browser and desktop helpers download only when needed. **Search & read the web** uses [Parallel](https://docs.parallel.ai/integrations/agent-frameworks) for public queries and pages. Requests go to Parallel and anonymous usage has rate limits. **Browser automation** downloads a verified [agent-browser](https://github.com/vercel-labs/agent-browser) binary and can open a visible tab in your own Chrome. Background interactions use an isolated session for one site per turn. **Apple Shortcuts** exposes only the shortcuts you select.

Use **Installed** to disable or remove a plugin. Existing MCP connections and their credentials stay in place. **Add plugin** also accepts HTTPS server definitions from a local or remote mcp.json file. Manage imported skills and tool connections together under **Installed**.

**Approve for me** is on by default in **Settings → Plugins → Installed**. The current model independently reviews each proposed call against the request, recent context, target and risk. High-risk and uncertain calls need confirmation. CLI agents manage their native permissions. When they use a Richer plugin, the same setting applies and the default Richer model handles review.

**Settings → Plugins → Discover** can reinstall [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) and [Desktop Commander MCP](https://github.com/wonderwhy-er/DesktopCommanderMCP). Use **Install** once. Richer resolves apps by name and uses the attached project folder. **Access** lets you block apps or limit the target. See [connection and permission details](docs/connections.md).

In **Settings → Plugins → Add plugin**, add a trusted Streamable HTTP or stdio server. You can also paste an HTTPS MCP address into **Discover** and click **Install**. Open the installed plugin and choose **Connect** to check the connection. The badge shows the last known sign-in status. Opening settings does not contact servers or read saved credentials. For HTTP, enter a bearer token or follow **Sign in with browser** when the server offers OAuth.

Describe the task in chat. Richer and the integrated CLI agents can discover configured tools automatically. Review the destination and arguments when prompted. Some read-only operations can run automatically. Stopping a chat may leave a remote job running.

See [Connections, file limits and permissions](docs/connections.md) for provider setup, CLI behavior, tool approvals and document limits.

### Default hotkeys

| Hotkey | Action |
|---|---|
| `⌥A` | Open the floating window |
| Unassigned | Open the standard window |
| `⌥⇧T` | Translate selection |
| `⌥⇧R` | Refine selection |
| `⌥⇧P` | Draft a reply to the selection |
| `⌥⇧D` | Look up the selection |
| `⌥⇧S` | Capture a screen region and choose an OCR action |
| `⌥⇧C` | Toggle live captions |
| `⌘P` | Search chats in the active standard window |

Customize these in **Settings → Hotkeys**. Other apps keep their usual **⌘P** shortcut. In the standard window, **⇧⌘S** toggles the sidebar and **⌃⌘F** toggles full screen.

In either chat window, press **⌘K** to search available actions. Use **↑ / ↓** to choose, **Return** to run, or **Esc** to return to the draft.

**Settings → Appearance** follows macOS by default. Choose an accent, switch to a compact layout, or adjust chat text size. Captions have separate color and transparency options.

## Privacy

- **What gets sent** — pressing Run sends the request and selected material to the chosen agent or provider. A cloud model can receive document text, images, folder excerpts and tool results. Check the destination before sending.
- **What stays on this Mac** — Richer stores credentials in Keychain. Saved chats include messages, compressed input images, output images, attachment names and tool activity. Turn off **Keep compressed copies of attached images** in **Settings → General → History** to exclude them when saving. Original attachment files and raw tool responses are excluded. Answers may quote sensitive content.
- **Selection** — **Settings → General → Input & output → Automatically include selection** is on by default. Turn it off to open Ask without selected text or Finder files. Clipboard filling is a separate opt-in.
- **Chat storage** — use **Settings → General → Chat storage** to choose a parent folder on a local disk. On the next launch Richer copies your chats into a new private subfolder and keeps the previous database as a backup. Subsequent changes and deletions affect only the active copy. Use **Export chats** to make a portable, unencrypted `.richerhistory` backup. Import only trusted backups. Import preserves session IDs and skips matching chats, including ones with newer replies in the backup.
- **History** — saved chats are kept indefinitely by default. **Settings → General → History** controls retention, MCP history and local file paths. Paths are remembered by default so original files can be reopened. Temporary chats skip Richer history. Providers, CLI agents and MCP services may retain separate records.
- **Permissions** — Accessibility reads selections. Screen Recording enables region capture. Microphone and Speech Recognition support dictation and captions. Speech recognition defaults to on-device processing.

## Develop

Use Xcode with the macOS SDK and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app uses SwiftUI, AppKit, SwiftData, PDFKit, Vision, Speech and Swift Charts.

```sh
brew install xcodegen
xcodegen generate
open Richer.xcodeproj
```

Select the **Richer** scheme and press **⌘R**. Quit any other running copy first. Edit [project.yml](project.yml) and regenerate the project when adding or removing source files.

See [Development and testing](docs/development.md) for Release builds, local signing, offline regression tests and native performance checks.

## Thanks

- [**Bob**](https://bobtranslate.com/) — the macOS translation utility that inspired Richer.
