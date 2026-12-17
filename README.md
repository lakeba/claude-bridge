# Claude Bridge

A macOS menu bar app for people who use **several Claude accounts on one Mac**.

- **Profiles.** Create, open and remove Claude profiles (Claude Desktop and Claude Code), each with its own sign-in, chats, settings and tools. It uses the same files and folders as [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile), so profiles made by either tool work in both.
- **Bridge.** Lets Claude Code sessions in different accounts message each other with `SendMessage`. Without the bridge, `/list-agents` only shows sessions of the same account.

<img src="docs/new-profile.png" width="420" alt="New profile window"> <img src="docs/settings-profiles.png" width="420" alt="Profiles settings">

> Unofficial. The profile half uses `CLAUDE_CONFIG_DIR` and Electron's `--user-data-dir`, like claude-multiprofile. The bridge half uses **undocumented internals** of Claude Code (its session registry and peer socket format). A Claude Code update can break it; the bridge pauses itself when it sees a Claude Code version it has not been tested with.

## Install

Requires macOS 14 or later and Xcode (or the Swift toolchain).

```bash
scripts/build-app.sh --install
```

This builds `build/Claude Bridge.app`, signs it ad hoc, copies it to `~/Applications` and opens it. The icon appears in the menu bar; there is no Dock icon. Turn on **Settings → General → Open Claude Bridge at login** to keep it running.

## Profiles

**New** (menu bar or Settings → Profiles) asks for a name and whether you want Claude Desktop, Claude Code or both. For a profile named `work` it creates exactly what claude-multiprofile would:

| What | Where |
|---|---|
| Desktop data folder | `~/Library/Application Support/Claude-WORK/` |
| Desktop launcher | `~/Applications/Claude WORK.app` (bundle id `com.claude-multiprofile.work`) |
| Code config folder | `~/.claude-work/` (mode 700) |
| Terminal command | `claude-work`, in the managed block of `~/.zshrc` |
| Registry entry | `~/.config/claude-multiprofile/profiles.json` |

The Desktop launcher passes `CLAUDE_CONFIG_DIR` to Claude Desktop, so the Claude Code sessions it starts (the Code tab) also use the profile's folder.

Options:
- **Copy my Claude Code setup**: settings, `CLAUDE.md`, skills, commands, agents, hooks, output styles, plugins and MCP servers from `~/.claude`. It never copies conversations, history, sessions or the sign-in.
- **Copy my Desktop MCP connectors**: off by default, because connector settings can carry the default account's tokens.
- **Separate GitHub CLI login**: sets `GH_CONFIG_DIR` to `~/.claude-work/gh`. Sign in once with `GH_CONFIG_DIR=~/.claude-work/gh gh auth login`.

Every Code profile also gets **cross-profile read protection**: `permissions.deny` rules that stop it from reading other profiles' folders. These are the same rules, with the same marker key, that claude-multiprofile writes.

**Signing in to a new Desktop profile:** choose *Continue with email* and type the code from the email. Signing in with Google needs every other Claude window quit first, because the browser hands the result back through a `claude://` link that can reach the wrong window.

**Removing** a profile deletes its launcher and terminal command and removes it from the registry. Its data folders stay unless you tick them, and ticked folders go to the Trash. A Desktop profile that is open cannot be removed.

### With claude-multiprofile installed

claude-multiprofile does a few extra things this app does not do yet:
- gives each Desktop profile its own copy of Claude.app, so the Dock icon focuses the open window;
- Dock colours;
- managed updates and the wrong-account check.

When the CLI is installed, Settings → Profiles shows **Doctor**, **Doctor --fix** and **Colour…** buttons, which run it in Terminal.

## Bridge

1. In the menu bar, tick **Allowed** for each session that may talk across accounts. Only allowed sessions can send through the bridge or receive from it.
2. In an allowed session, ask Claude to message **"Claude Bridge"** with the text starting `@Session name:`. For example: *send "Claude Bridge" the message "@Research: can you check the test results?"*
3. The recipient sees a normal cross-session message from "Claude Bridge", starting with `[from "Sender" in account]`. A reply to "Claude Bridge" without `@…` goes back to the last session it talked to (remembered for 24 hours).

When two accounts have a session with the same name, use `@account/Session name:`. A message that cannot be delivered comes back as `[Claude Bridge] Not delivered: …`.

### How it works

Claude Code keeps a registry of its live sessions in `<config dir>/sessions/<pid>.json`. Each session has an inbox Unix socket in `/tmp/cc-socks/`. Messages on that socket are newline-delimited JSON. `/list-agents` only reads its own account's registry, which is why accounts cannot see each other.

The app writes a registry entry named "Claude Bridge" into every account it joins, all pointing to its own socket. When a message arrives, it:
1. finds the sender's account from the `from` address;
2. checks the allow list, the rate limit and the loop guard;
3. delivers the message to the target session's socket in another account, with `from` set to the bridge, so replies come back through it.

It never reads the `.key` files or any token, and it removes its entries when it quits. If it crashed, it removes them the next time it starts.

### Safety

- **Allow list per account.** It is empty until you tick sessions, so by default the bridge delivers nothing.
- **Limits.** 10 messages a minute per session, 64 KB per message.
- **Loop guard.** The bridge adds its own id to `hop-chain` and drops any message that already carries it.
- **Version guard.** If a live session runs a Claude Code version not listed as tested, the bridge leaves every account until you choose **Trust these versions**.
- **Log.** `~/Library/Logs/ClaudeBridge/bridge.log` records metadata only. Message text is logged only if you turn that on.
- **Messages are not consent.** Claude Code never treats a cross-session message as the user's approval. Still, consider `crossSessionInbound: "hold"` in the settings of accounts whose sessions run in bypass or auto mode.

## Development

```bash
swift build             # debug build
swift test              # unit tests (router, message format, profile files)
.build/debug/ClaudeBridge --snapshot /tmp/shots   # render the UI to PNGs without starting the bridge
```

This integration test creates and removes a real profile inside a throwaway home folder:

```bash
H=$(mktemp -d); CB_INTEGRATION=1 CFFIXED_USER_HOME=$H XDG_CONFIG_HOME=$H/.config SHELL=/bin/zsh swift test --filter ProfileIntegration
```

Layout:
- `Sources/BridgeCore/`: bridge engine (registry, sockets, message format, router, service) and the profile manager (`Profiles/`).
- `Sources/ClaudeBridge/`: the SwiftUI app (menu bar extra, Settings, New Profile window).
- `scripts/build-app.sh`: bundles, signs and optionally installs the app.

Settings live in `~/Library/Application Support/ClaudeBridge/config.json`.

Tested with Claude Code 2.1.347 on macOS 27.3.
