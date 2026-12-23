# NextDesk

**NextDesk** gives AI agents hands on your Mac or Windows PC: it controls the keyboard, mouse and screen, and finds buttons and fields precisely using the system accessibility tree (macOS Accessibility, Windows UI Automation) and vision models trained for UI grounding.

Use it in two ways:

1. **From the AI agent you already use.** NextDesk runs a local [MCP](https://modelcontextprotocol.io) server, so Claude Code, Claude Desktop, Cursor and other MCP clients can see and control the desktop through it.
2. **With its built-in agent.** Type a task such as "open Chrome and search for Flutter documentation" and NextDesk plans and runs the steps itself, using models from [OpenRouter](https://openrouter.ai).

Either way, every action appears in one activity log, and one button or hotkey stops all control.

> ⚠️ **In development.** Test on tasks you can easily undo. Agents act with your keyboard and mouse.

## Status

| Feature | Status | Notes |
| --- | --- | --- |
| MCP server for other agents | ✅ | Local HTTP, token protected |
| Keyboard and mouse | ✅ | `bixat_key_mouse` 1.1: clicks, double clicks, drag, scroll, shortcuts |
| Element finding: accessibility tree | ✅ | Exact positions for standard controls (macOS Accessibility, Windows UI Automation) |
| Background mode | ✅ | Work in an app without taking your pointer; see below |
| Element finding: vision | ✅ | Grounding models via OpenRouter; 10/10 on the synthetic test for every preset |
| Built-in agent | ✅ | Tool calling via OpenRouter; sees its screenshots |
| App permissions | ✅ | Allow / Ask first / Block per app; messaging, mail and terminals ask first |
| Stop control | ✅ | Button and global hotkey: ⌃⌥⌘. on macOS, Ctrl+Alt+Shift+. on Windows |
| Task history | ✅ | Isar database |

| Platform | Status |
| --- | --- |
| **macOS** | ✅ Supported; signed and notarized |
| **Windows** | ✅ Supported (Windows 10 1607 or later); tested end to end in CI (`tool/windows_smoke`). Not code-signed yet, so SmartScreen warns on first launch |
| **Linux** | ⚠️ Not yet |

**Windows differences:** no permissions to grant. Apps are named by their program (`Telegram`, `cmd`, `WindowsTerminal`), and those names are used for app rules. Store apps such as Calculator are found by their own program (`CalculatorApp`). In background mode, shortcuts with Ctrl, Alt, Shift or Win can't be sent (Windows apps read those from the real keyboard), and pressing a classic button may briefly move focus, after which NextDesk puts your window back in front.

## 📸 Screenshots

### Home Screen
![Home Screen](home.png)

### Dashboard & Thoughts
![Dashboard and Thoughts](task_details.png)

### Actions
![Actions Log](tools_logs.png)

## 🚀 Getting started

### 1. Build and run

```bash
flutter pub get
flutter run -d macos
```

Requires Flutter 3.38 or later and macOS 12 or later.

### 2. Grant permissions

Open **Agent connection** (the hub icon on the main screen) and grant:

- **Accessibility**, to click, type, read app controls and use the stop hotkey
- **Screen Recording**, to take screenshots. Quit and reopen NextDesk after granting it.

### 3. Add an OpenRouter key (for vision and the built-in agent)

Get a key at [openrouter.ai/keys](https://openrouter.ai/keys) and paste it in **Settings**, or start the app with `OPENROUTER_API_KEY` set. The key is used for the vision model and the built-in agent. Agents connected through MCP can still use the keyboard, mouse, screenshots and accessibility tree without one.

## 🔌 Connecting an agent (MCP)

1. In **Agent connection**, turn on **MCP server**. It listens on `http://127.0.0.1:7457/mcp`, only on this computer.
2. Copy the snippet for your agent. Each one already contains your token.

**Claude Code**
```bash
claude mcp add --transport http nextdesk http://127.0.0.1:7457/mcp \
  --header "Authorization: Bearer <token>"
```

**Cursor and other HTTP clients**
```json
{
  "mcpServers": {
    "nextdesk": {
      "url": "http://127.0.0.1:7457/mcp",
      "headers": { "Authorization": "Bearer <token>" }
    }
  }
}
```

**Claude Desktop** (through `mcp-remote`, needs Node.js)
```json
{
  "mcpServers": {
    "nextdesk": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "http://127.0.0.1:7457/mcp",
               "--header", "Authorization: Bearer <token>"]
    }
  }
}
```

Then ask your agent things like *"Open System Settings and turn on Dark Mode"*.

### Tools

| Tool | What it does |
| --- | --- |
| `screenshot` | Image of the main display |
| `get_ui_tree` | Labelled elements of the frontmost app (or `app`), with ids and exact centre coordinates |
| `find_element` | Finds an element by description: accessibility tree first, then vision |
| `click` | At `x,y`, or on an `element` by description; right click and double click |
| `move_mouse`, `drag`, `scroll` | Mouse movement |
| `type_text`, `press_keys` | Keyboard; keys accept names like `cmd`, `shift`, `enter` or `"cmd+shift+t"` |
| `wait` | Pause 0 to 30 s |
| `get_screen_info` | Screen size, frontmost app, permissions, whether control is paused |

All coordinates are **screen points** with `0,0` at the top-left of the main display, so values from `get_ui_tree` and `find_element` can go straight to `click`.

### Background mode: you and the agent at the same time

A Mac has one pointer and one keyboard focus, so an agent that clicks for real takes them from you. Pass `app` (an app's name or bundle id) to `get_ui_tree`, `find_element`, `click`, `type_text` or `press_keys`, and NextDesk works in that app **without moving your pointer or bringing the app forward**:

| Tool | With `app` |
| --- | --- |
| `click` | Presses the element through the accessibility API (`element`, an `id` from `get_ui_tree`, or `x,y`). Right click opens its menu. No double click. |
| `type_text` | Inserts the text at that app's caret, or into the field given by `element` or `id` |
| `press_keys` | Sends the keys to that app only |
| `get_ui_tree`, `find_element` | Read that app, even while it is behind other windows |

A blue ring briefly marks where the agent acted. Background mode works for standard controls (it uses the accessibility tree); for custom-drawn apps leave out `app`. Actions that do need the real mouse and keyboard wait until you have not touched them for 1.5 seconds (**Working at the same time** in Agent connection, on by default), and give up after 20 seconds. App permissions apply the same way; after an approval, focus returns to the app you were using.

Tested while Dictionary stayed in front: 7 + 8 = 15 in Calculator, text and keys into a TextEdit document and its Format menu, with the front app and the pointer unchanged. Some apps ignore keys while they are not in front; agents are told to check the result.

### Safety

- **App permissions** (Agent connection): each app is **Allow**, **Ask first** or **Block**. Messaging, mail, terminals, System Settings and password apps start as **Ask first**: NextDesk shows the exact action (for example `Type "Hello…"` in Telegram) and waits for **Allow once**, **Allow for 10 min** or **Deny**. No answer within 90 seconds counts as Deny. The check uses the app that will actually receive the input, and refuses the action if it can't tell which app that is. Agents can never control NextDesk itself.
- The server listens on `127.0.0.1` only, needs the bearer token on every request, and rejects requests from web pages (non-local `Origin`).
- **Stop all control** (in Agent connection) or **⌃⌥⌘.** (Control-Option-Command-Period; **Ctrl+Alt+Shift+.** on Windows) in any app makes every acting tool refuse until you resume. Read-only tools keep working, so agents can report what they see.
- Every action, from any agent, is listed in the activity log.
- **New token** (in Agent connection) disconnects every agent that has the old token.

## 🎯 How elements are found

1. **Accessibility tree.** NextDesk reads the frontmost app's buttons, fields and menus through the macOS accessibility API. When the description clearly matches one element's label (for example "the Save button"), it uses that element's exact position, with no model call.
2. **Vision.** Otherwise it captures the screen at one image pixel per screen point, sized to a multiple of 28 so Qwen and UI-TARS don't resize it again, and asks a grounding model. Each model family gets the prompt format it was trained on. The answer is converted from the model's units (0–1000 or pixels) back to screen points.

Choose the vision model in **Settings → Models**:

| Model | Synthetic test | Time per lookup |
| --- | --- | --- |
| `qwen/qwen3-vl-235b-a22b-instruct` (default) | 10/10 | ~1.9 s |
| `qwen/qwen3-vl-30b-a3b-instruct` | 10/10 | ~1.6 s |
| `bytedance/ui-tars-1.5-7b` | 10/10 | ~1.0 s |
| `google/gemini-3-flash-preview` | 10/10 | ~1.8 s |

The test draws a fake app window with 10 targets and checks that each returned point is inside its target. Real apps are harder, so treat it as a regression test, not a benchmark. To run it:

```bash
OPENROUTER_API_KEY=sk-or-... flutter test test/live --run-skipped
```

### Benchmark: NextDesk vs screenshot-only clicking

How does this compare with computer use that clicks from screenshots? We asked each approach where to click 62 named controls in four macOS apps (Calculator, Font Book, Dictionary, Digital Color Meter). The right answer is the control's frame from the accessibility tree, and a point inside it is a hit.

| Approach | Hits | Median time per lookup | Cost per 1,000 lookups |
| --- | --- | --- | --- |
| **NextDesk** (accessibility tree, then Qwen3-VL) | **61/62 (98%)** | **0.04 s** | **$0.00** |
| Claude Opus 5.6, screenshot only | 61/62 (98%) | 2.35 s | $6.30 |
| Claude Sonnet 5.6, screenshot only | 59/62 (95%) | 1.79 s | $3.19 |
| Qwen3-VL 235B, screenshot only | 45/62 (73%) | 2.33 s | $0.28 |

On standard apps NextDesk matches the best model's accuracy at about 1/50 of the time and no model cost: 61 of 62 lookups came straight from the accessibility tree. Two caveats. The right answers come from the same tree NextDesk reads, so on these apps it is near-exact by design. And in custom-drawn apps with no accessibility tree, NextDesk relies on its vision model, where Qwen3-VL is well behind Claude; pick a stronger vision model in **Settings → Models** if you mostly use such apps. The screenshot-only models got a plain prompt and a 1280-pixel-wide screenshot, not Anthropic's computer-use tool. Details in [`tool/benchmark/RESULTS.md`](tool/benchmark/RESULTS.md); to run it yourself (read-only, nothing is clicked):

```bash
NEXTDESK_TOKEN=... OPENROUTER_API_KEY=sk-or-... python3 -I tool/benchmark/click_benchmark.py out
```

## 🧠 The built-in agent

The agent model (default `google/gemini-3-flash-preview`, any OpenRouter model with tool calling and image input) works in a loop: it explains its next step, calls tools, reads their results and the screenshots they return, and repeats until it replies `TASK COMPLETE` or `TASK FAILED`, or reaches the step limit set in Settings. It prefers keyboard shortcuts and can look them up (`get_shortcuts`) or ask you a question (`ask_user`).

## 🏗️ Project structure

```
lib/
├── main.dart                        # Wiring; keeps the MCP server in step with Settings
├── services/
│   ├── desktop_controller.dart      # The tools, activity log and stop switch
│   ├── mcp_server.dart              # MCP over HTTP (McpHandler is the JSON-RPC part)
│   ├── native_bridge.dart           # Screen info, permissions, accessibility tree
│   ├── screen_capture_service.dart  # Screenshots sized for vision models
│   ├── grounding.dart               # Prompts, answer parsing, coordinate conversion
│   ├── element_matcher.dart         # Matches descriptions to accessibility labels
│   ├── vision_service.dart          # Grounding model calls
│   ├── key_names.dart               # Key names and aliases
│   ├── automation_service.dart      # Built-in agent's tools (adds shortcuts, ask user)
│   ├── openrouter_service.dart      # Agent chat with tool calling and images
│   ├── shortcuts_service.dart       # Shortcut lookup
│   └── config_service.dart          # Settings
├── providers/app_state.dart         # Built-in agent loop and task history
├── screens/                         # Main, Agent connection, Settings, Task detail
└── widgets/
macos/Runner/MainFlutterWindow.swift # Native side of native_bridge.dart
test/                                # Unit tests; test/live calls OpenRouter
```

## ⚠️ Known limitations

- Main display only: screenshots and coordinates cover the display with the menu bar.
- Apps that draw their own UI (some games, canvas apps, some Electron apps) expose little in the accessibility tree, so vision does the work.
- The app is not sandboxed, because macOS does not let sandboxed apps read other apps' accessibility trees. It is distributed outside the App Store.

## 🐛 Troubleshooting

- **Clicks or typing do nothing:** grant Accessibility, then toggle NextDesk off and on in that list.
- **Screenshots fail:** grant Screen Recording, then quit and reopen NextDesk.
- **Agent gets 401:** the token changed; copy the snippet again from Agent connection.
- **"Could not listen on port":** another app uses 7457; change the port in Agent connection.

## 🧪 Development

```bash
flutter test          # unit tests (no network)
flutter analyze
```

## 📦 Releasing

Bump `version` in `pubspec.yaml` and `AppConfig.version` (a test checks they match), update `CHANGELOG.md`, then run the **Create Github Release** workflow. It tests, builds, and packages the DMG with `installer/package_macos.sh`.

To ship a signed and notarized DMG, add these repository secrets. Without them the workflow builds an unsigned DMG and warns:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE` | base64 of your **Developer ID Application** certificate exported as .p12 |
| `MACOS_CERTIFICATE_PASSWORD` | the .p12 password |
| `APPLE_ID` | Apple ID email for notarization |
| `APPLE_APP_PASSWORD` | an app-specific password for that Apple ID |
| `APPLE_TEAM_ID` | your 10-character team id |

Signing matters beyond Gatekeeper: macOS ties the Accessibility and Screen Recording permissions to the app's signature, so unsigned builds make users grant them again after every update.

## 🤝 Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

## 📧 Contact

https://bixat.dev

---

**Built with ❤️ using Flutter and OpenRouter**
