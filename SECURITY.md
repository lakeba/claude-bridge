# Security policy

## Reporting a vulnerability

Please **don't open a public issue** for a security problem. Use GitHub's private reporting instead: **Security → Report a vulnerability** on this repository. You'll get an answer within a week.

Include what you found, how to reproduce it, and the Claude Bridge and Claude Code versions (**Doctor… → Copy Report** gives both).

## Supported versions

Only the latest release gets fixes. Claude Bridge updates itself, so most people are already on it.

## What Claude Bridge does, so you can judge the risk

- It runs only on your Mac, as you, with no extra privileges. Nothing you type to Claude passes through it.
- **Bring Here** (sessions from another Mac) is the only part that uses a server: a relay on Supabase that stores encrypted messages and transfer files between paired Macs. Everything is encrypted on the Mac before it leaves (X25519 key agreement, AES-GCM), so the relay sees only ciphertext, device names and timestamps. Each Mac signs in anonymously; Row Level Security lets a Mac read only what belongs to its own pairs. Macs pair with a one-time link plus a six-digit code you check on both screens. If you never pair a Mac, Claude Bridge never contacts the relay.
- It joins Claude Code's own local session messaging (Unix sockets in `/tmp/cc-socks`) to pass messages **between accounts**, only between sessions you allowed, with rate limits and loop protection.
- It never reads Claude's sign-in tokens, cookies or `.key` files.
- Updates are installed only when their Ed25519 signature matches the key built into the app.
- The log records who talked to whom, not what was said, unless you turn that on.

Issues in Claude, Claude Code or Claude for Mac themselves go to Anthropic: <https://www.anthropic.com/responsible-disclosure-policy>.
