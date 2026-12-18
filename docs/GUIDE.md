# Claude Bridge — User and developer guide

<img src="icon.png" width="96" align="right" alt="">

A macOS menu bar app for people who use **several Claude accounts on one Mac**.

> **Platforms.** This guide covers the Mac app. For Windows and Linux (Ubuntu and Debian) there is a first [test version](https://github.com/lakeba/claude-bridge/releases/tag/desktop-v0.1.0-preview.1), described on its release page; it isn't covered here yet. (Wording to change when they are: see [PLATFORMS.md](PLATFORMS.md).)

- **Profiles.** Create, open and remove Claude profiles (Claude Desktop and Claude Code), each with its own sign-in, chats, settings and tools. It uses the same files and folders as [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile), so profiles made by either tool work in both.
- **Bridge.** Lets Claude Code sessions in different accounts message each other with `SendMessage`. Without the bridge, `/list-agents` only shows sessions of the same account.
- **Messages.** Write to any Claude Code session in any account from the menu bar; replies come back to the app, with a notification.

Claude Bridge is free and open source under the MIT License (see `LICENSE` and `THIRD-PARTY-NOTICES.md`).

<img src="new-profile.png" width="420" alt="New profile window">

> Unofficial. The profile half uses `CLAUDE_CONFIG_DIR` and Electron's `--user-data-dir`, like claude-multiprofile. The bridge half uses **undocumented internals** of Claude Code (its session registry and peer socket format). A Claude Code update can break it; the bridge pauses itself when it sees a Claude Code version it has not been tested with.

## Install

Requires macOS 14 or later and Xcode (or the Swift toolchain).

```bash
scripts/build-app.sh --install
```

This builds `build.noindex/Claude Bridge.app`, signs it, copies it to `~/Applications` and opens it. After that, the app updates itself (see [Updates](#updates)). The icon appears in the menu bar; there is no Dock icon.

### First launch

The first time Claude Bridge opens, a **welcome window** explains where it lives (the icon in the menu bar, at the top right of the screen) and lists the next steps, each ticked off once it's done:

1. **Install Claude**: Claude for Mac, Claude Code, or both. **Get Claude…** opens the download page.
2. **Add your other Claude account**: **New Profile…** opens the New Profile window. With two profiles, their Claude Code sessions can talk to each other.
3. **Pair your other Mac** (optional): **Invite a Mac…** makes a pairing link (see [Bring a session from another Mac](#bring-a-session-from-another-mac)).

<p align="center"><img src="welcome.png" width="360" alt="The welcome window"></p>

On that first launch Claude Bridge also turns on **Open Claude Bridge at login** (when it runs from `/Applications`), so it's there after a restart. Untick it in the welcome window or in Settings → General. The welcome window shows only once; reopen it from **Settings → About → Show Welcome…**.

Until there are two profiles, the menu says *Waiting for a second account* and offers **New Profile…** at the top.


With Homebrew (Homebrew asks you to trust a third-party tap once):

```bash
brew trust lakeba/tap
brew install --cask lakeba/tap/claude-bridge
```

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

**Own copy of Claude** (on by default). Each Desktop profile gets its own APFS clone of Claude.app, which costs a few MB, in `~/Library/Application Support/claude-multiprofile/apps/`. Its launcher opens that copy without `-n`, so clicking the profile again brings its window forward instead of opening another. The copy's own updater is blocked with Claude's `disableAutoUpdates` policy, written the same way as claude-multiprofile. Claude Bridge rebuilds the copy when `/Applications/Claude.app` is newer and the profile is closed. Existing profiles can get a copy from Settings → Profiles.

**In the menu**, each profile has a coloured badge (its claude-multiprofile colour, or a fixed pick) and a green dot while its Desktop window is open. The window button brings that profile's window to the front.

**Warnings** appear in the menu when:
- a profile's copy of Claude is running without its profile, so on the Default account (a Dock pin, Spotlight, or a relaunch after an update);
- two profiles are signed in to the same Claude account.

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

### Messages from you

**Message…** in the menu opens a window where you pick any live session, in any account, and write to it. Allow lists don't apply, because you are the one writing. The session sees the message as coming from "Claude Bridge". When it replies to "Claude Bridge", the reply appears under **Replies** and as a notification.

### Safety

- **Allow list per account.** It is empty until you tick sessions, so by default the bridge delivers nothing.
- **Limits.** 10 messages a minute per session, 64 KB per message.
- **Loop guard.** The bridge adds its own id to `hop-chain` and drops any message that already carries it.
- **Version guard.** When a live session runs a Claude Code version not yet trusted, the app first runs a compatibility check, which sends nothing to the sessions. The version must keep the same `peerProtocol`, its registry entries must have every field the bridge uses, and its inbox sockets must answer. A version that passes is trusted on its own (this can be turned off). A version that fails makes the bridge leave every account until you choose **Trust these versions**.
- **Log.** `~/Library/Logs/ClaudeBridge/bridge.log` records metadata only. Message text is logged only if you turn that on.
- **Messages are not consent.** Claude Code never treats a cross-session message as the user's approval. Still, consider `crossSessionInbound: "hold"` in the settings of accounts whose sessions run in bypass or auto mode.

## Usage

Menu bar → **Usage…** shows what Claude Code used in each account: today, the last 7 days or the last 30, as a daily chart by account, then per account the tokens (input, output, cache writes, cache reads), the projects and the models that used them. Each profile row in the menu also shows today's figure.

- **Where it comes from.** Claude Code keeps a history of every session in `<account folder>/projects`. Claude Bridge reads only the usage numbers, model, time, project folder name and session id from it; message text is never read into the app or stored. The first read of a large history takes a few seconds in the background; after that only new lines are read, and the totals are cached in `~/Library/Caches/ClaudeBridge/usage.json`.
- **What the dollars mean.** Every figure is the same tokens priced at the public Claude API rates (cache writes at 1.25× or 2× input, fast mode at 2×). An API account pays about that. A Pro or Max plan pays its plan price instead, so read it as the value you got from the plan.
- **What isn't counted.** Claude for Mac chats aren't stored on the Mac, so only Claude Code (terminal and the Code tab) is counted. Your plan's remaining limits come only from Anthropic's servers, through your sign-in, which Claude Bridge never reads.
- **Weekly budgets.** Set an estimated dollar budget per account; the week runs Monday to Sunday, and a notification arrives at 80% and at 100%.
- **Export.** The ••• menu saves the last 30 days as CSV: one line per day, account, project and model.

## Moving a session to another account

To spread spending, a Claude Code session can continue in another profile's account. Right-click a session in the menu → **Move to Another Account…**, or click **Move a Session…** on an account in Usage (it's highlighted when the account is near or over its weekly budget).

The window shows where the session works, what it cost this week, and roughly what its first reply will cost in the new account, which has to read the whole conversation once (run `/compact` in the session first to make that smaller). Pick the account, tick that the conversation may move there, then choose:

**The original**
- **Remove it now**: quits that profile's Claude for Mac, archives the session, and opens the app again. Its running sessions stop for a moment, and Claude Bridge refuses while any of them is working. Don't pick it for the Claude you're chatting in.
- **Remove it when Claude <profile> next closes** (default): Claude for Mac keeps its list in memory and writes it back, so the session can only be archived while the app is closed. Claude Bridge does it as soon as it sees that app closed. Until then, don't use the original.
- **Keep it**: both copies stay; use only one.
- **Delete it instead of archiving** (with either remove choice): the original's entry and its history in the old account go to the Trash instead of the app's archive, so it can't be reopened there. Archiving is the default because it keeps a way back.
- A terminal session is stopped instead (its history stays on disk).

**In the new account**
- **Add it to Claude <profile>** (default): if that Claude is open, Claude Bridge sends it Claude for Mac's own link, `claude://resume?session=<id>`, and it appears in the Code sidebar right away, with nothing interrupted. The app may ask you to confirm taking over a session from another organization. If that Claude is closed, Claude Bridge adds the entry itself and it's there when you open it.
- **Open it in Terminal**: continues right away with `claude --resume`, in its folder, as the other account.

A moved session carries a small "from <profile>" badge in the menu once it runs.

What happens on disk: the conversation's history file (and its subagents) is copied into the other account's `projects` folder, and the other Claude for Mac lists it: through its resume link while it runs, or through a record titled "<name> (from <profile>)" in its `claude-code-sessions` folder while it's closed. Settings that belong to the old account (connectors, Remote Control, computer-use grants) are left out. Claude Bridge checks the record's format first and moves nothing if Claude for Mac has changed it.

What carries over: the conversation, its files and tool results. What doesn't: the old account's tools and connectors, and Claude's earlier private reasoning (current models tie it to the account that produced it).

## Bring a session from another Mac

Pair two Macs once, then bring a Claude Code session from one to the other with its conversation and project.

**Pairing.** On the Mac that has the sessions, choose **Invite a Mac…** (in the welcome window, or Settings → Paired Macs). It makes a link that works once and expires in 15 minutes; send it only to yourself, for example with Messages or Mail.
1. Open the link on the other Mac. It opens Claude Bridge there.
2. On the first Mac, click **Allow**. You can also let the other Mac bring sessions from this one while you're away.
3. The first Mac shows a six-digit code. Type it on the other Mac; it pairs as soon as the sixth digit is right.

**Bringing a session.** The paired Mac's sessions appear in the menu, under its name, each with **Bring Here…**. The window shows what comes across:
- the conversation and its subagents, with folder paths updated for this Mac;
- the project: git branch and uncommitted changes, into a folder you choose;
- secret files such as `.env`, keys and `*.local.*` files, in subfolders too, only if you tick them;
- which profile's Claude opens it, and roughly how many tokens the first reply there re-reads.

Folders that git ignores, and other git projects inside the project's folder, don't come across. The window names them first, so you can fetch them yourself.

You can also stop the session on the other Mac once it's idle; it is archived there when that Claude next closes.

**Security.** Everything is encrypted on the Mac before it leaves it (X25519 key agreement and AES-GCM). The relay only ever holds encrypted data, device names and times. Each Mac's identity key stays in its login keychain. A Mac that has never been paired doesn't contact the relay. Settings → Paired Macs lists paired Macs, with **Unpair** for each.

## Plugins across profiles

Menu bar → **Plugins…** shows every profile side by side with its Claude Code plugins.

- **Copy:** drag a plugin onto another profile, or use its **•••** menu. Click several to select them, then drag any one. The area at the bottom copies to every profile.
- **Update:** drop a newer version on an older one.
- **Remove, or turn on and off:** the **•••** menu, or drag to **Drop here to remove**.
- **Undo** takes back a copy, a removal or a switch. Updates can't be undone, because Claude Code only installs a marketplace's current version.
- **Table** shows what each profile lacks, with a button in every gap.

Plugins made only of skills, commands and agents are copied at once. The window asks first when a plugin **runs code** (hooks, local connectors, language servers, or parts Claude Bridge doesn't recognise), **needs setting up** (a remote connector or options) or **brings other plugins**. If the version that arrives runs code that the one you looked at didn't, it is left turned off and the window says so.

**Follow.** Choose another profile under **Follow**, and this one keeps getting its plugins: new ones, updates, turning on or off, and removals of what it got by following. Claude Bridge checks about once a minute while it runs.
- New plugins that run code or need setting up wait for your OK.
- Plugins the profile had by itself aren't removed, and one you remove from it doesn't come back.

**What never moves:** sign-ins, plugin options and saved data. Plugins that come from a claude.ai account or organization stay with that account. Plugins installed for a single project aren't shown.

Every change is made by Claude Code's own `claude plugin` commands, so Claude Code must be installed. Sessions that are already open see the change after a restart. Follow rules are kept in `~/Library/Application Support/ClaudeBridge/plugin-follows.json`.

## Session notifications

Claude for Mac's own notifications can't tell its copies apart: every profile's Claude shares one app id, so macOS opens whichever it picks when you click. Claude Bridge sends its own instead (Settings → Notifications):

- **Finished**: a session worked at least 30 seconds and is now idle.
- **Needs your answer**: Claude Code reports it's waiting on you (shown only if it does).

Each names the session, its profile and project, and a click opens that session in its own Claude through the app's resume link (Terminal sessions bring Terminal forward). It stays quiet while that Claude is in front, for scheduled-task runs, and for profiles you turn off. Turn off Claude's own notifications in System Settings → Notifications → Claude, or you'll get both.

## Cleaning up sessions

Every run of a scheduled task is a new Code session, so a Claude for Mac sidebar fills up. Menu bar → **Clean Up Sessions…** (Doctor suggests it when a Claude lists 50 or more) sorts each Claude's Code sessions into:

- **Broken entries**: their history is gone, so they can't be opened.
- **Empty sessions**: started but never used, older than an hour.
- **Old scheduled-task runs**: every run except each task's latest.
- **Sessions not used lately**: not opened for 30 days (adjustable).

Running, starred and allowed sessions are never touched. **Show** lists what each group holds. Then choose **Archive** (default: they stay in Claude's archive, so you can get them back) or **Delete** (entries and history go to the Trash), and when: **when that Claude next closes** (default, nothing is interrupted) or **now**, which restarts it and refuses while one of its sessions is working. Claude for Mac only accepts these changes while it's closed.

Scheduled-task runs are also left out of the menu's session list and the Move window. The menu lists running sessions by account; each account's group ends with a collapsed **Inactive sessions** row holding the sessions in its Claude's sidebar that aren't running: click one to open it in its Claude.

## Doctor

Menu bar → **Doctor…** checks the whole setup and shows each result as ✓ fine, ⓘ for your information, ⚠︎ worth a look, or ✗ needs fixing:

| Area | What it checks | One-click fix |
|---|---|---|
| Claude | Claude for Mac and Claude Code are installed | Get Claude… |
| Each profile | Dock app present, signed in, own copy of Claude current, Dock colour still applied, not open on the wrong account, not sharing an account with another profile, `claude-<name>` alias still in the shell file | Update the copy, reapply the colour |
| Claude for Mac | Each profile's running Claude was started with its own Claude Code folder (a Claude started with another account's setting puts new Code sessions in that account) | Restart it |
| Bridge | On, running, no untested Claude Code version, socket folder writable | Turn on, trust the version, show the log |
| Updates | `gh` installed and signed in (until updates come from the website) | Get gh… |

It runs once 20 seconds after launch; the menu item then shows how many things need a look. **Copy Report** puts a plain-text summary on the clipboard for a GitHub issue: paths and versions, no account names or emails. Every check only reads; nothing changes until you click a fix.

## Updates

Updates use **Sparkle**, the standard updater for Mac apps outside the App Store. The app reads its feed from the latest GitHub release (`SUFeedURL` in `Resources/Info.plist`: `…/releases/latest/download/appcast.xml`) at launch and every 6 hours. `scripts/release.sh` writes that `appcast.xml` and attaches it to each release, pointing at the release's zip.

Before installing, Sparkle checks the zip's **Ed25519 signature** against the public key built into the app (`SUPublicEDKey`, the same release key as `Sources/BridgeCore/ReleaseKey.swift`). Then it replaces the app and relaunches it.

Settings → General → Updates turns automatic checks and automatic installs on or off. A build without a feed URL falls back to downloading releases with the GitHub CLI (`gh`).

### Releasing

```bash
scripts/release.sh 0.3.0 "What changed"
```

This runs the tests, sets the version, builds, signs and notarizes the app and the DMG, zips the app, and signs the zip with the release key. The private key is in the login Keychain as "Claude Bridge release key"; create it with `swift scripts/release-key.swift ensure`. It then writes the Sparkle `appcast.xml`, commits, tags, pushes, creates the GitHub release with the zip, its `.sig`, the DMG and the appcast, and updates the Homebrew cask. It stops if the notarization profile doesn't work. Back up that Keychain item: without it, no new release can be signed for installed copies.

Releases are signed with the maintainer's Developer ID Application certificate and notarized (see Public download below). Without that certificate, `build-app.sh` falls back to an Apple Development certificate or an ad hoc signature, which only suit your own Macs.

CI (`.github/workflows/ci.yml`) builds and tests every push to `main`. Note that macOS runners use GitHub Actions minutes faster than Linux ones on private repositories.

## Accounts (optional)

Users can sign in to Claude Bridge with Apple or Google, like Tailscale. It's optional, and every feature works without it. Signing in records which Macs and app versions use Claude Bridge, in a `devices` table, so the project knows its users. While `SupabaseURL` and `SupabaseAnonKey` in `Resources/Info.plist` are empty, sign-in is off.

How it works:
- **Sign-in:** Supabase Auth with Apple or Google, PKCE through the browser, redirecting to `claudebridge://auth-callback`.
- **Data:** the app keeps only the refresh token, in the Keychain.
- **Schema:** `supabase/migrations/`, one `devices` table with row-level security, so each user sees only their own rows.

To set it up:
1. Create a Supabase project, and turn on the Apple and Google providers.
2. Add `claudebridge://auth-callback` to the redirect URLs.
3. Push the schema:
   ```bash
   supabase link --project-ref <ref>
   supabase db push
   ```
4. Put the project URL and the anon key in `Resources/Info.plist`. For a quick test, set `CLAUDE_BRIDGE_SUPABASE_URL` and `CLAUDE_BRIDGE_SUPABASE_ANON_KEY` in the environment instead.

## Public download

`scripts/release.sh` now also makes a DMG with the app and an Applications link, via `scripts/make-dmg.sh`. For a download that opens on any Mac without warnings:

1. **Developer ID certificate:** in Xcode → Settings → Accounts → Manage Certificates → **+** → *Developer ID Application*. `build-app.sh` uses it automatically, with the hardened runtime and a timestamp. Without it, it signs with your Apple Development certificate, which only suits your own Macs.
2. **Notarization credentials**, stored once:
   ```bash
   xcrun notarytool store-credentials claude-bridge --key AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER-ID>
   ```
   The key is an App Store Connect team API key with the Developer role. `scripts/release.env` sets `NOTARY_PROFILE=claude-bridge`, so `scripts/release.sh` uses it. The app and the DMG are notarized and stapled.
3. **Website:** set `PUBLIC_BASE_URL` in `scripts/release.env`, e.g. `https://claudebridge.app/download`. Each release then:
   - builds the feed address (`$PUBLIC_BASE_URL/appcast.xml`) into the app;
   - writes `build.noindex/site/` for you to upload to that address. It holds the DMG, a fixed-name `Claude-Bridge.dmg` for your "Download" link, the signed update zip, `appcast.xml` and a basic `index.html` download page.
4. **Updates for public users** run through **Sparkle 2**, bundled and signed with the app. It checks the appcast every 6 hours, verifies each update's Ed25519 signature against `SUPublicEDKey` (the same release key as before), and installs it with its usual dialog. Builds without a feed address keep updating from the private GitHub repository through `gh`.

Builds are universal (Apple silicon and Intel) and need macOS 14 or later.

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
- `Sources/ClaudeBridge/`: the SwiftUI app (menu bar extra, Settings, welcome and New Profile windows).
- `scripts/build-app.sh`: bundles, signs and optionally installs the app.
- `scripts/make-icon.swift`: draws `Resources/AppIcon.icns` and `docs/icon.png`.
- `scripts/release.sh`, `scripts/release-key.swift`: releases and their signing key.

Settings live in `~/Library/Application Support/ClaudeBridge/config.json`.

Tested with Claude Code 2.1.347 on macOS 27.3.
