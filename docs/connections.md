# Connections, file limits and permissions

[Back to Richer](../README.md)

## Models and accounts

Open the model menu in either window. Choose a connection and model for this task, or use **Settings → Providers** to change a saved default.

- **ChatGPT** — choose **Sign in with ChatGPT**, finish browser authorization, select a model and save. Plan eligibility and available models depend on the account. **Refresh models** requests the list without sending the draft. A ChatGPT login and an OpenAI API key are separate connections.
- **API providers** — enter the API key and check the endpoint before saving. Use **Test connection** to request model information. You can enter a model ID manually if the endpoint does not list it.
- **Ollama** — start Ollama with a model installed and connect to `http://localhost:11434`. A remote Ollama URL sends data to that host.

Editing a label or model leaves the Keychain entry alone. An empty key field keeps the existing key for the same endpoint. If a signing change breaks access, choose **Providers → ChatGPT → Reconnect ChatGPT**, authorize in the browser, check the model and save. This creates a new Keychain entry while retaining the provider ID.

## Local agents

Choose **Settings → Agents** to see detected programs and set a default. Discovery checks executable names and installation locations. It does not validate logins. Richer integrates Codex, Claude Code and OpenCode. Other detected programs may appear in Settings without being selectable.

| Agent | Transport | Session behavior |
|---|---|---|
| Codex | `codex app-server` over stdio | Ordinary chats can resume by thread ID. Attachment and parallel tasks use ephemeral execution. |
| Claude Code | Streaming JSON over stdio | Richer requests no session persistence. |
| OpenCode | Agent Client Protocol | OpenCode can keep its own sessions. |

Each agent runs on demand and uses its own credentials. Attach a trusted folder to set the working directory. Codex starts read-only by default. **Allow workspace edits** permits writes under its workspace policy. A workspace is not a general read boundary. CLIs may load project instructions, run hooks or contact third-party tools.

Type `@` to search workspace files or `/` to see supported commands. Use `/cli` for an interactive session in Terminal. Terminal uses the CLI’s own tools and permissions. Richer does not pass the draft as shell code or carry its temporary MCP connection into Terminal.

In a saved conversation Richer binds each CLI to its own thread or session ID. Returning to that agent sends only intervening turns. A temporary chat, isolated parallel branch or explicit folder grant uses separate context. CLI tools can keep independent records. For vision requests Richer includes recent uploads within the eight-image limit, skips OCR-only uploads and never reopens local files automatically.

During a run, Richer can forward text through Codex steering, Claude Code streaming input or OpenCode ACP. Support depends on the installed CLI. Recover unconfirmed text from the queue before resending.

## Skills and plugins

