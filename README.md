<p align="center">
  <img src="docs/icon.png" width="120" alt="Claude Bridge icon">
</p>

<h1 align="center">Claude Bridge</h1>

<p align="center">
  <b>One mind. Many Claudes. Every account.</b><br>
  Run Claude across all your accounts, in Claude Desktop and in the terminal, at the same time,<br>
  and orchestrate them as one team from a single plan.
</p>

<p align="center">
  <a href="https://github.com/lakeba/claude-bridge/actions/workflows/ci.yml"><img src="https://github.com/lakeba/claude-bridge/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://lakeba.github.io/claude-bridge/"><img src="https://img.shields.io/badge/website-claude--bridge-c9643c" alt="Website"></a>
  <a href="https://github.com/lakeba/claude-bridge/releases/latest"><img src="https://img.shields.io/github/v/release/lakeba/claude-bridge?color=c9643c&label=download" alt="Download"></a>
  <a href="https://github.com/lakeba/claude-bridge/stargazers"><img src="https://img.shields.io/github/stars/lakeba/claude-bridge?style=flat&color=c9643c" alt="Stars"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-555" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-universal-555" alt="Universal">
  <img src="https://img.shields.io/badge/Windows%20%26%20Linux-test%20version-e0a23a" alt="Windows and Linux: test version">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2ea44f" alt="MIT License"></a>
</p>

<p align="center">
  <b>Free and open source</b> · Claude Desktop · Claude Code · menu bar app<br>
  <!-- Platforms: see docs/PLATFORMS.md --><b>Mac:</b> available now · <b>Windows and Linux:</b> <a href="https://github.com/lakeba/claude-bridge/releases/tag/desktop-v0.1.0-preview.1">try the test version</a>
</p>

<p align="center">
  <a href="https://lakeba.github.io/claude-bridge/#demo"><img src="website/assets/demo-thumb.jpg" width="820" alt="Watch the one-minute demo video of Claude Bridge"></a><br>
  <sub><a href="https://lakeba.github.io/claude-bridge/#demo">Watch the demo (74 seconds)</a> · <a href="website/assets/demo.mp4">download the MP4</a></sub>
</p>

<p align="center">
  <img src="docs/orchestra.gif" width="820" alt="One lead session sends tasks through Claude Bridge to Claude sessions in four accounts, and the results flow back">
</p>

---

## The idea

A single Claude conversation is powerful. **A team of Claudes working on one plan is a different league.**

Picture the shape of real work. One Claude researches in your work account, another builds the feature in your personal account, a third runs the tests against a client's environment, and a fourth reviews and writes it up. All of them run at once, each with its own context, tools and permissions. They report to **one lead**: you, and a lead Claude session that holds the plan.

Until now, that hit a wall. Claude knows one account at a time, and Claude Code sessions can only talk to sessions in the **same** account. Claude Bridge removes both limits:

1. **Every account runs side by side,** each in its own Claude Desktop and its own Claude Code, fully separate and all open at once.
2. **Every session can reach every other,** across accounts and apps, through one bridge that you control.

```mermaid
flowchart LR
    you(["🧠 You<br/>vision & decisions"]) --> lead["Lead session<br/>holds the plan"]
    lead <--> bridge{{"🌉 Claude Bridge<br/>routes across accounts"}}

    subgraph work ["💼 Work account"]
        w1["Claude Desktop<br/>research & docs"]
        w2["Claude Code<br/>backend"]
    end
    subgraph personal ["🏠 Personal account"]
        p1["Claude Code<br/>builds the feature"]
    end
    subgraph client ["🤝 Client account"]
        c1["Claude Code<br/>runs the tests"]
        c2["Claude Desktop<br/>client-facing notes"]
    end

    bridge <--> w1 & w2
    bridge <--> p1
    bridge <--> c1 & c2

    classDef hub fill:#c9643c,color:#fff,stroke:#a44f2e;
    classDef mind fill:#fff4ec,stroke:#c9643c,color:#3a2a22;
    class bridge hub;
    class you,lead mind;
```

## Why it matters

**Parallel, not sequential.** One session does one thing at a time. A coordinated team does the whole job at once, and the lead only waits for the slowest piece.

