# Claude Bridge

<img src="docs/icon.png" width="96" align="right" alt="">

A macOS menu bar app for people who use **several Claude accounts on one Mac**.

- **Profiles.** Create, open and remove Claude profiles (Claude Desktop and Claude Code), each with its own sign-in, chats, settings and tools. It uses the same files and folders as [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile), so profiles made by either tool work in both.
- **Bridge.** Lets Claude Code sessions in different accounts message each other with `SendMessage`. Without the bridge, `/list-agents` only shows sessions of the same account.
- **Messages.** Write to any Claude Code session in any account from the menu bar; replies come back to the app, with a notification.

<img src="docs/new-profile.png" width="420" alt="New profile window"> <img src="docs/settings-profiles.png" width="420" alt="Profiles settings">

> Unofficial. The profile half uses `CLAUDE_CONFIG_DIR` and Electron's `--user-data-dir`, like claude-multiprofile. The bridge half uses **undocumented internals** of Claude Code (its session registry and peer socket format). A Claude Code update can break it; the bridge pauses itself when it sees a Claude Code version it has not been tested with.

## Install

Requires macOS 14 or later and Xcode (or the Swift toolchain).

```bash
scripts/build-app.sh --install
```

This builds `build.noindex/Claude Bridge.app`, signs it ad hoc, copies it to `~/Applications` and opens it. After that, the app updates itself (see [Updates](#updates)). The icon appears in the menu bar; there is no Dock icon. Turn on **Settings → General → Open Claude Bridge at login** to keep it running.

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

## Updates

The app checks this repository's GitHub Releases at launch and every 6 hours. Because the repository is private, it downloads through the GitHub CLI (`gh`), which must be installed and signed in (`gh auth login`).

Before installing, it checks the zip's **Ed25519 signature** against the public key built into the app (`Sources/BridgeCore/ReleaseKey.swift`). It then replaces `~/Applications/Claude Bridge.app` and relaunches. The swap runs as its own launchd job, so it finishes after the app quits.

By default a new version shows an **Install** button in the menu; Settings → General → Updates can install updates automatically instead.

Why not Sparkle: Sparkle is the usual updater for Mac apps outside the App Store, but it needs a feed and downloads it can fetch without signing in. A private repository's release files need a GitHub token, and passing that token through GitHub's download redirects is unreliable. `gh` already handles that sign-in.

### Releasing

```bash
scripts/release.sh 0.3.0 "What changed"
```

This runs the tests, sets the version, builds the app, zips it, and signs the zip with the release key. The private key is in the login Keychain as "Claude Bridge release key"; create it with `swift scripts/release-key.swift ensure`. It then commits, tags, pushes and creates the GitHub release with the zip and its `.sig`. Back up that Keychain item: without it, no new release can be signed for installed copies.

The app is signed ad hoc. For a notarized build, which would let it open on another Mac without a Gatekeeper prompt, add a Developer ID identity to `build-app.sh` and run `xcrun notarytool` in `release.sh`.

CI (`.github/workflows/ci.yml`) builds and tests every push to `main`. Note that macOS runners use GitHub Actions minutes faster than Linux ones on private repositories.

## Accounts and Pro

Users sign in to Claude Bridge, like Tailscale, with Apple or Google in the browser. That tells you who your users are and which Macs they run the app on. **Pro** unlocks:
- messages from the menu bar;
- more than two profiles;
- the bridge across three or more accounts.

The free plan keeps the bridge, two profiles and updates.

While `SupabaseURL` and `SupabaseAnonKey` in `Resources/Info.plist` are empty, accounts are off and every feature is available. That's how development builds run.

How it fits together:
- **Supabase** handles sign-in (Apple, Google, PKCE through the browser, redirecting to `claudebridge://auth-callback`) and the tables:
  - `devices`: who runs the app, which version, on which Mac;
  - `subscriptions`: the Pro state, written only by the webhook.
- **Paddle** is the merchant of record, handling checkout, VAT/GST, invoices and cancellations.
- **Edge functions** in `supabase/functions/` connect them:
  - `create-checkout` opens a Paddle checkout tied to the user;
  - `customer-portal` lets users manage or cancel Pro;
  - `paddle-webhook` checks Paddle's signature and updates `subscriptions`.
- **The app** keeps only the refresh token, in the Keychain. It re-checks the plan hourly and when it becomes active, and a known Pro result keeps working offline for 7 days. Feature checks run in the app, so they deter rather than enforce; a determined user could patch the binary.

### Setting it up (one time)

1. **Supabase:** create a project. Then:
   - Authentication → Providers: turn on Apple and Google.
   - URL Configuration: add `claudebridge://auth-callback` to the redirect URLs.
   - Link and push the schema and functions:
     ```bash
     supabase link --project-ref <ref>
     supabase db push
     supabase functions deploy create-checkout customer-portal paddle-webhook
     ```
2. **Paddle** (start in the sandbox):
   - Create the product "Claude Bridge Pro" with a monthly and/or yearly price.
   - Checkout settings: set a default payment link (any page of yours).
   - Developer tools: create an API key, and a notification destination pointing at `https://<ref>.supabase.co/functions/v1/paddle-webhook` for `subscription.*` events.
3. **Secrets** for the functions:
   ```bash
   supabase secrets set PADDLE_ENV=sandbox PADDLE_API_KEY=… PADDLE_WEBHOOK_SECRET=… PADDLE_PRO_PRICE_ID=pri_…
   ```
4. **The app:** put the project URL and the anon (publishable) key in `Resources/Info.plist`. For a quick try without editing it, set `CLAUDE_BRIDGE_SUPABASE_URL` and `CLAUDE_BRIDGE_SUPABASE_ANON_KEY` in the environment.
5. **Free Pro** for yourself or testers: insert a row into `subscriptions` with `status = 'active'` and `plan = 'lifetime'`.

`deno test supabase/functions/_shared/paddle_test.ts` checks the webhook signature code.

## Public download

`scripts/release.sh` now also makes a DMG with the app and an Applications link, via `scripts/make-dmg.sh`. For a download that opens on any Mac without warnings:

1. **Developer ID certificate:** in Xcode → Settings → Accounts → Manage Certificates → **+** → *Developer ID Application*. `build-app.sh` uses it automatically, with the hardened runtime and a timestamp. Without it, it signs with your Apple Development certificate, which only suits your own Macs.
2. **Notarization credentials**, stored once:
   ```bash
   xcrun notarytool store-credentials claude-bridge --apple-id <you> --team-id <TEAMID>
   ```
   Then release with `NOTARY_PROFILE=claude-bridge scripts/release.sh 0.4.0 "…"`. The app and the DMG are notarized and stapled.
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
- `Sources/ClaudeBridge/`: the SwiftUI app (menu bar extra, Settings, New Profile window).
- `scripts/build-app.sh`: bundles, signs and optionally installs the app.
- `scripts/make-icon.swift`: draws `Resources/AppIcon.icns` and `docs/icon.png`.
- `scripts/release.sh`, `scripts/release-key.swift`: releases and their signing key.

Settings live in `~/Library/Application Support/ClaudeBridge/config.json`.

Tested with Claude Code 2.1.347 on macOS 27.3.
