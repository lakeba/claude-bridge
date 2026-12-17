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
                    Toggle("Claude Desktop", isOn: $request.desktop)
                    Toggle("Claude Code", isOn: $request.code)
                    Toggle("Own copy of Claude for this profile", isOn: $request.ownCopy)
                        .disabled(!request.desktop)
                        .help("A few MB (an APFS clone). Clicking the profile then brings its window forward instead of opening another, and Claude Bridge keeps the copy up to date.")
                }
                Section("Setup") {
                    Toggle("Copy my Claude Code setup", isOn: $request.seedCodeSetup)
                        .disabled(!request.code)
                        .help("Settings, CLAUDE.md, skills, commands, agents, hooks, plugins and MCP servers from ~/.claude. Never conversations, history or sign-in.")
                    Toggle("Copy my Desktop MCP connectors", isOn: $request.copyDesktopConnectors)
                        .disabled(!request.desktop)
                    if request.copyDesktopConnectors && request.desktop {
                        Text("Connector settings are copied as they are, including any API keys or tokens they hold, which belong to your default account.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Toggle("Separate GitHub CLI login", isOn: $request.isolateGitHub)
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
