import SwiftUI
import BridgeCore

struct NewProfileView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var request = NewProfileRequest(name: "")
    @State private var created = false

    private var problem: String? {
        request.name.isEmpty ? nil : ProfileNaming.validate(request.name, existing: model.profiles)
    }
    private var plan: ProfilePlan { ProfileManager.plan(request) }

    var body: some View {
        if model.canAddProfile || created { form } else {
            ProLock(model: model, feature: .unlimitedProfiles,
                    detail: "The free plan has the Default profile plus one more.")
                .frame(width: 520, height: 300)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Claude profile").font(.title2.weight(.semibold))
            Text("A profile is a separate Claude account on this Mac, with its own sign-in, chats, settings and tools. It uses the same folders as claude-multiprofile, so both tools see it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            Form {
                TextField("Name", text: $request.name, prompt: Text("work, personal, client-acme"))
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }

                Section("Apps") {
                    OptionToggle("Claude Desktop", isOn: $request.desktop,
                                 detail: "The Claude app, with its own sign-in, chats, projects and connectors for this profile.")
                    OptionToggle("Claude Code", isOn: $request.code,
                                 detail: "The claude command in Terminal (and the Code tab of this profile's Desktop app), with its own settings, memory and sign-in.")
                    OptionToggle("Own copy of Claude", isOn: $request.ownCopy,
                                 detail: "A private copy of Claude.app for this profile (a few MB). Clicking the profile brings its window forward instead of opening another, and it can have its own Dock colour. Claude Bridge keeps it up to date.")
                        .disabled(!request.desktop)
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Dock colour") { ColorSwatches(selection: $request.color) }
                        Text("Tints Claude's icon in the Dock for this profile, so you can tell its window apart. Needs its own copy of Claude.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!request.desktop || !request.ownCopy)
                }
                Section("Setup") {
                    OptionToggle("Copy my Claude Code setup", isOn: $request.seedCodeSetup,
                                 detail: "Brings over your settings, CLAUDE.md, skills, commands, agents, hooks, plugins and MCP servers from ~/.claude. Never your conversations, history or sign-in.")
                        .disabled(!request.code)
                    OptionToggle("Copy my Desktop MCP connectors", isOn: $request.copyDesktopConnectors,
                                 detail: "Adds the connectors from your default Claude Desktop to this profile.")
                        .disabled(!request.desktop)
                    if request.copyDesktopConnectors && request.desktop {
                        Text("Connector settings are copied as they are, including any API keys or tokens they hold, which belong to your default account.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    OptionToggle("Separate GitHub CLI login", isOn: $request.isolateGitHub,
                                 detail: "gh commands run by Claude in this profile use their own GitHub account. Sign in once with gh auth login inside the profile.")
                        .disabled(!request.code)
                }
                Section("Will create") {
                    if let d = plan.dataDir { PathRow(label: "Desktop data", path: d) }
                    if let l = plan.launcherPath { PathRow(label: "Launcher", path: l) }
                    if let c = plan.configDir { PathRow(label: "Code folder", path: c) }
                    if let a = plan.aliasName, let rc = plan.rcPath {
                        PathRow(label: "Command", path: "\(a)  (in \(ProfileManager.tildify(rc)))")
                    }
                    if let g = plan.ghConfigDir { PathRow(label: "GitHub CLI", path: g) }
                }
            }
            .formStyle(.grouped)
            .frame(height: 470)   // scrolls, so the window fits smaller screens

            if created {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Profile created", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    ForEach(model.lastNotes, id: \.self) { Text("• \($0)").font(.caption) }
                    if request.desktop {
                        Text("Sign in: open the profile, choose “Continue with email” and type the code from the email. Signing in with Google needs every other Claude window quit first.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if model.cliPath != nil && request.desktop && !request.ownCopy {
                        Button("Finish with claude-multiprofile doctor --fix") { model.runCLI(["doctor", "--fix"]) }
                            .controlSize(.small)
                            .help("Gives the profile its own copy of Claude, so its Dock icon focuses the open window and updates are managed by the launcher.")
                    }
                }
            } else if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(created ? "Close" : "Cancel") { close() }.keyboardShortcut(.cancelAction)
                if !created {
                    Button("Create Profile") {
                        created = model.createProfile(request)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.name.isEmpty || problem != nil || !(request.desktop || request.code))
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { model.lastError = nil }
    }

    private func close() {
        request = NewProfileRequest(name: "")
        created = false
        dismiss()
    }
}

struct PathRow: View {
    let label: String
    let path: String
    var body: some View {
        LabeledContent(label) {
            Text(ProfileManager.tildify(path)).font(.caption.monospaced()).textSelection(.enabled)
                .lineLimit(2).multilineTextAlignment(.trailing)
        }
    }
}

/// A switch with a short explanation under its title.
struct OptionToggle: View {
    let title: String
    @Binding var isOn: Bool
    let detail: String
    init(_ title: String, isOn: Binding<Bool>, detail: String) {
        self.title = title
        self._isOn = isOn
        self.detail = detail
    }
    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
