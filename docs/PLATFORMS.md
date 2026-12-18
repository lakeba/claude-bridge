# Platform wording: Mac, Windows and Linux

Where things stand, and the one place per asset to change at each step.

| State | Meaning | Wording |
|---|---|---|
| soon | Only the Mac app can be downloaded | "Mac available now, Windows and Linux coming soon" |
| **test** (now, since 2026-12-19) | A test version for Windows and Linux is published as a pre-release | "Mac available now. Windows and Linux: try the test version." |
| out | Windows and Linux packages are fully released | "For Mac, Windows and Linux" |

Rules that hold in every state:
- The Mac download stays the main button.
- Windows and Linux links never go to `/releases/latest`: that is the Mac app and its update
  feed. They go to the page of their own release (now
  `https://github.com/lakeba/claude-bridge/releases/tag/desktop-v0.1.0-preview.1`).
- Linux means Ubuntu and Debian.
- While it's a test version, say so plainly: the Windows installer isn't signed, it doesn't
  update itself, it was tested on Ubuntu 26.04 and Windows 11 on ARM with test accounts, the
  Intel and AMD versions have hardly been used, and pairing with a Mac is untested.

## Where each asset stands

| Asset | State now | Where to change it |
|---|---|---|
| Website | test | `website/index.html`, first script: `WINLINUX` and `WL_URL`. A new test version: change `WL_URL` only. Full release: set `WINLINUX = "out"` and `WL_URL` to the page with the packages; the pills, notes, two FAQ answers and footer switch, and the "Test version" section (`#preview`) is hidden. Then remove that section and rewrite the page's own text to the "out" wording. |
| Website, search and share text | test | `website/index.html`, `<meta name="description">` and `og:description`, by hand. |
| README | test | `README.md`: the badge, the **Mac / Windows and Linux** line under the badges, and the first paragraph of **Install**. By hand. |
| Guide | test | `docs/GUIDE.md`: the **Platforms** note at the top. By hand. The guide describes the Mac app; Windows and Linux need their own sections for the full release. |
| Demo video | soon | `scripts/demo/`: `PLATFORMS=out node render.cjs app.mp4 && PLATFORMS=out ./assemble.sh app.mp4`. The end card then shows all three as available and the voice uses line `l8out` (already recorded). Captions, poster and thumbnail are rewritten. There is no "test" variant: it stays "coming soon" until the full release unless asked. |
| Social picture | soon | `scripts/make-social-image.swift`: `windowsAndLinuxOut = true`, run it, then upload `website/assets/social.png` in the repository's Settings → Social preview. |
| GitHub description and topics | soon | By hand (add topics `windows`, `linux` at the full release). |

Also worth a look at the full release, because they say "Mac" where "computer" would be right once
sessions move between systems: `website/pair/index.html`, the website's "Bring here" and "Between
your Macs" texts, and the video's last scene and voice line `l7`.

If the demo video's length changes, update "74 s" in `website/index.html`, "74 seconds" in
`README.md`, and the chapter buttons (`assemble.sh` prints where each scene starts).
