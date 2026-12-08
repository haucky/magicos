# magicos

A small, fast **Spotlight replacement and window switcher for macOS**, written in Swift.
It lives in the menu bar (no Dock icon) and opens a launcher panel with a global hotkey.

Type a few letters and it finds:

- **Open windows of every app**, including full-screen windows and windows on other Spaces
- **Terminal.app tabs**: by title, working directory, git branch, running process, or **commands that ran in them** (via an optional zsh hook)
- **Finder windows and tabs**, background tabs included
- **Installed applications**, including Chrome/Safari web apps (PWAs)
- **Files and folders** from the Spotlight index
- **Context commands** for the app you were just in, e.g. *Close other tabs* in Firefox, Chrome or Safari, *Close all Finder windows* in Finder
- **Window preview while browsing results**: the highlighted window's picture is shown at its real position on screen (with a colored frame), without focusing or moving anything; the launcher moves out of the way if it covers it. Files, folders and apps get a details column instead.
- **Ask Claude**: <kbd>⌘</kbd><kbd>↩</kbd> opens a new claude.ai chat with the typed text in Firefox

Results are ranked by how well every word matches a weighted field (exact > prefix > initials > substring > fuzzy) plus a bonus for recently used windows. To make that bonus possible, magicos keeps its own focus history.

## Requirements

- macOS 13 or later (developed on Apple Silicon)
- Swift 5.9+; the Xcode Command Line Tools are enough (`xcode-select --install`)

## Install

```sh
git clone https://github.com/haucky/magicos.git && cd magicos

scripts/create-signing-cert.sh   # once: local self-signed code-signing certificate (see below)
scripts/bundle.sh --install      # build, sign, copy to ~/Applications and launch
scripts/install-hook.sh          # optional: zsh hook for command search (adds one line to ~/.zshrc)
```

### Why a signing certificate?

macOS ties the Accessibility and Automation permissions to an app's code signature. If the app is only ad-hoc signed, the signature changes with every build, so macOS forgets the permissions each time. `bundle.sh` signs with, in this order:

1. `$SIGN_IDENTITY`
2. your "Apple Development" certificate
3. the local certificate created by `create-signing-cert.sh`

The certificate is stored in your login keychain and never leaves your Mac.

### Permissions

| Permission | Needed for | How |
|---|---|---|
| Automation (Terminal, Finder, browsers) | listing and focusing tabs, closing browser tabs | macOS asks on first use |
| Accessibility | windows of all other apps, Finder background tabs, Firefox tab commands | menu bar icon → *Bedienungshilfen-Zugriff erlauben…*, or System Settings → Privacy & Security → Accessibility |
| Screen Recording | window pictures in the preview | menu bar icon → *Fensterbilder erlauben (Bildschirmaufnahme)…*, then restart magicos |

magicos registers itself as a login item on first launch. You can turn this off in its settings or under System Settings → General → Login Items.

## Usage

| Key | Action |
|---|---|
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd> | open the launcher (key-down, like Spotlight) |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>T</kbd> | jump to the previously used Terminal tab |
| <kbd>↑</kbd>/<kbd>↓</kbd>, <kbd>↩</kbd> | select, then focus or launch |
| <kbd>⌘</kbd><kbd>↩</kbd> | ask Claude with the typed text |
| <kbd>Esc</kbd> | close |

Both hotkeys can be changed in the settings, which are in the menu bar menu. If you want to use <kbd>⌘</kbd><kbd>Space</kbd>, turn off Spotlight's shortcut first in System Settings → Keyboard → Keyboard Shortcuts.

Prefixes: `t foo` searches only Terminal, `f foo` searches only Finder.

Context commands appear only for the app that was frontmost when you opened the launcher. For example, in a browser you can type `close all` to close every tab except the current one; pinned tabs stay open in Firefox. Press <kbd>⌘</kbd><kbd>⇧</kbd><kbd>T</kbd> in the browser to restore the closed tabs.

## CLI

All core logic lives in a library (`MagicCore`) and is also available as a CLI. You can test every feature without the UI:

```sh
swift run magicos windows list [--json] [--timing]
swift run magicos windows search "t api" [--focus]     # shows the score and reasons per hit
swift run magicos launcher "chrome"                    # full launcher search (windows, apps, files, …)
swift run magicos focus history                        # focus history recorded by the app
swift run magicos terminal last                        # jump to the previous Terminal tab
swift run magicos shell recent [filter]                # commands logged by the zsh hook
swift run magicos app search "<query>"                 # run a search inside the running app (its permissions)
swift run magicos-tests                                # tests
```

The CLI runs with the permissions of your terminal app, not those of magicos.app. The `app …` commands ask the running app to do the work and read the result back from its log at `~/Library/Logs/magicos.log`.

## Architecture

```
Sources/
  MagicCore/            library: all logic, no UI
    Windows/            WindowEntry (unified model), TerminalSource, FinderSource,
                        AXWindowSource (all other apps), CwdResolver, WindowService
    Search/             FuzzyMatcher, Ranker (field weights + recency, with explanations)
    Commands/           CommandRegistry, Command (incl. context commands), providers:
                        AppProvider, FileProvider (Spotlight), ClaudeProvider
    Focus/              FocusTracker (polls the frontmost window), FocusStore (JSON history)
    Shell/              ShellHistory (reads the zsh hook's SQLite DB)
    Browser/            BrowserTabs (close other tabs: AppleScript / Accessibility)
    Preview/            Preview model + builders (window, app, file)
    Support/            AppleScript, AX (Accessibility helpers), WindowServer (frames, window pictures), logging
  MagicApp/             menu bar app, launcher panel (AppKit + SwiftUI), hotkeys
  magicos-cli/          CLI
  magicos-tests/        tests (a plain executable, so no Xcode is needed)
shell/magicos.zsh       zsh preexec/precmd hook
scripts/                bundle, signing and hook installation
```

Hotkeys use [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), pinned to 1.15.0: newer versions use `#Preview` macros, which need a full Xcode to compile.

## Privacy and caveats

- **Everything stays local.** The focus history (`~/Library/Application Support/magicos/focus.json`), the shell command log (`…/magicos/shell.db`) and the debug log (`~/Library/Logs/magicos.log`) are plain local files.
- **Shell commands can contain secrets.** The hook skips commands that start with a space (like `HIST_IGNORE_SPACE`). If you don't want the log, don't install the hook, or remove its line from `~/.zshrc`.
- **Windows on other Spaces** are found through the private `_AXUIElementCreateWithRemoteToken` API, the same technique window switchers like AltTab use. If a macOS update removes it, only those windows disappear from the results.
- **Window pictures** are kept in memory only. macOS can't capture windows on other Spaces or in full screen, so magicos periodically keeps a picture of the window you are working in and shows that (marked with its age).
- **Firefox has no scripting interface.** *Close other tabs* therefore drives Firefox's own tab context menu through Accessibility. It knows the English and German menu titles.
- **Chrome via AppleScript** cannot tell pinned tabs apart, so *Close other tabs* closes them as well.

This is a personal tool. Expect rough edges.

## License

[MIT](LICENSE)
