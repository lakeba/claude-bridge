# Platform wording: Mac, Windows and Linux

Today only the **Mac** app can be downloaded. The Windows and Linux app is being built, so every
public text says **"Mac available now, Windows and Linux coming soon"**, with no Windows or Linux
download button and no date.

When the Windows and Linux packages are in a release, change one place per asset:

| Asset | Where | Change |
|---|---|---|
| Website | `website/index.html`, first script: `const WINLINUX = "soon"` | Set it to `"out"`. The pills, the notes under the download buttons, two FAQ answers and the footer switch, and the Windows and Linux pills link to the latest release. |
| Website, search and share text | `website/index.html`, `<meta name="description">` and `og:description` | By hand: "for Mac, Windows and Linux". |
| Demo video | `scripts/demo/` | `PLATFORMS=out node render.cjs app.mp4 && PLATFORMS=out ./assemble.sh app.mp4`. The end card shows all three as available and the voice uses the line `l8out` (already recorded in `audio/`). Captions, poster and thumbnail are rewritten. |
| Social picture | `scripts/make-social-image.swift`: `windowsAndLinuxOut` | Set it to `true`, run `swift scripts/make-social-image.swift`, then upload `website/assets/social.png` again in the repository's Settings → Social preview. |
| README | `README.md`: the "coming soon" badge, the **Mac / Windows and Linux** line under the badges, and the first paragraph of **Install** | By hand, with the real download links. |
| Guide | `docs/GUIDE.md`: the **Platforms** note at the top | By hand. The guide still describes the Mac app; Windows and Linux need their own sections. |
| GitHub | Repository description and topics | By hand (add `windows`, `linux`). |

Also worth a look then, because they say "Mac" where "computer" would be right once sessions move
between systems: `website/pair/index.html`, the website's "Bring here" and "Between your Macs"
texts, and the video's last scene and voice line `l7`.

If the demo video's length changes, update "74 s" in `website/index.html`, "74 seconds" in
`README.md`, and the chapter buttons (`assemble.sh` prints where each scene starts).