Richer imports the name, description, compatibility information and Markdown instructions from an [Agent Skills](https://agentskills.io/specification) file. The import limit is 96 KB of UTF-8 text. Installation takes a snapshot. Companion scripts, automatic updates and permissions are excluded.

Under **Settings → Plugins → Add plugin → Add MCP server**, choose a name that describes the service. Agents see service names and can inspect tools as needed. Discovery may start an executable or contact the server. The temporary `richer_task` bridge gives integrated CLI agents access to Richer skills and tools without changing their global configuration.

- **Streamable HTTP** accepts HTTPS or loopback HTTP with JSON and SSE responses. Richer rejects HTTP redirects and query strings in custom MCP URLs. The built-in Parallel connection uses a fixed list of search and fetch tools. Enter a bearer token or use **Tools → Connect** to discover browser authorization.
- **OAuth** uses PKCE with S256. If the server requires preregistration, enter the public client ID under **Edit → OAuth**. Allow a dynamic port for `http://127.0.0.1:{port}/auth/callback`. Resource metadata must share the MCP origin. Authorization, registration and token endpoints must share the issuer origin. Verify the issuer and scopes before approving. Tokens are stored in Keychain.
- **stdio** starts the executable under your account. Enter an absolute path and one argument per line. Arguments are stored as plain text. Keep credentials out of them.

Richer supports MCP tool discovery and calls. MCP resources and prompts are outside the current integration. Review server trust settings before connecting. Automatic approval can depend on the tool’s read-only annotation, the request, attached material and server policy. With automatic review enabled, eligible Data Copilot analytics queries and status checks can proceed without a prompt. Testing a tool from Settings can change external state.

**Approve for me** in **Plugins → Installed** controls Richer tool calls from the built-in agent and the CLI bridge. It does not change macOS permissions or a CLI's own approvals. Turning it off asks before each invocation. A single approval can cover status checks for the same job. An in-flight request becomes invalid if the mode changes.

The public web policy checks the pinned service, argument shape, sensitive patterns, attachments and prior tool origins. Saved turns retain the connection UUID for approved public lookups. Old records without a verified source, mixed sources and private material require confirmation. The active model can review ambiguous eligible queries separately, using the current request and proposed arguments. This may use additional tokens. Only an exact approval succeeds. Filters cannot detect every secret in ordinary text. Use manual mode for sensitive work.

### Optional desktop plugins

Install the vendor's program separately. Choose **Discover → Set up**, select the trusted executable (press ⌘⇧G to enter a path), then select a single target. The catalog uses local tool descriptions. The first approved operation starts a stdio connection for that turn. Richer checks the selected entry point and Node executable by SHA-256 at launch. Reconnect after updates. These checks do not verify dependencies or restrict the program itself. Third-party programs run with your account permissions.

- **Cua Driver** uses `cua-driver mcp --legacy-mcp`. Choose a running app and grant Accessibility to the driver if macOS asks. Window IDs are checked against the selected app. The integration requests accessibility trees without screenshots and allows clicks and field replacements with tokens from the latest window snapshot.
- **Desktop Commander MCP** uses the installed `desktop-commander` entry and Node.js. Choose a project folder. Tools list one directory level, read up to 250 lines, or replace one matching block in an existing file. Use project-relative paths. Shell, arbitrary processes and server configuration tools are excluded.

Each desktop request requires confirmation. **Skip plugin** declines that connection for the rest of the turn. **Stop** cancels the task. Removing the connection leaves externally installed software intact.

The built-in loop allows up to 24 decisions. The tool executor limits unique calls to 24 and rejects duplicate submissions. Supported asynchronous jobs are polled by ID. After five minutes Richer asks whether to keep waiting. Tool activity in saved chats can include the tool name, status and run ID.

## Attachments

| Input | How Richer reads it |
|---|---|
| Text, code, logs, CSV, JSON | Content detection works without a file extension. Text with no explicit page breaks is split into logical pages of 4,000 characters. |
| PDF | Uses embedded text where available and Vision OCR for scanned pages. |
| Images and screenshots | OCR text and an optional JPEG up to 2,048 pixels on the longest side. Check the preview before sharing. |
| DOCX, XLSX, PPTX, OpenDocument | Reads selected XML parts in memory. Sheets and slides count as pages. Hidden cells or slides can be included. Macros are never run. |
| RTF and binary property lists | Extracts text locally. |
| Folder or repository | The built-in agent requests listings, literal searches and numbered text excerpts on demand. |

The initial document limit is 10 pages. Choose **Unlimited** in **General → Document reading** or ask to read the entire document. An explicit page range takes priority. Large text documents may require multiple reviewed requests with cumulative notes. Verify exact wording against the original.

A submission accepts up to 8 items, 20 MiB per file and 50 MiB combined. Office XML extraction is limited to 32 MiB. An unbatched file payload is limited to 120,000 bytes. Model context limits also apply. Encrypted documents, older binary Office formats and arbitrary archives are unsupported.

For the built-in agent, folder searches stop at 256 files, 8 MiB of text, 4,096 directory entries or 12 levels. Text files over 2 MiB are skipped. Richer skips links, dotfiles, common build directories and selected sensitive filenames. Local ignore patterns are best effort. Attach only material you can share with the chosen provider. CLI agents follow their own access policies.

After sending, the file link points to the original local path. Moving or deleting that file breaks the link. A saved conversation can retain the filename even when **Remember local file paths** is off. Older chats with only a filename cannot recover the original location.