```mermaid
gantt
    title Illustrative: the same feature, one session vs. an orchestrated team
    dateFormat HH:mm
    axisFormat %H:%M
    section One session
    Research            :a1, 09:00, 60m
    Build               :a2, after a1, 90m
    Test                :a3, after a2, 45m
    Review & write-up   :a4, after a3, 45m
    section Orchestrated
    Plan (lead)                     :b0, 09:00, 15m
    Research (Work · Desktop)       :b1, after b0, 60m
    Build (Personal · Code)         :b2, after b0, 90m
    Test as it lands (Client · Code):b3, 09:45, 75m
    Review (Team · Desktop)         :b4, 10:30, 30m
```

*The timings are an example, not a benchmark: how much faster depends on how parallel the work is.*

**Right context, right account.** Each account keeps its own knowledge, connectors, MCP servers, skills, GitHub login and billing. Work data stays in work, client data stays with the client, and **no context leaks**. The lead coordinates through messages, not by mixing everything into one chat.

**Every surface in play.** Claude Desktop for research, documents and connectors. Claude Code in the terminal for code, tests and automation. Both, in every account, all talking.

## How a request flows

```mermaid
sequenceDiagram
    autonumber
    actor You
    participant Lead as Lead session<br/>(Personal · Claude Code)
    participant Bridge as 🌉 Claude Bridge
    participant Work as Work · Claude Desktop
    participant Client as Client · Claude Code

    You->>Lead: "Ship the export feature"
    Lead->>Bridge: @Research: what does the API allow?
    Lead->>Bridge: @Tests: run the suite on the client's staging
    par Fan out
        Bridge->>Work: task (from "Lead" in personal)
        Bridge->>Client: task (from "Lead" in personal)
    end
    Work-->>Bridge: findings
    Client-->>Bridge: 2 failures, details attached
    Bridge-->>Lead: replies, routed back automatically
    Lead->>You: plan, results, decision needed
```

You stay in charge: sessions only talk if **you** tick them as allowed, and Claude Code never treats a message from another session as your approval.

## Everything in the box

| | |
|---|---|
| 🧑‍💼 **Profiles** | One per account, for Claude Desktop, Claude Code or both. Created in seconds; fully isolated sign-in, chats, settings, memory, skills and tools. |
| 🌉 **The bridge** | Sessions in different accounts message each other with Claude Code's own `SendMessage`: `@Session name: …`, and replies come back by themselves. |
| ✉️ **Message any session** | Write to any running session from the menu bar and read its reply there, with a notification. |
| 🎨 **Colours** | Each profile gets a tinted Claude icon in the Dock, and the menu bar shows a coloured dot for every account that's open. |
| 🛟 **Right account, always** | A profile opened the wrong way is reopened on the right account automatically; two profiles signed in to the same account trigger a warning. |
| 👋 **Guided start** | A welcome window on first launch shows where Claude Bridge lives in the menu bar and walks you through the next steps: install Claude, add your other account, pair your other Mac. |
| 🔄 **Always current** | Claude Bridge updates itself with Sparkle, in one click or fully automatically, and installs an update only if its signature matches the key built into the app. Each profile's copy of Claude is kept up to date too. |
| 🔒 **Safe by default** | Per-account allow lists, rate limits, loop protection, a version guard, and logs that record who talked to whom, never what was said. |
| 📊 **Usage** | What Claude Code used in each account, by day, project and model, priced at API rates, with weekly budgets that notify you and a CSV export. |
| ↔️ **Move sessions** | Continue a Claude Code session in another account to spread spending: it appears in that account's Claude for Mac or opens in Terminal, with a cost estimate first. |
| 🧩 **Plugins side by side** | Every profile's Claude Code plugins in one window: drag one across to copy or update it, with undo. Or let a profile follow another and stay in step. Plugins that run code ask first. |
| 🧹 **Clean up** | Archive or delete old scheduled-task runs, empty, broken and unused sessions from each Claude's Code sidebar. |
| 🩺 **Doctor** | One window checks Claude, every profile, the bridge and updates, fixes the common problems with one click, and copies a report for an issue. |
| 🤝 **claude-multiprofile compatible** | Shares its files with [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile): profiles made in either tool work in both. |

## What people orchestrate

