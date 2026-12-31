# Richer 0.4.4 preview

Richer must be running and the Mac awake. Closing the chat is fine. Neither feature installs a helper or keeps the Mac awake. Both require saved history. Start with a test account, a low-cost model and a harmless prompt.

## Telegram

1. Create a dedicated bot with [BotFather](https://t.me/BotFather). Use a bot with no webhook or other polling client.
2. In **Settings → Messaging → Telegram**, enter its token. Send the eight-digit code to the bot in a private conversation within five minutes. Verify the numeric user ID on the Mac before confirming. The test message confirms pairing.
3. Choose which results to forward. Once paired, new Mac schedules default to Telegram delivery. Settings → Messaging → Scheduled task notifications mutes scheduled delivery independently of phone submissions and ordinary chats. Existing per-task choices are preserved. Use the paper plane switch in the chat toolbar to turn delivery on or off for that saved chat. It persists across launches for the current pairing. **Auto** means background delivery. Right-click the switch to return to the messaging default. A running remote or scheduled task follows its own delivery setting. Temporary chats are excluded.
4. Enable remote tasks and remote approvals independently. A paired Telegram account can invoke local tools when remote tasks are allowed. Existing permissions and CLI policies still apply. Review the contents of every approval. Tool arguments can include sensitive data. Keep approvals disabled if those details should stay on the Mac.
5. Use **Disconnect and forget token** to unpair. Revoke a compromised token in BotFather too. Messages already delivered remain in Telegram.

Send a normal text request to start a saved Richer chat. Reply to a bot result to continue that chat. An explicit reply to an unknown message fails closed. The most recent 256 outgoing chat message mappings survive restart. An unthreaded message after restart starts a new chat. Avoid concurrent edits to a chat on Mac.

| Command | Action |
|---|---|
| /new | Start fresh on the next message |
| /tasks | List linked running tasks and chats explicitly selected for delivery, even before the first result |
| /stop ID | Stop the running task with the displayed eight-character ID |
| /schedule | List schedules for this Telegram user |
| /schedule Every weekday at 09:00 summarize my open PRs | Generate a proposal, then confirm it with the button |
| /pause ID | Pause a listed schedule |
| /help | Show commands |

Incoming text more than ten minutes old is ignored. A one-time approval is tied to the pending grant, paired sender, chat and specific Telegram message. A text reply cannot approve. Denial stops the task. On remote and scheduled runs an unanswered host grant stops the task after ten minutes. Old buttons cannot resume a grant after app restart. Long previews and previews with bidirectional control characters require local review. Only host-mediated approvals can be handled remotely.

## Schedules

Choose **Scheduled** above the chat search field in the standard window. Search or filter the list, select a row to edit, or open its menu for history, run, pause, resume and delete. **Add** creates a new schedule. You can also right-click a sent question and choose **Schedule task…**. Only the text is copied. Review the model, prompt, local start date and delivery destination. Save explicitly. A future run costs the same as submitting a new task. A CLI may have its own access settings. The optional **Interpret timing with Richer** button sends the request to the active Richer provider once. In chat, type `/sch` and press Tab to complete `/schedule`. Submit the command alone to start with the last question or a blank prompt. Add a request after the command to interpret it automatically when using the active Richer model. Other agents allow explicit interpretation in the editor. Cancel keeps the draft intact. Normal prompts incur no scheduling call.

The host serializes scheduled jobs and skips overlapping runs of the same job. Each schedule reuses its latest run chat. Older individual chat links remain available in History. Each new turn has a local execution timestamp, and prior messages, images and CLI thread IDs are excluded from the next scheduled request. A deleted log starts fresh on the next run. A busy log with an unsent draft is left alone. History retention can remove the underlying chat. An edited schedule must be saved again if the configured model or connection changes. Each run starts without the active window's attachments, selection, captions or draft. Pause or delete affects future runs only.

Recurring jobs catch up at most once within an hour. Missed one-time jobs can run later. With catch-up disabled a delay of at least a minute skips the occurrence. On clock or time zone change the host recalculates future dates. Intervals begin at the chosen start time, with a minimum of 15 minutes. Plans including prompt text and recent chat IDs are stored in local preferences. The bot token uses the existing Keychain store.

## Preview boundaries

- Send text requests. Richer forwards text and up to four rendered PNG answer images (10 MB each), with a text fallback on failure. No inbound media, Markdown rendering, groups, voice, automatic bot setup or hosted relay.
- The active Richer connection handles new Telegram prompts. Schedules created on Mac also support CLI agents. A task requiring a provider switch or draft review must be handled on Mac.
- Schedules do not bind a workspace or independently select a model within a provider. Run history is grouped under Scheduled. Run history opens the shared log from either the task card or Scheduled.
- Long polling backs off on failure. Delivery is best effort. There is no durable outgoing queue. Check local history after network loss. Schedule state is saved before dispatch to avoid silently repeating side effects. Interrupted work is not automatically replayed.
- A change to Telegram access does not undo work already executed. Stop running tasks separately. Previews and results travel through Telegram infrastructure.

## Verification

After the Debug build in [development.md](development.md), run the following from the repository root.

```sh
tools/tests/run-away-tests.sh build/Build/Products/Debug --idle
tools/tests/run-agent-tests.sh build/Build/Products/Debug
RICHER_HEADLESS=1 tools/tests/run-local-state-tests.sh build/Build/Products/Debug
RICHER_HEADLESS=1 tools/tests/run-settings-tests.sh build/Build/Products/Debug
```

The new suite uses an ephemeral URLProtocol fixture and a local stub model. It does not require Telegram credentials. The optional idle test samples process CPU over two ten-second windows. It does not measure system energy, network radio use or long-term wakeups.

Before release, pair a real private bot, verify local-first and phone-first approval races, revoke access, interrupt networking, sleep across a one-time job and test a time zone transition. Verify each CLI independently with harmless operations. Test Intel separately.

## Local results · Apple silicon, Xcode 26.4.1

Both Debug and Release built on arm64. The agent, headless settings and headless local state scripts exited successfully with 66, 16 and 86 PASS lines. The separate Away suite passed, including a real one-shot deadline, an in-memory chat, simulated private pairing, mismatched sender rejection, one-time grant acceptance, denial, stale callback rejection, threaded follow-up and duplicate update handling.

The table uses the median of three runs per build of the repository's optimized NativeBench with `--prepare-only`, alternated after compilation finished. Each run includes 100 warm and 111 first-character samples. This measures hidden editor readiness without a real Telegram connection. A preliminary 0.4.3 run under concurrent build load exceeded the 8 ms gate at 10.61 ms. All six comparison runs passed.

| Metric | 0.4.3 · 34814ef | 0.4.4 preview |
|---|---:|---:|
| Initial preparation, ms | 93.71 | 97.45 |
| Warm preparation P95, ms | 4.07 | 4.07 |
| First character P95, ms | 2.78 | 2.84 |
| Initial physical footprint, KiB | 14,288 | 14,080 |
| Released footprint, KiB | 15,264 | 14,960 |
| Stripped Release executable, bytes before signing | 7,764,168 | 8,020,152 |

The executable grew by 255,984 bytes. The small footprint differences are within run-to-run variation. One Debug fixture sampled process CPU at 0.00378% with zero plans and 0.00181% with 100 future plans. These short samples are close to the measurement floor and cannot establish an improvement. The live network, device sleep, power usage and physical shortcut-to-screen latency remain unmeasured.

### Recovering from a Keychain access failure

If macOS denies access, Telegram settings offers **Retry Keychain access**. To pair again, enter a bot token in the secure field and choose **Save and pair again**. Richer saves the new token under a fresh Keychain account and retains the inaccessible item. A successful save resets the bot pairing, message links and remote permissions. Verify the new user ID and re-enable only the features you need. Disconnect removes only the active token. Old entries can still contain valid credentials. Revoke the old token in BotFather if needed.

To enter the recovery screen without requesting the existing credential on startup, quit Richer and launch the signed app with `--repair-telegram`. Open Settings → Messaging → Telegram. No credential should ever be passed as a launch argument.

### Natural language in Ask and Telegram

With the built-in Richer plugin and its Scheduled access on, ask “每隔1小时返回一下本机时间” or “把刚才的任务改为每两小时一次”. A tool-capable model can discover schedule_list, schedule_create, schedule_update (including pause/resume), schedule_delete and schedule_run. Writes require one-time approval. Inspect the task, local time and delivery before allowing. No additional timing model is used. Model selection of tools may vary. Use /schedule for an explicit request.

Intervals are 15–10080 minutes. New tasks use the active Richer connection. Telegram requests default to delivery to the current paired account and can only see or manage its Telegram schedules. Manage local-only tasks and turn off delivery from Mac. Scheduled runs cannot call schedule tools. Upgrading an existing task permission initializes the separate Scheduled switch once. You can disable it independently in Plugins → Richer.

On Mac, a successful create, update or run links the saved tool record to its schedule. Click the card below the answer to edit the live task. Paused tasks show their current status, and deleted tasks cannot be reopened. Older replies without a recorded ID use a task picker. No link is inferred from assistant text.
