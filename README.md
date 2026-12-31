# Richer

**A native macOS agent one shortcut away.** Press **⌥A** to open a floating chat near your pointer. Ask about selected text, drop in a document or give Richer a task that takes several tools. Pin the window while you work, or press **Esc** to put it away.

<img src="image/floating-window.jpg" width="660" alt="Richer’s floating window with a temporary chat asking what’s new in the latest Swift release">

**Stable release 0.4.2** · [Apple silicon](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.2/Richer-0.4.2-arm64.zip) · [Intel](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.2/Richer-0.4.2-x86_64.zip) · [Release notes and checksums](https://github.com/xiahouzuoxin/Richer/releases/tag/v0.4.2)

## Get started

1. **Install on macOS 14 or later.** Check **Apple menu → About This Mac** for your chip. Unzip the matching download, quit any older copy and move `Richer.app` to **Applications**. Open it and look for the menu bar icon.
2. **Choose an agent.** In **Settings → Providers**, sign in with ChatGPT, add an API key or connect to Ollama. Choose your model in **Settings → Agents → Richer**. Or select an installed, signed-in CLI agent under **Agents**.
3. **Try a selection.** Enable **Accessibility** in **Settings → Privacy**. Select part of an email, press **⌥A**, type *What do I need to do by Friday?* and press **Return**. Use **Shift-Return** for a new line.

GitHub builds are ad hoc signed and not notarized by Apple. Check the archive against the SHA-256 checksum on the release page. If macOS blocks first launch, review the warning in **System Settings → Privacy & Security**.

## Work in the floating window

| Start with | What you can do |
| --- | --- |
| Selected text | Translate, refine or look up a word without switching apps. Choose **Reply** to draft a response and add a note about tone or intent. |
| An image or screenshot | Paste with **⌘V**, capture a region with **⌥⇧S** for OCR, or ask Richer to capture a particular window and explain an error. |
| A document | Drop in a PDF, presentation or spreadsheet. Ask *When does this agreement renew? Quote the clause.* Click the attachment to choose a range or read the full file. |
| A project folder | Drop in a trusted folder and ask *Where is the retry policy defined?* Richer searches and reads relevant excerpts on demand. |
| A question about the web | Ask Richer to compare sources, follow links or work through a page in an isolated browser. Expand **Tool activity** to check the steps. |
| Your voice | Dictate a message, listen to a reply or turn live speech into bilingual captions. |

Answers stream into the chat. Read formatted text, tables, code, equations, images and supported SVG or Mermaid flowcharts. Switch to source view to copy the original output. [Rendering support and limits](docs/markdown-kit.md)

### Models and plugins

**Richer** uses your selected model and discovers tools as needed. **Codex**, **Claude Code** and **OpenCode** use their own credentials, tools and session handling. Switch agents in the chat or send a follow-up while work is in progress.

- **Tune a chat.** Adjust ChatGPT reasoning effort or DeepSeek thinking mode and effort beside a supported model. Choose **Default settings** to follow the agent again. Set your preferred response style in **Settings → Agents → Richer**.
- **Guide a task.** Type **/** or **$** to choose one plugin. Return to **Ask** to let Richer combine enabled tools. In a workspace, **@** also finds files.
- **Reference another chat.** Type **@** and part of a title or message, or right-click a saved chat and choose **Reference in new chat**. Remove the chip before sending to cancel. The selected agent can read linked messages on demand for this request. Links inside a chat are never followed automatically.
- **Extend Richer.** In **Settings → Plugins**, edit prompts, create plugins, import a `SKILL.md` from a file or URL, or connect an MCP server. Integrated CLI agents can also use Richer plugins.

### Default plugins

A fresh install includes the following plugins. Upgrades keep your existing choices.

| Plugin | What it does |
| --- | --- |
| Translate · Refine · Reply | Translate a selection, polish text or draft a response. Edit the prompts in Settings. |
| Richer | Read saved chats, running task status, plugin names and agent information. Control access in **Settings → Plugins → Richer**. Stored images and live caption reads are off by default. |
| Dictionary | Look up a word without leaving the current app. |
| Capture | Take a screenshot or extract text from an image with OCR. |
| Captions | Show live speech, translate segments and attach recent text to a message. |
| Search & read the web | Search public sources and read pages through Parallel. |
| Browser automation | Open visible Chrome tabs or interact with a site in an isolated session. Requires Google Chrome. |
| Cua Driver | Open apps, inspect windows and interact with controls. Requires Accessibility access. |
| Local Shell | Run sandboxed commands, search files and read documents. Changes to your files require confirmation. |

Browser and desktop helpers download on first use. Enabling a plugin does not grant macOS permissions. Add **Apple Shortcuts**, **Desktop Commander MCP** or your own MCP connections under **Settings → Plugins**.

### Live captions

Press **⌥⇧C** or choose **+ → Start live captions**. Drag the handle to float captions above another app. Click the inward arrows to dock them. On macOS 15 or later, select a language for on-device translation in short segments.

**Send with message** is on by default, even when the bar floats independently. It adds up to 800 characters of recent original speech to your next message. Turn it off to keep captions out of the chat. Click **×** to stop listening and clear the live buffer.

## Keep a conversation going

Both windows save new chats by default. Enable **Start new chats in temporary mode** in **Settings → General** to change this. In the standard sidebar, open **Temporary chats** to resume a chat or right-click to save or discard it. Richer keeps the five most recently used completed temporary chats in memory. Set **Temporary chat limit** in **Settings → General → History** to any number from 1 to 20. Running tasks, pending approvals, queued messages and drafts are exempt. The open chat is protected. All unsaved temporary chats disappear when Richer quits. Expand into the standard window for more room. Your draft, attachments and running task come with you, and expanding alone does not save a temporary chat.

![Richer’s standard window showing a weekly traffic chart from visits.csv and sample chats in the sidebar](image/standard-window.png)

Search saved chats, pin important conversations and use **↑ / ↓** to move through the sidebar. **⌘K** finds actions and chats in either window. Use **⌘F** to find text in the current chat. Compact layout is on by default. Adjust spacing, theme and text size in **Settings → Appearance**.

## Global shortcuts

| Shortcut | Action |
| --- | --- |
| **⌥A** | Open a fresh floating chat |
| **⌥⇧T** | Translate the selection |
| **⌥⇧R** | Refine the selection |
| **⌥⇧D** | Look up a word |
| **⌥⇧S** | Capture and look up text |
| **⌥⇧C** | Toggle live captions |

Customize these in **Settings → Hotkeys**. You can also assign shortcuts to Reply and the standard window.

## Privacy and control

- **Input.** Type or paste without granting Accessibility. Selection shortcuts may use Copy. Disable **Automatically include selection** in **Settings → General** to open Ask with an empty draft.
- **Actions.** **Approve for me** can approve lower-risk actions. Review other requests in chat and control agent access in **Settings → Plugins**.
- **Sharing.** The chosen model and tools may receive your requests, attachments and tool results. Automatic approval can send relevant context and proposed actions to the reviewing model. Temporary chats skip Richer history. Providers and CLI agents may keep separate records.
- **Storage.** Saved chats stay on your Mac indefinitely by default. **Settings → General** controls retention, compressed images, file paths, tool activity and storage location. You can export and import unencrypted `.richerhistory` backups. Import skips matching chat IDs.

[Connections, permissions and file limits](docs/connections.md) · [Build and test](docs/development.md) · [Performance measurements](docs/performance-0.4.2.md)

## Thanks

[Bob](https://bobtranslate.com/) inspired Richer’s selection shortcuts.
