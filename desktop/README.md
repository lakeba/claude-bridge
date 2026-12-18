# Claude Bridge for Linux and Windows

One app for both systems, with the features of the Mac app. It is in development: there is no release yet, only test packages.

- `core/`: the engine, in Rust. It follows the Mac app's `Sources/BridgeCore` and uses the same file formats, messages and encryption, so a Mac and a PC can pair.
- `app/`: the window and tray icon ([Tauri 2](https://tauri.app)). The window is plain HTML, CSS and JavaScript in `app/ui`, without a build step.

| | Linux | Windows |
| --- | --- | --- |
| Sessions reach each other through | sockets | named pipes, opened with a key |
| `claude-work` is | an alias in the shell's file | a small `.cmd` file |
| Pairing keys are in | a file only you can read | Credential Manager |
| Settings | `~/.config/claude-bridge` | `%APPDATA%\claude-bridge` |
| Package | `.deb` (Ubuntu, Debian) | installer, not signed yet |

## Work on it

Install [Rust](https://rustup.rs), and on Linux the packages listed in `.github/workflows/desktop.yml`.

```sh
cargo test                      # the engine, with a whole bridge between two pretend accounts
app/dev/serve.sh                # the window in a browser, with pretend data
cd app && npx @tauri-apps/cli@2 build   # the package for this system
```

On a Mac the app only starts for development, and must be given its own home folder: `HOME=$(mktemp -d) CLAUDE_BRIDGE_DEV=1 cargo run`.

GitHub Actions builds the packages for x64 and ARM at every push; they are attached to the run.
