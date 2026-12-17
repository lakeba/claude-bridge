<p align="center">
  <img src="docs/icon.png" width="128" alt="Claude Bridge icon">
</p>

<h1 align="center">Claude Bridge</h1>

<p align="center">
  <b>All your Claude accounts on one Mac. Side by side. Talking to each other.</b><br>
  A tiny menu bar app for people who use Claude for work, for themselves, and for clients.
</p>

<p align="center">
  macOS 14+ · Apple silicon &amp; Intel · Claude Desktop &amp; Claude Code
</p>

---

## Stop signing out

Your work account is in one window and your personal account in another. A client's account needs a third. Claude only knows one account at a time, so you sign out, sign in, lose your place, and start again.

**Claude Bridge gives every account its own Claude**: its own sign-in, chats, settings, skills and tools. They all run at the same time, one click away in your menu bar.

## What you get

### 🧑‍💼 One profile per account
Create a profile in seconds: give it a name, pick Claude Desktop, Claude Code or both, and you're done. Each profile is fully separate, so nothing leaks between work and personal: not chats, not memory, not `CLAUDE.md`, not sign-ins.

<p align="center"><img src="docs/new-profile.png" width="460" alt="Creating a new profile"></p>

### 🎨 Tell them apart at a glance
Give each profile its own colour. Its Claude icon in the Dock is tinted to match, and the Claude Bridge menu bar icon shows a coloured dot for every account that's open.

<p align="center"><img src="docs/menubar-dots.png" width="180" alt="Menu bar icon with a dot per open profile"></p>

### 🌉 Let your Claude sessions talk across accounts
Claude Code sessions can already message each other, but only within one account. Claude Bridge connects them **across accounts**: your work session can ask your personal one for something and get the answer back. You decide exactly which sessions may talk.

### ✉️ Message any session from the menu bar
Send a note to any running Claude Code session, in any account, and read its reply right in Claude Bridge, with a notification when it answers.

### 🛟 It looks after the fiddly parts
- **Right account, every time.** Open a profile from the Dock or Spotlight the "wrong" way and Claude Bridge quietly reopens it on the right account.
- **Account checks.** It warns you if two profiles are signed in to the same Claude account.
- **Claude updates.** Each profile's copy of Claude is kept up to date for you.
- **Claude Bridge updates.** The app updates itself, and checks every update's signature before installing it.

### 🤝 Plays well with claude-multiprofile
Already using [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile)? Your profiles show up right away. Both tools share the same files, so you can use either, or both.

## Free and Pro

| | Free | Pro |
|---|:---:|:---:|
| Profiles for Claude Desktop & Claude Code | Default + 1 | Unlimited |
| Dock colours, menu bar dots | ✓ | ✓ |
| Bridge between accounts | 2 accounts | Unlimited |
| Message any session from the menu bar | | ✓ |
| Automatic updates | ✓ | ✓ |

Pro is coming soon. Builds that aren't linked to an account have every feature unlocked.

## Install

1. Download **Claude-Bridge-<version>.dmg** from the [latest release](https://github.com/lakeba/claude-bridge/releases/latest).
2. Open it and drag **Claude Bridge** to **Applications**.
3. Open it. Its icon appears in the menu bar, at the top right of your screen.

<p align="center"><img src="docs/install.png" width="560" alt="The Claude Bridge installer window"></p>

> **First launch:** until public builds are notarized by Apple, macOS asks you to confirm the app once. The installer window shows how: **System Settings → Privacy & Security → Open Anyway**.

Prefer to build it yourself? `scripts/build-app.sh --install`

## Good to know

- **Unofficial.** Claude Bridge is an independent tool, not made by or affiliated with Anthropic. It uses Claude's own supported options to keep accounts separate. The bridge between sessions relies on parts of Claude Code that aren't documented, so it **pauses itself** when it sees a Claude Code version it hasn't checked.
- **Private by design.** Your chats and sign-ins never pass through Claude Bridge. Messages between your sessions stay on your Mac, and the log records only who wrote to whom, never what was said.
- **Your Claude is untouched.** Claude Bridge never edits Claude itself. Profiles live alongside your existing setup.

## Learn more

The **[User and developer guide](docs/GUIDE.md)** covers everything in detail: profiles, the bridge and its safety rules, accounts and Pro, updates, releasing, and the project layout.

---

<p align="center"><sub>Made with ❤️ and Claude Code.</sub></p>
