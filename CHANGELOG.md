# Changelog

## 2.1.0

- **Background mode.** Pass `app` to `get_ui_tree`, `find_element`, `click`, `type_text` and `press_keys` to work in that app through the accessibility API, without moving the user's pointer or bringing the app forward.
- Actions that need the real mouse and keyboard wait until the user pauses (setting: **Working at the same time**, on by default).
- A blue ring shows where an agent acted.
- Benchmark against screenshot-only clicking in `tool/benchmark`, with results in the README.
- **Windows support**: screen capture, the UI Automation tree, background mode, app rules with Windows app names, the agent cursor and the Ctrl+Alt+Shift+. stop shortcut. Built and tested end to end on GitHub's Windows runners, and part of the release.
- App rules: pick apps from the installed apps; default rules for apps you don't have fold away.

## 2.0.0

NextDesk now gives any AI agent control of the Mac, not only its own.

### Added
- **MCP server** (Agent connection screen). Claude Code, Claude Desktop,
  Cursor and other MCP clients can use NextDesk's tools: `screenshot`,
  `get_ui_tree`, `find_element`, `click`, `move_mouse`, `drag`, `scroll`,
  `type_text`, `press_keys`, `wait`, `get_screen_info`. Local only
  (127.0.0.1), protected by a token; setup snippets with copy buttons.
- **App permissions.** Each app is Allow, Ask first or Block. Messaging,
  mail, terminals, System Settings and password apps start as Ask first:
  NextDesk shows the exact action and waits for Allow once, Allow for
  10 minutes or Deny.
- **Stop all control** button and the global hotkey ⌃⌥⌘. (Control-Option-
  Command-Period), plus an activity log of every action by any agent.
- **Accessibility tree** lookup: exact positions of standard macOS controls
  without a model call.
- **Grounding models** for vision (Qwen3-VL, UI-TARS, Gemini), chosen in
  Settings > Models along with the agent model.

### Fixed
- Clicks found by vision landed about a third short of the target: model
  coordinates were never scaled from the shrunken screenshot back to the
  screen.
- Taking a screenshot erased the clipboard.
- The built-in agent could not see the screenshots it took.
- Two calls to the same tool in one step broke the agent's request.
- Click press/release was ignored; stopped tasks were saved as completed.

### Changed
- NextDesk no longer runs in the App Sandbox: macOS does not let sandboxed
  apps read other apps' controls. Settings and API keys from earlier
  versions are copied over on first launch.
- The built-in agent hides NextDesk when a task starts, so input goes to
  the app you were using.
- `bixat_key_mouse` 1.1.0, `google_fonts` 8.2.1; requires macOS 12 and
  Flutter 3.38 or later.
- Release builds are signed, notarized and stapled when the signing secrets
  are configured (see `installer/package_macos.sh`); API keys are no longer
  compiled into release builds.
