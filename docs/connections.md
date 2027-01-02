# Connections, file limits and permissions

[Back to Richer](../README.md)

## Models and accounts

Manage accounts and refresh model lists in **Settings → Providers**. Set the default connection, model and response style in **Settings → Agents → Richer**. Reasoning controls are saved separately for each supported model and connection.

In either chat window, choose a model and use the adjacent menu to override reasoning effort for ChatGPT or thinking mode and effort for DeepSeek. Overrides follow that conversation and model. Choose **Default settings** to resume following the agent. Switching models does not change the defaults.

- **ChatGPT** — choose **Sign in with ChatGPT**, finish browser authorization and save. Plan eligibility and available models depend on the account. **Refresh models** requests the list without sending the draft. A ChatGPT login and an OpenAI API key are separate connections.
- **API providers** — enter the API key and check the endpoint before saving. Use **Test connection** to request model information. You can enter a model ID manually if the endpoint does not list it.
- **Ollama** — start Ollama with a model installed and connect to `http://localhost:11434`. A remote Ollama URL sends data to that host.

Editing a label or model leaves the Keychain entry alone. An empty key field keeps the existing key for the same endpoint. If a signing change breaks access, choose **Providers → ChatGPT → Reconnect ChatGPT**, authorize in the browser, check the model and save. This creates a new Keychain entry while retaining the provider ID.

## Local agents

Choose **Settings → Agents** to see detected programs and set a default. Discovery checks executable names and installation locations. It does not validate logins. Richer integrates Codex, Claude Code and OpenCode. Other detected programs may appear in Settings without being selectable.

| Agent | Transport | Session behavior |
|---|---|---|
| Codex | `codex app-server` over stdio | Ordinary chats can resume by thread ID. Temporary chats and folder grants use ephemeral execution. |
| Claude Code | Streaming JSON over stdio | Richer requests no session persistence. |
| OpenCode | Agent Client Protocol | OpenCode can keep its own sessions. |

Each agent runs on demand and uses its own credentials. Attach a trusted folder to set the working directory. Codex starts read-only by default. **Allow workspace edits** permits writes under its workspace policy. A workspace is not a general read boundary. CLIs may load project instructions, run hooks or contact third-party tools.

Type `@` to search workspace files or `/` to see supported commands. Use `/cli` for an interactive session in Terminal. Terminal uses the CLI’s own tools and permissions. Richer does not pass the draft as shell code or carry its temporary MCP connection into Terminal.

In a saved conversation Richer binds each CLI to its own thread or session ID. Returning to that agent sends only intervening turns. A temporary chat or explicit folder grant uses separate context. CLI tools can keep independent records. For vision requests Richer includes recent uploads within the eight-image limit, skips OCR-only uploads and never reopens local files automatically.

During a run, Richer can forward text through Codex steering, Claude Code streaming input or OpenCode ACP. Support depends on the installed CLI. Recover unconfirmed text from the queue before resending.

## Plugins

Open **Settings → Plugins → Add plugin** to create a prompt plugin or import instructions from a URL or file. Select its name in **Installed** to edit, reorder, test or assign a shortcut. Existing skill and server IDs, shortcuts and credentials stay in place.

