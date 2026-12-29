# Richer

**A lightweight, native Mac agent you can call from any app.** Press **⌥A** to ask a question where you’re working. Select a paragraph to rewrite it, paste a screenshot to explain it, or drop a project folder to explore it. When a quick question grows into a longer task, expand the same chat into a full window.

[Download for Apple silicon](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.1/Richer-0.4.1-arm64.zip) · [Download for Intel](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.1/Richer-0.4.1-x86_64.zip) · [Release notes and checksums](https://github.com/xiahouzuoxin/Richer/releases/tag/v0.4.1)

## Get started

1. **Choose your download.** Richer requires macOS 14 or later. In ** → About This Mac**, choose **Apple silicon** for an Apple M-series chip or **Intel** for an Intel processor.
2. **Install Richer.** Unzip the download, quit any older copy and move `Richer.app` to **Applications**. Open it and look for the Richer icon in the menu bar.
3. **Connect a model.** Press **⌥A** and open the model menu at the bottom. Sign in with ChatGPT, add an API key or connect to a running Ollama server. Already use Codex, Claude Code or OpenCode? Choose your installed, signed-in CLI agent instead.
4. **Try a task.** Paste a paragraph and type *Summarize this in three bullets and flag anything I need to do.* Press **Return** to send. Use **Shift-Return** for a new line.

The GitHub downloads are ad hoc signed and have no Apple notarization. macOS may block the first launch. Check the archive against its SHA-256 file on the release page. If you trust the download, review the warning in **System Settings → Privacy & Security**.

![Richer showing a CSV conversation, an inline chart and searchable chat history](image/chat.png)

## Work where you are

| What you want to do | How to do it |
| --- | --- |
| Ask about selected text | Select it in another app and press **⌥A**. Enable **Accessibility** in **Settings → Privacy** for selection capture. |
| Rewrite an email | Select the draft and press **⌥⇧R**. For a reply, select the incoming message and press **⌥⇧P**. |
| Read text from an image | Paste with **⌘V**, or press **⌥⇧S** and drag over a screen region to recognize text. |
| Analyze documents | Drop files into chat. Click an attachment to inspect it or choose pages. Richer starts with the first 10 pages, slides or sheets by default. Change this in **Settings → General → Input & output**. |
| Explore a codebase | Drop a trusted project folder and ask *Where is the retry policy defined? Cite the file and line numbers.* Richer can search and read excerpts as needed. |
| Look up current information | Ask *Find the latest release notes for Swift and link to the source.* Review tool activity and any requested permissions in the chat. |

### Take a quick task further

The floating window starts a **temporary chat** by default. Pin it to keep it in view or expand it to keep working with the same draft, attachments and running task. Expanding a temporary chat keeps it temporary. Choose **Save chat** after the first reply to add it to history.

For a saved conversation, choose **Open Standard Window** from the menu bar and press **⌘N**. Search chats and actions with **⌘K**. Click a history row and use **↑ / ↓** to browse. You can group chats by date or agent.

Send another instruction while a task runs. Richer queues follow-ups or forwards them to a compatible running agent. Closing the standard window lets work continue while Richer is running. Use the stop button to interrupt it.

### Choose an agent and combine plugins

**Richer** is the built-in agent. It uses the model you select and discovers enabled tools as needed. **Codex**, **Claude Code** and **OpenCode** use their own login, tools and sessions. Set a default in **Settings → Agents** or switch from the chat window.

- Type **/** or **$** to find plugins. CLI agents also have their own commands.
- Choose **Select multiple plugins** to apply several plugins to one input. Try **Translate** and **Refine** together for a polished translation. You get one answer from the selected agent.
- Open **Settings → Plugins** to edit prompts, assign shortcuts, import a `SKILL.md`, connect an MCP server or discover new tools. Review imported instructions and connect accounts when prompted.
- Choose **Ask** to return to automatic tool selection. A local CLI can still use a remote model.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| **⌥A** | Open a fresh floating chat |
| **⌥⇧T** | Translate the selection |
| **⌥⇧R** | Refine the selection |
| **⌥⇧P** | Draft a reply |
| **⌥⇧D** | Look up a word |
| **⌥⇧S** | Capture and look up text |
| **⌥⇧C** | Toggle live captions |
| **⌘K** | Search actions and chats in either window |

Customize global shortcuts in **Settings → Hotkeys**. You can also assign one to the standard window.

## Privacy and control

- **Permissions.** You can type, paste and attach files without enabling screen or microphone access. Writing shortcuts may use Copy when an editor cannot expose selected text. Disable **Automatically include selection** in **Settings → General** to start Ask without a selection.
- **Tools.** Fresh installs enable web search and reading, browser automation, Cua Driver and Local Shell. Helpers download on first use. **Approve for me** can approve lower-risk actions automatically. Review or disable plugins in **Settings → Plugins**. Agent access to Capture and Captions starts off.
- **Data sharing.** The chosen model and tools may receive your request, attachments and tool results. Automatic approval can send relevant context and proposed actions to the reviewing model. Temporary chats skip Richer history. Providers, CLIs and services may keep separate records.
- **History.** Saved chats are kept indefinitely by default. **Settings → General** controls retention, compressed images, file paths, tool activity and storage location. Exported `.richerhistory` backups are unencrypted. Import skips matching chat IDs.

[Connections, permissions and file limits](docs/connections.md) · [Build and test Richer](docs/development.md) · [Performance measurements](docs/performance.md)

## Thanks

[Bob](https://bobtranslate.com/) inspired Richer’s selection shortcuts.