```mermaid
mindmap
  root((One plan,<br/>many Claudes))
    Software
      Build in one account, test in another
      A reviewer session that never wrote the code
      Migrations across client repos
    Consulting
      One session per client, one lead across them
      Client data stays in the client's account
    Research
      Parallel deep dives, merged by the lead
      Desktop connectors + Code analysis
    Operations
      Monitors that report to a lead
      Runbooks executed in the right account
```

## Free and open source

Claude Bridge is **free, with every feature included**, and **open source under the [MIT License](LICENSE)**. Read the code, build it yourself, change it, share it. Issues and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md), and report security problems privately as [SECURITY.md](SECURITY.md) explains.

## Install

Claude Bridge runs on **Mac** today (macOS 14 or later, Apple silicon and Intel). For **Windows and Linux** (Ubuntu and Debian) there is a first [test version](https://github.com/lakeba/claude-bridge/releases/tag/desktop-v0.1.0-preview.1): it has accounts side by side, messages between accounts, moving sessions, pairing computers, usage and plugins. It's early: the Windows installer isn't signed yet, it doesn't update itself, the Intel and AMD versions have hardly been used, and pairing with a Mac is untested.

1. Download **Claude-Bridge-&lt;version&gt;.dmg** from the [website](https://lakeba.github.io/claude-bridge/) or the [latest release](https://github.com/lakeba/claude-bridge/releases/latest).
2. Open it and drag **Claude Bridge** to **Applications**.
3. Open it. A welcome window shows where its icon lives in the menu bar, at the top right of your screen, and the next steps. It also turns on **Open at Login**; untick it there if you'd rather not.

<p align="center"><img src="docs/install.png" width="440" alt="The Claude Bridge installer window">&nbsp;&nbsp;<img src="docs/welcome.png" width="300" alt="The Claude Bridge welcome window with its next steps"></p>

> Claude Bridge is signed with a Developer ID and notarized by Apple, so it opens like any other app. It keeps itself up to date: new versions are offered in one click, or installed automatically if you turn that on in Settings → General.

## Getting started in five minutes

1. **Add an account.** Menu bar → **New Profile…**, give it a name (say *Work*), pick a Dock colour.
   <br><sub>Each profile gets its own Claude in the Dock and its own `claude-work` command in the terminal.</sub>
2. **Sign in once.** Open the new profile's Claude and sign in to that account. Repeat for each account.
   <br><sub>The menu bar shows a coloured dot for every account that's open.</sub>
3. **Start sessions.** Run `claude` (or `claude-work`) in the projects you want, and give each a name with `/rename`.
4. **Allow who may talk.** Menu bar → tick the sessions that may reach other accounts.
   <br><sub>Nothing crosses accounts until you tick it.</sub>
5. **Give your lead a plan.** In your lead session: *"Ask @Tests to run the suite and @Research to check the API, then summarise."*
   <br><sub>Replies come back to the lead by themselves.</sub>

Something off? Menu bar → **Doctor…** checks everything and fixes what it can.

With Homebrew:

```bash
brew trust lakeba/tap
brew install --cask lakeba/tap/claude-bridge
```

Claude Bridge then updates itself. To update it through Homebrew instead, use `brew upgrade --greedy claude-bridge` (plain `brew upgrade` skips apps that update themselves).

Prefer to build it yourself? `scripts/build-app.sh --install`. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Good to know

- **Unofficial.** Claude Bridge is an independent tool, not made by or affiliated with Anthropic. It keeps accounts apart with Claude's own supported options. The bridge relies on parts of Claude Code that aren't documented, so it **pauses itself** when it sees a Claude Code version it hasn't checked.
- **Private by design.** Your chats and sign-ins never pass through Claude Bridge. Messages between your sessions stay on your Mac.
- **Your Claude is untouched.** Claude Bridge never edits Claude itself. Profiles live alongside your existing setup.
- **You're the conductor.** Sessions only talk when you allow them, each keeps its own permission settings, and messages are never treated as your consent.

## License

[MIT](LICENSE) © 2026 Giuseppe Porcelli. Claude Bridge bundles [Sparkle](https://sparkle-project.org) and builds on the profile format of [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile); see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

"Claude" is a trademark of Anthropic. Claude Bridge is an independent project, not made by, affiliated with or endorsed by Anthropic.

## Learn more

The **[User and developer guide](docs/GUIDE.md)** covers everything in detail: profiles, the bridge and its safety rules, optional sign-in, updates, releasing, and the project layout.