Type **/** or **$** to choose a plugin. Each choice replaces the previous selection. Selecting a tool plugin limits Richer to that connection. Choose **Ask** to let the agent use multiple enabled tools as needed. This selection grants no permissions. Attached files and the CLI’s own tools retain their separate controls.

Richer imports the name, description, compatibility information and Markdown instructions from an [Agent Skills](https://agentskills.io/specification) file. The import limit is 96 KB of UTF-8 text. Installation takes a snapshot. Companion scripts, automatic updates and permissions are excluded.

The built-in Capture, Captions and Dictionary tools run inside Richer. Capture and Captions are available to agents by default. Existing opt-outs are preserved. Disable each independently under **Settings → Plugins**. Enabling discovery does not start recording or grant permission to share data. Agents discover their capabilities through the same catalog and review flow as other plugins. No additional MCP server or credentials are required. OCR uses Richer’s short-lived helper. System privacy permissions are still required for screen capture and microphone use. Ask for the current non-Richer window, a named app window or an area of the primary display. Review the target before capture. If the window is ambiguous, select a region manually. Captions only exposes its current text buffer and does not archive a meeting.

Under **Settings → Plugins → Add plugin → Add MCP server**, choose a name that describes the service. Agents see service names and can inspect tools as needed. Discovery may start an executable or contact the server. The temporary `richer_task` bridge gives integrated CLI agents access to Richer skills and tools without changing their global configuration.

- **Streamable HTTP** accepts HTTPS or loopback HTTP with JSON and SSE responses. Richer rejects HTTP redirects and query strings in custom MCP URLs. The built-in Parallel connection uses a fixed list of search and fetch tools. Enter a bearer token or use **Installed → your plugin → Connect** to discover browser authorization.
- **OAuth** uses PKCE with S256. If the server requires preregistration, enter the public client ID under **Edit → OAuth**. Allow a dynamic port for `http://127.0.0.1:{port}/auth/callback`. Resource metadata must share the MCP origin. Authorization, registration and token endpoints must share the issuer origin. Verify the issuer and scopes before approving. Tokens are stored in Keychain.
- **stdio** starts the executable under your account. Enter an absolute path and one argument per line. Arguments are stored as plain text. Keep credentials out of them.

Richer supports MCP tool discovery and calls. Testing a tool directly in Settings can change external state.

**Approve for me** in **Plugins → Installed** uses a separate request to the current model without tools, images or raw attachment contents. It reviews the current request, recent user messages and tool activity, target, arguments and destination. Tool arguments can contain private text. This adds latency and model usage. The reviewer can be wrong. Use manual mode for sensitive work. Turning off automatic approval or setting a connection to always ask requires manual approval. One approval can cover status checks for the same job.

The same review applies to browser, desktop and custom plugin calls. Only explicit low-risk or narrowly reversible verdicts proceed. Missing context, unknown controls, high risk, invalid replies, unavailable reviewers and timeouts require confirmation. When a CLI calls a Richer plugin, the default Richer model receives the review payload. If no eligible model is available, Richer asks you. macOS permissions and CLI-native approvals stay separate. Richer forwards native prompts that require your decision.

Richer checks local restrictions and task grants before asking the reviewer. **TASK** allows the current action and a specific read for this task only. **Allow read for this task** offers the same option when a verified read needs manual approval. **Allow once** never creates a grant. The scope must be verifiable by the host. A server’s read-only hint alone cannot qualify. Turning off automatic approvals or choosing **Always ask** bypasses reuse.

For example, when an app has one visible window, the reviewer can authorize listing windows and inspecting that exact window together. Reads are bound to the connection, task, user request, skill, reviewer, destination, privacy context, exact arguments and local target identity. The executor can retain up to eight exact read grants across verified task reads on one connection. A scope change for the same call, failed operation, write or end of the task invalidates earlier grants. The task’s normal call limit still applies. New writes always need separate review.

**VERIFY** can authorize one exact readback immediately after a successful operation. The next call must match, even if generation took several seconds. Neither task grants nor single readbacks have a wall-clock timeout. **POLL** remains limited to four consecutive identical observations in 15 seconds. None of these grants are saved in chat history.

Approval diagnostics record elapsed time and scoped reuse. ChatGPT also reports input, output and cached input token counts when available. These diagnostics exclude requests, tool arguments and replies.

Opening a visible page hands the URL to your own Google Chrome. Your existing browser profile and normal history apply. Richer does not read the resulting tab. Background automation uses a separate profile that closes after the turn.

### Richer resources

Under **Settings → Plugins → Richer**, choose which local resources agents may access. The built-in agent uses these tools in process. Integrated CLI agents use the task’s private bridge. Richer does not expose a public MCP endpoint.

- **Scheduled** allows listing schedules and proposing changes. Creating, editing, deleting or starting a run requires confirmation. [Schedules and Telegram](schedules-and-telegram.md) explains pairing and remote access.
- Type **@** and select a saved chat to reference it. Search results can link back to their source. The current chat and unsaved temporary chats are excluded. Reading a conversation does not automatically follow nested references or open files.
- **Usage** lets an agent request local totals for up to 365 days. The tool returns counts of saved tasks, active days, model requests and reported tokens. It does not return prompts, filenames or account details. Customized access lists keep their existing permissions after an upgrade.
- The dashboard stores local daily counts separately from chat history. A stopped reply stays in context but does not count as a completed task. Reset the counts in **Settings → Usage**. The totals only reflect reported usage and may differ from provider billing.

### Local Shell and documents

Fresh installs include **Local Shell**. System queries need no user folder. Attach a folder or review the proposed path in chat. Pick a narrow scope such as Desktop or a project, since commands can read files in it and return output to the selected model. Whole-home access and network access are unavailable. Use a task like “Find the receipt PDFs in this folder and total the amounts.”

Richer advertises the plugin without starting a process. Read-only Bash commands use **Approve for me**. New files default to a private temporary directory. Use **Show temporary folder in Finder** to keep a copy before macOS removes it. Writes to user folders always require explicit confirmation and can change or delete files in that folder. Only approve commands you understand. Each invocation starts afresh in the same folder with a minimal environment. System tools and installed Apple Command Line Tools are available. Login scripts, user packages and background sessions are excluded. Commands have a 30-second deadline and 16 KiB combined output limit. The host requires the macOS Seatbelt sandbox and never retries without it.

Local Shell also provides `read_documents`. It accepts one to eight paths and an optional page range. Relative paths resolve inside the same task folder as commands. **Approve for me** reviews scoped reads. Without a selected folder, reading exact home paths requires manual confirmation. Review the filenames and recipient before allowing access. Richer shares the attachment parser for PDF, Office and OCR. The default page setting applies unless a page range is supplied. Long results are excerpted. Links, undownloaded cloud placeholders and files over 20 MB are excluded.

Existing Local documents and Local Shell installations merge on first launch. The enabled capabilities carry over. Choose **Plugins → Local Shell → Local tools** to change them. Turning the plugin off leaves direct attachments available.

### Optional desktop plugins

Fresh installs enable Cua Driver. Install Desktop Commander separately through **Discover**. Richer reuses a verified Cua installation or its managed Commander runtime. Otherwise it downloads a private copy under Richer’s Application Support folder. Cua uses a checksum-pinned release and macOS signature verification. Desktop Commander uses a pinned npm archive and private Node runtime. npm resolves dependencies with lifecycle scripts disabled. No shell profile edits or system-wide installs. Use **Access → Advanced** to restrict the target or override the executable. The catalog uses local descriptions. The first approved action starts the stdio connection. Entry points and Node are checked by SHA-256. These checks do not sandbox third-party code. Connect only trusted programs.

- **Cua Driver** uses `cua-driver mcp --legacy-mcp --text-only --direct`. Grant Accessibility to Richer. The agent can open and switch between apps by name or bundle ID. Switching invalidates prior controls. **Access** can block specific apps. Window IDs are checked against the selected app. The integration requests accessibility trees without screenshots and allows clicks and field replacements with tokens from the latest window snapshot.
- **Desktop Commander MCP** uses the installed `desktop-commander` entry and Node.js. Attach a project or approve a specific project path in chat. Tools list one directory level, read up to 250 lines, or replace one matching block in an existing file. Use project-relative paths. Shell, arbitrary processes and server configuration tools are excluded.

**Skip plugin** declines that connection for the rest of the turn. **Stop** cancels the task. Removing a managed plugin deletes its private installation. Externally installed software stays in place.

The built-in loop allows up to 24 decisions. The tool executor limits unique calls to 24 and rejects duplicate submissions. Supported asynchronous jobs are polled by ID. After five minutes Richer asks whether to keep waiting. Tool activity in saved chats can include the tool name, status and run ID.

## Attachments

| Input | How Richer reads it |
|---|---|
| Text, code, logs, CSV, JSON | Content detection works without a file extension. Text with no explicit page breaks is split into logical pages of 4,000 characters. |
| PDF | Uses embedded text where available and Vision OCR for scanned pages. |
| Images and screenshots | Ask uses the image on vision connections. Text-only connections use local OCR. Translate and Refine try OCR first and can send the image when no text is recognized. Prior image-sharing opt-outs are respected. Image file previews are limited to 2,048 pixels on the longest side. |
| DOCX, XLSX, PPTX, OpenDocument | Reads selected XML parts in memory. Sheets and slides count as pages. Hidden cells or slides can be included. Macros are never run. |
| RTF and binary property lists | Extracts text locally. |
| Folder or repository | The built-in agent requests listings, literal searches and numbered text excerpts on demand. |

The initial document limit is 10 pages. Choose **Unlimited** in **General → Document reading** or ask to read the entire document. An explicit page range takes priority. Large text documents may require multiple reviewed requests with cumulative notes. Verify exact wording against the original.

A submission accepts up to 8 items, 20 MiB per file and 50 MiB combined. Office XML extraction is limited to 32 MiB. An unbatched file payload is limited to 120,000 bytes. Model context limits also apply. Encrypted documents, older binary Office formats and arbitrary archives are unsupported.

For the built-in agent, folder searches stop at 256 files, 8 MiB of text, 4,096 directory entries or 12 levels. Text files over 2 MiB are skipped. Richer skips links, dotfiles, common build directories and selected sensitive filenames. Local ignore patterns are best effort. Attach only material you can share with the chosen provider. CLI agents follow their own access policies.

After sending, the file link points to the original local path. Moving or deleting that file breaks the link. A saved conversation can retain the filename even when **Remember local file paths** is off. Older chats with only a filename cannot recover the original location.
