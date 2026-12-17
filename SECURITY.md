# Security policy

## Reporting a vulnerability

Please **don't open a public issue** for a security problem. Use GitHub's private reporting instead: **Security → Report a vulnerability** on this repository. You'll get an answer within a week.

Include what you found, how to reproduce it, and the Claude Bridge and Claude Code versions (**Doctor… → Copy Report** gives both).

## Supported versions

Only the latest release gets fixes. Claude Bridge updates itself, so most people are already on it.

## What Claude Bridge does, so you can judge the risk

- It runs only on your Mac, as you, with no extra privileges. It has no server; nothing you type to Claude passes through it.
- It joins Claude Code's own local session messaging (Unix sockets in `/tmp/cc-socks`) to pass messages **between accounts**, only between sessions you allowed, with rate limits and loop protection.
- It never reads Claude's sign-in tokens, cookies or `.key` files.
- Updates are installed only when their Ed25519 signature matches the key built into the app.
- The log records who talked to whom, not what was said, unless you turn that on.

Issues in Claude, Claude Code or Claude for Mac themselves go to Anthropic: <https://www.anthropic.com/responsible-disclosure-policy>.
