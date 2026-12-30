# Richer

**Press ⌥A anywhere on your Mac.** Richer opens a small floating window near your pointer, right over the app you’re using. Ask a question, work with selected text, or give the agent a task. Press **Esc** when you’re done.

<img src="image/floating-window.jpg" width="660" alt="Richer’s floating window with a temporary chat asking what’s new in the latest Swift release">

[Download for Apple silicon](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.1/Richer-0.4.1-arm64.zip) · [Download for Intel](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.1/Richer-0.4.1-x86_64.zip) · [Release notes and checksums](https://github.com/xiahouzuoxin/Richer/releases/tag/v0.4.1)

## From a selection to an answer

Reading an email? Select a passage and press **⌥A**. Type *What do I need to do by Friday?* and press **Return**. Richer brings the selection into the floating window. You can copy the answer or pin the window while you write back.

For common tasks, use a shortcut directly on the selection. **⌥⇧T** translates, **⌥⇧R** polishes a draft, and **⌥⇧P** drafts a reply. Enable **Accessibility** in **Settings → Privacy** to let Richer read selections.

## Get started

1. **Choose your download.** Richer requires macOS 14 or later. In **Apple menu → About This Mac**, choose **Apple silicon** for an Apple M-series chip or **Intel** for an Intel processor.
2. **Install Richer.** Unzip the download, quit any older copy and move `Richer.app` to **Applications**. Open it and look for the Richer icon in the menu bar.
3. **Connect a model.** Press **⌥A** and open the model menu at the bottom. Sign in with ChatGPT, add an API key or connect to a running Ollama server. Already use Codex, Claude Code or OpenCode? Choose your installed, signed-in CLI agent instead.
4. **Ask your first question.** Type *What’s new in the latest Swift release?* and press **Return**. Try **Shift-Return** for a new line. When the answer is ready, press **Esc** to hide the window.

The GitHub downloads are ad hoc signed and have no Apple notarization. macOS may block the first launch. Check the archive against its SHA-256 file on the release page. If you trust the download, review the warning in **System Settings → Privacy & Security**.

## More you can do in the floating window

| Task | Try it |
| --- | --- |
| Explain a screenshot | Paste it with **⌘V** and ask *What does this error mean?* For quick text extraction, press **⌥⇧S** and drag over a region. |
| Check a document | Drop a PDF and ask *When does this agreement renew? Show me the clause.* Click the attachment to choose pages. The default is 10 pages, slides or sheets per file. |
| Explore a codebase | Drop a trusted folder and ask *Where is the retry policy defined? Cite the file and line numbers.* Richer searches and reads excerpts as needed. |
| Research a question | Ask for sources and follow up in the same window. Review tool activity and approve actions in the chat when prompted. |

### Choose an agent and a plugin

**Richer** is the built-in agent. It uses the model you select and discovers enabled tools as needed. **Codex**, **Claude Code** and **OpenCode** use their own login, tools and sessions. Set a default in **Settings → Agents** or switch from the chat window.

- Type **/** or **$** to find plugins. CLI agents also have their own commands.
- Choose one plugin to guide the request. Selecting another replaces it. In **Ask**, the agent can use several enabled tools as needed.
- Open **Settings → Plugins** to edit prompts, assign shortcuts, import a `SKILL.md`, connect an MCP server or discover new tools. Review imported instructions and connect accounts when prompted.
- Choose **Ask** to return to automatic tool selection. A local CLI can still use a remote model.

### Live captions and screenshots

Choose **+ → Start live captions** or press **⌥⇧C** to caption microphone audio. Hover over the bar to select the spoken language and microphone while paused. On macOS 15 or later, choose a translation language to see short phrases translated on your Mac. Apple may ask you to download language packs. Switch between bilingual text, translation only and the original. Captions sit above the composer while chat is open. **Send with message** is on by default in both docked and floating modes. Sending a message attaches up to 800 characters of the latest original speech as text. Turn it off in the chat or caption bar to stop including captions. Drag the top handle onto the desktop or click the expand button to float them. Click the inward arrows to dock again. Closing or minimizing chat floats the live bar. Use **×** to stop listening.

Use **+ → Attach screenshot** to select a region. In **Ask**, try “Capture the top-right quarter of my screen” or “Read the current window.” Richer can target these directly without asking you to draw a rectangle. Review the requested scope before sharing a screenshot, recognized text or recent speech. Ending captions clears the live buffer. Text already inserted into a chat follows that chat’s history settings.

### When you need more room

The floating window starts a **temporary chat** by default. Click **Save chat** after the first reply to keep it. The expand button opens the same task in a standard window with your draft, attachments and running work intact. The chat stays temporary until you save it.

Press **⌘K** in either window to find actions or saved chats. For longer conversations, browse history with **↑ / ↓** in the standard window’s sidebar.

![Richer’s standard window with the Ask plugin, a weekly traffic chart from visits.csv, and sample chats in the sidebar](image/standard-window.png)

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
- **Tools.** Fresh installs enable web search and reading, browser automation, Cua Driver and Local Shell. Helpers download on first use. **Approve for me** can approve lower-risk actions automatically. Review or disable plugins in **Settings → Plugins**. Capture and Captions are available by default. Turn off **Allow agent access** for either plugin to keep only its manual controls.
- **Data sharing.** The chosen model and tools may receive your request, attachments and tool results. Automatic approval can send relevant context and proposed actions to the reviewing model. Temporary chats skip Richer history. Providers, CLIs and services may keep separate records.
- **History.** Saved chats are kept indefinitely by default. **Settings → General** controls retention, compressed images, file paths, tool activity and storage location. Exported `.richerhistory` backups are unencrypted. Import skips matching chat IDs.

[Connections, permissions and file limits](docs/connections.md) · [Build and test Richer](docs/development.md) · [Performance measurements](docs/performance.md)

## Thanks

[Bob](https://bobtranslate.com/) inspired Richer’s selection shortcuts.
