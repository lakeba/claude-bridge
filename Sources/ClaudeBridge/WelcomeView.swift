import SwiftUI
import AppKit
import BridgeCore

/// Shown once, the first time Claude Bridge opens: what it is, where its icon lives, and the
/// next steps for this Mac. Reopened from About in Settings.
struct WelcomeView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Claude Bridge").font(.title2.weight(.semibold))
                    Text("All your Claude accounts on this Mac, in one menu.")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: model.menuBarImage)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                Text("Claude Bridge lives in the menu bar, at the top right of your screen. Click this icon to see your accounts, their sessions and what each has spent today.")
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Next steps").font(.headline)
                step(done: model.claudeInstalled,
                     title: "Install Claude",
                     detail: "Claude for Mac, Claude Code, or both. Sign in once.",
                     button: "Get Claude…") { NSWorkspace.shared.open(URL(string: "https://claude.ai/download")!) }
                step(done: model.profiles.count >= 2,
                     title: "Add your other Claude account",
                     detail: "Each account becomes a profile with its own sign-in. With two, their Claude Code sessions can talk to each other.",
                     button: "New Profile…") { openWindow(id: "new-profile"); activateApp() }
                step(done: !model.relay.paired.isEmpty,
                     title: "Pair your other Mac (optional)",
                     detail: "Bring a Claude Code session from one Mac to another, encrypted end to end.",
                     button: "Invite a Mac…") { model.openInvite() }
            }
            .padding(14)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10))

            Toggle("Open Claude Bridge at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))

            HStack {
                Link("How it works", destination: URL(string: "https://lakeba.github.io/claude-bridge/#demo")!)
                Spacer()
                Button("Get Started") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func step(done: Bool, title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !done {
                Button(button, action: action).controlSize(.small)
            }
        }
    }
}

/// The menu bar icon. It is drawn as soon as the app starts, so it also opens the welcome
/// window on the first launch (the app has no other window at that point).
struct MenuBarLabel: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: model.menuBarImage)
            .task {
                // Developer aid: `--show plugins` opens that window at launch.
                if let i = CommandLine.arguments.firstIndex(of: "--show"), i + 1 < CommandLine.arguments.count {
                    openWindow(id: CommandLine.arguments[i + 1])
                    activateApp()
                    return
                }
                guard model.shouldShowWelcome else { return }
                try? await Task.sleep(for: .milliseconds(600))
                model.welcomeShown()
                openWindow(id: "welcome")
                activateApp()
            }
    }
}

