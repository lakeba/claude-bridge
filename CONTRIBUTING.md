# Contributing

Thanks for helping. Issues and pull requests are welcome.

## Before you open an issue

Open **Claude Bridge → Doctor…** first. It checks Claude, every profile, the bridge and updates, and fixes the common problems with one click. If it doesn't, **Copy Report** and paste the report into the issue.

## Building

Needs macOS 14+ and Xcode 16 or later (Swift 6 toolchain).

```bash
swift build          # build
swift test           # run the tests
scripts/build-app.sh --install   # build the app bundle and install it in /Applications
```

`ClaudeBridge --snapshot <folder>` renders the menu and every window to PNGs without starting the bridge, handy for UI changes.

## Pull requests

- One change per pull request, with a short description of what and why.
- Add or update tests in `Tests/BridgeCoreTests` for anything in `BridgeCore`.
- `swift test` must pass; CI runs it on every push.
- Keep profiles compatible with [claude-multiprofile](https://github.com/jmdarre-v/claude-multiprofile): same registry, launcher and alias formats.
- The bridge relies on undocumented parts of Claude Code. Changes there must keep the version guard, allow lists and loop protection intact.

The [guide](docs/GUIDE.md) explains the project layout.

Pull requests need agreement to the [Contributor Licence Agreement](CLA.md): you keep the copyright in your work, and the maintainer may release it under the project's current or future licences. Tick the box in the pull request template; CI checks it.
