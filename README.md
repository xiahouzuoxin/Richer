# Richer

Richer is a **macOS menu-bar agent**. Press **⌥A** anywhere to open a floating conversation near the pointer, including over full-screen apps. Use **Esc** or click outside to hide it. Press **⌥A** again to resume your draft and conversation.

## Agent

- Press **⌥⇧A** to bring selected text into the draft, or choose **Agent** after a screen capture. Add instructions, then press Return to send to the active model. Shift-Return inserts a new line.
- Ask a follow-up, stop generation, or use the new chat button to start over. Richer keeps up to six turns in memory. Closing the panel or changing the active provider clears the conversation. Agent conversations stay out of writing history. Your model provider's data policy applies to submitted messages.
- Ask to open an HTTPS link, copy text or run a named macOS shortcut. Review each proposed action before confirming. A shortcut can modify files or send data. Richer reports whether macOS accepted the request and cannot verify the shortcut's outcome.

These commands also work without a model. Richer handles slash-prefixed input locally and asks for confirmation. Command arguments stay out of subsequent model requests.

| Command | Action |
|---|---|
| `/open https://developer.apple.com` | Open an HTTPS page |
| `/copy Meeting at 10` | Replace clipboard text |
| `/shortcut Start Focus` | Launch an existing shortcut by name |

Select one or more quick actions above the input to run them in the same conversation. The selection shortcuts for translation, refinement, replies and dictionaries still open their dedicated popups.

## Features

- **Translate** — auto-detect source, configurable primary/secondary languages
- **Refine** — Polish includes grammar, spelling, and punctuation fixes; combine Professional/Casual tone with Concise or Expand length. Popup and quick actions share the same controls.
- **Reply** — select a question or message and draft a ready-to-send answer, with optional reply notes. Available in the popup, quick actions, OCR actions, and the `⌥⇧P` selection shortcut. Customize its concise, polite, accurate default prompt in **Settings → Writing → Reply**.
- **Dictionary** — Eudic + macOS dictionary, with one-click "add to wordbook"
- **Read aloud (TTS)** — Apple's system voices on any input or result
- **Dictate (STT)** — live on-device speech-to-text in the input window
- **Live captions** — floating subtitle bar that transcribes mic audio in real-time, you can use anywhere
- **Screen OCR** — capture any region, OCR with Vision, then route to refine/translate/dictionary

### Quick actions

Press Return to chat, or select actions such as Translate and Polish before sending. The selected actions run in parallel on the same draft. Each uses its configured provider. The selection resets after sending, so you can immediately ask a follow-up.

Follow-ups use completed results from the active provider. Choose **Use result as input** to explicitly include another provider’s result in your draft. Local slash commands take priority over selected actions.

### Selection popup

Highlight text in any app, hit a hotkey, and a popup appears next to the selection — without stealing focus from the source app.

![Selection popup](image/selection-popup.png)
![Dictionary](image/dictionary.png)

### Default hotkeys

| Hotkey | Action |
|---|---|
| `⌥⇧T` | Translate selection (popup) |
| `⌥⇧R` | Refine selection (popup) |
| `⌥⇧P` | Reply to selection (popup) |
| `⌥⇧D` | Look up selection (popup) |
| `⌥⇧S` | Capture a screen region, OCR, then pick an action |
| `⌥⇧C` | Toggle live captions |
| `⌥A` | Open or resume Richer |
| `⌥⇧A` | Add selection to the Agent draft |

All rebindable in *Settings → Hotkeys*.

### Use your ChatGPT subscription (no API key)

In **Settings → Providers**, add a provider and choose **ChatGPT (subscription)**. Click **Continue with ChatGPT**, approve plan usage in your browser, select an available model, then **Save** and **Set Active**. Quick actions can also select this provider directly.

This uses the official [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) flow and Responses API. Your account must be eligible for ChatGPT plan usage; plan and app limits apply. Credentials refresh automatically and use macOS Keychain by default. Each provider keeps its own account registration. **Sign out** clears local tokens and attempts to revoke the renewable session; you can also manage access in ChatGPT Settings. An existing OpenAI API provider still requires its own API key.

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
3. The build is **unsigned**, so strip the quarantine flag once:

   ```sh
   xattr -d com.apple.quarantine /Applications/Richer.app
   open /Applications/Richer.app
   ```

   Or right-click → **Open** → **Open** in the dialog.

### First-run setup

1. Find the menu-bar icon (no Dock icon by default).
2. **Settings → Providers** — add an LLM provider; keys use macOS Keychain by default.
3. Optional: **Settings → Quick actions** — click **Suggested** to seed three defaults, or add your own.
4. **Grant permissions** when prompted:
   - **Accessibility** — for `⌥⇧A / ⌥⇧T / ⌥⇧R / ⌥⇧P / ⌥⇧D` to read the current selection.
   - **Screen Recording** — for `⌥⇧S` OCR. *Restart Richer after granting.*
   - **Microphone + Speech Recognition** — for dictation and live captions.

### After replacing the app

- Re-grant **Accessibility** and **Screen Recording** — a new signing identity counts as a new app to macOS.
- If a new signing identity prevents access, select the provider and click **Authorize Keychain access** to request access explicitly.
- If the login keychain is locked, choose **Use for this session only** in **Settings → Providers**. Enter an API key or sign in with ChatGPT, then save. Richer remembers this setting and keeps the temporary credentials in memory until you quit. Re-enter them on each launch. The original Keychain entry remains untouched. To return to Keychain storage, uncheck this option and save. Leaving the key field blank preserves the original key for the same endpoint.
- If the icon looks stale: `killall Dock; killall Finder`

> **Not on the Mac App Store** because the selection popup must synthesize `⌘C` against another app's process — that requires running outside the App Store sandbox.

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

Offline Agent, streaming and ChatGPT sign-in tests

```sh
tools/tests/run-agent-tests.sh
tools/tests/run-chatgpt-tests.sh
```

The browser authorization flow and actual plan eligibility must be verified with your own ChatGPT account.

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
    Agent/             # conversation, local commands and action confirmation
    InputWindow/       # floating panel, quick actions and dictation
    Caption/           # floating live-caption bar
    Cards/             # ActionCard model + view models
    Refine/ Translate/ Dictionary/
    Screenshot/        # region picker + post-OCR action bar
    History/ Settings/
  Resources/           # Info.plist, Assets, Localizable.xcstrings, entitlements
```

## Thanks

- [**Bob**](https://bobtranslate.com/) — the original macOS translation utility this takes inspiration from.
