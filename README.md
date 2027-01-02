# Richer

**A lightweight macOS agent, one shortcut away.** Stay in the app where you’re working. Select a paragraph, press **⌥A** and ask for a clearer version. A floating chat opens near your pointer. Press **Esc** to put it away, or expand it into the standard window to keep working.

Richer uses the same conversation in both windows. Start with a quick question, add files when you need more context and let the agent use tools as the task grows. You choose which tools are available and can review requests for access in the chat.

<img src="image/floating-window.jpg" width="660" alt="Richer’s floating window with a temporary chat asking what’s new in the latest Swift release">

**Stable release 0.4.6** · [Apple silicon](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.6/Richer-0.4.6-arm64.zip) · [Intel](https://github.com/xiahouzuoxin/Richer/releases/download/v0.4.6/Richer-0.4.6-x86_64.zip) · [Release notes and checksums](https://github.com/xiahouzuoxin/Richer/releases/tag/v0.4.6)

## Get started

1. **Install on macOS 14 or later.** Check **Apple menu → About This Mac** for your chip. Unzip the matching download, quit any older copy and move `Richer.app` to **Applications**. Open it and look for the menu bar icon.
2. **Choose an agent.** In **Settings → Providers**, sign in with ChatGPT, add an API key or connect to Ollama. Choose your model in **Settings → Agents → Richer**. Or select an installed, signed-in CLI agent under **Agents**.
3. **Try a selection.** Enable **Accessibility** in **Settings → Privacy**. Select part of an email, press **⌥A**, type *What do I need to do by Friday?* and press **Return**. Use **Shift-Return** for a new line.

The release archives use an Apple Development signature and are not notarized by Apple. Check the archive against the SHA-256 checksum on the release page. If macOS blocks first launch, review the warning in **System Settings → Privacy & Security**.

## Work in the floating window

| Start with | What you can do |
| --- | --- |
| Selected text | Translate, refine or look up a word without switching apps. |
| An image or screenshot | Paste with **⌘V** or capture a region with **⌥⇧S**. Ask attaches the screenshot. Text actions run local OCR on demand. If recognition fails, Translate and Refine use the screenshot automatically on vision connections. Copy puts the screenshot on the clipboard without OCR. Dictionary requires text. Earlier image opt-outs remain text-only. |
| A document | Drop in a PDF, presentation or spreadsheet. Ask *When does this agreement renew? Quote the clause.* Click the attachment to choose a range or read the full file. |
| A project folder | Drop in a trusted folder and ask *Where is the retry policy defined?* Richer searches and reads relevant excerpts on demand. |
| A question about the web | Ask Richer to compare sources, follow links or work through a page in an isolated browser. Expand **Tool activity** to check the steps. |
| Your voice | Dictate a message, listen to a reply or turn live speech into bilingual captions. |

Answers stream into the chat. Read formatted text, tables, code, equations, images and supported SVG or Mermaid flowcharts. Switch to source view to copy the original output. [Rendering support and limits](docs/markdown-kit.md)

### Live captions

Press **⌥⇧C** or choose **+ → Start live captions**. Drag the handle to float captions above another app. Click the inward arrows to dock them. On macOS 15 or later, select a language for on-device translation in short segments.

**Send with message** is on by default, even when the bar floats independently. It adds up to 800 characters of recent original speech to your next message. Turn it off to keep captions out of the chat. Click **×** to stop listening and clear the live buffer.

## Keep a conversation going

Expand the floating chat into the standard window to work with the sidebar. Your draft, attachments and running task come with you.

- **Pick up where you left off.** Search saved chats, pin important ones and use **↑ / ↓** to move through the sidebar. **⌘K** finds actions and chats in either window. **⌘F** searches the current chat.
- **Change direction.** Press **Stop**, then add your next message. Richer keeps your question and any partial reply in the conversation. Stopping cannot undo actions a tool has already taken.
- **Manage attachments.** Open the paperclip beside the chat title, or right-click a sent attachment and choose **Remove from context**. This excludes it from future Richer requests. The original file and previous messages stay intact. CLI agents may retain their own history.
- **Step away.** Enable **Task notifications** in **Settings → General** for completed tasks and approval requests in chats you aren’t viewing. Click a notification to return to the chat. You still review any pending action there.

![Richer’s standard window showing a weekly traffic chart from visits.csv and sample chats in the sidebar](image/standard-window.png)

### Share a conversation

In a saved chat, open a reply’s **…** menu or press **⌘K**. Choose the messages to include and edit the copy without changing the original. Copy Markdown for a document or save a standalone HTML page to preserve tables, code and equations offline. Attachments stay out of the export. Check the selected text for private details before sharing.

### Temporary chats

Both windows save new chats by default. Enable **Start new chats in temporary mode** in **Settings → General** to change this. Reopen a chat under **Temporary chats** in the standard sidebar, or right-click to save or discard it. Expanding a floating window keeps its temporary status.

Richer keeps the five most recent completed temporary chats in memory. Change **Temporary chat limit** under **Settings → General → History** (1–20). The open chat, running tasks, pending approvals, queued messages and unsent drafts are protected. Quitting Richer clears all unsaved temporary chats.

### Appearance and usage

- **Settings → Appearance** offers Porcelain, Graphite, Linen and Mist. **Glass effect** is off by default. Linen stays solid. Chat text follows the interface size until you adjust it. Use **⌘+** or **⌘−** in either chat window to resize the text and **⌘0** to match the interface again.
- **Settings → Usage** shows active days, completed tasks and reported tokens over the last 365 days. Switch the heatmap between tasks and tokens. Hover over a day for its totals. Each newly saved, completed reply counts once. Temporary chats are excluded. Some providers and CLI agents omit token counts.
- To ask *How many tokens did I use this week?*, check **Settings → Plugins → Richer → Usage**. This permission gives agents access to aggregate counts. You can reset the counters in **Usage** without deleting chats.

## Schedule a task

Open **Scheduled → Add** in the standard window or type `/schedule` in a chat. With the Richer plugin’s **Scheduled** access enabled, try *Every weekday at 9 AM, summarize the latest Swift release notes.* Review the request, model, time and delivery setting before approving. Use the task card to edit the schedule or open its run history.

Each schedule keeps one chat for its results. Runs start fresh by default. Turn on **Use previous results** to share excerpts from the last 1–10 successful runs with the selected agent. Tell it how to use them, for example *Compare today’s numbers with the previous report* or *Choose a story different from the recent titles and put its title first*.

Keep Richer running, saved history enabled and the Mac awake. **Run once if missed** catches up at most once. For recurring tasks the latest missed run must be within the past hour.

## Check in from Telegram

Create a dedicated bot with [BotFather](https://t.me/BotFather). Enter its token in **Settings → Messaging**, send the pairing code to the bot privately, then check the account ID on your Mac before confirming. **Pair only an account you trust.** It can read and continue saved chats, stop tasks and approve individual tool requests. Temporary chats stay private.

| On your phone | What happens |
| --- | --- |
| Send a message | Start a task or continue the current conversation. Use `/new` to start fresh. |
| `/chats` | Browse recent chats, read results or continue an earlier conversation. |
| `/tasks` | Check running tasks, review an approval or stop a run. |
| `/schedule` | List schedules shared with this account. Add a request to propose a new schedule. |

Ordinary Mac chats send only approval requests still pending after 30 seconds. Telegram tasks send approvals immediately and return results. Each schedule has its own Telegram switch. [Pairing, notification rules and scheduling limits](docs/schedules-and-telegram.md)

## Models and plugins

**Richer** uses your selected model and discovers tools as needed. **Codex**, **Claude Code** and **OpenCode** use their own credentials, tools and session handling. Switch agents in the chat or send a follow-up while work is in progress.

- **Choose an agent for one message.** At the start of a Mac message or after whitespace, type `@Codex`, `@Claude`, `@OpenCode` or `@Richer`. The agent receives the same conversation context as when selected in the picker. The picker stays on your usual agent for the next turn.
- **Tune a chat.** Adjust ChatGPT reasoning effort or DeepSeek thinking mode and effort beside a supported model. Choose **Default settings** to follow the agent again. Set your preferred response style in **Settings → Agents → Richer**.
- **Guide a task.** Type **/** or **$** to choose one plugin. Return to **Ask** to let Richer combine enabled tools. In a workspace, **@** also finds files.
- **Reference another chat.** Type **@** and part of a title or message, or right-click a saved chat and choose **Reference in new chat**. Delete the highlighted mention before sending to remove the reference. The selected agent can read linked messages on demand for this request. Links inside a chat are never followed automatically.
- **Extend Richer.** In **Settings → Plugins**, edit prompts, create plugins, import a `SKILL.md` from a file or URL, or connect an MCP server. Integrated CLI agents can also use Richer plugins.

### Default plugins

A fresh install includes the following plugins. Manage prompt-based actions in **Settings → Plugins → Skills**.

| Plugin | What it does |
| --- | --- |
| Translate · Refine | Translate a selection or polish text. Edit your Skills in Settings → Plugins. |
| Richer | Manage schedules, find saved chats and their sources, check running tasks and see usage totals, available plugins and models. Control access in **Settings → Plugins → Richer**. Stored images and live caption reads are off by default. |
| Dictionary | Look up a word without leaving the current app. |
| Capture | Take a screenshot or extract text from an image with OCR. |
| Captions | Show live speech, translate segments and attach recent text to a message. |
| Search & read the web | Search public sources and read pages through Parallel. |
| Browser automation | Open visible Chrome tabs or interact with a site in an isolated session. Requires Google Chrome. |
| Cua Driver | Open apps, inspect windows and interact with controls. Requires Accessibility access. |
| Local Shell | Run sandboxed commands, search files and read documents. Changes to your files require confirmation. |

Browser and desktop helpers download on first use. Enabling a plugin does not grant macOS permissions. Add **Apple Shortcuts**, **Desktop Commander MCP** or your own MCP connections under **Settings → Plugins**.

## Global shortcuts

| Shortcut | Action |
| --- | --- |
| **⌥A** | Open a fresh floating chat |
| **⌥⇧T** | Translate the selection |
| **⌥⇧R** | Refine the selection |
| **⌥⇧D** | Look up a word |
| **⌥⇧S** | Preview a screenshot and choose an action |
| **⌥⇧C** | Toggle live captions |

Customize these in **Settings → Hotkeys**. You can also assign a shortcut to the standard window.

## Privacy and control

- **Input.** Type or paste without granting Accessibility. Selection shortcuts may use Copy. Disable **Automatically include selection** in **Settings → General** to open Ask with an empty draft.
- **Actions.** **Approve for me** can approve lower-risk actions. Review other requests in chat and control agent access in **Settings → Plugins**.
- **Telegram.** The bot token is kept in Keychain. Messages, results and approval details sent to Telegram pass through its infrastructure. Disconnecting does not remove messages already delivered.
- **Sharing.** The chosen model and tools may receive your requests, attachments and tool results. Automatic approval can send relevant context and proposed actions to the reviewing model. Temporary chats skip Richer history. Providers and CLI agents may keep separate records.
- **Storage.** Saved chats stay on your Mac indefinitely by default. **Settings → General** controls retention, compressed images, file paths, tool activity and storage location. You can export and import unencrypted `.richerhistory` backups. Import skips matching chat IDs.

[Connections, permissions and file limits](docs/connections.md) · [Build and test](docs/development.md) · [0.4.2 performance baseline](docs/performance-0.4.2.md)

## Thanks

[Bob](https://bobtranslate.com/) inspired Richer’s selection shortcuts. Offline HTML export uses [markdown-it](Richer/Resources/markdown-it-LICENSE.txt) and [KaTeX](Richer/Resources/katex-LICENSE.txt).
