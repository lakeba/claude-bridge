import SwiftUI
import BridgeCore

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            AccountTab(model: model).tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(SettingsTab.account)
            ProfilesTab(model: model).tabItem { Label("Profiles", systemImage: "person.2") }.tag(SettingsTab.profiles)
            BridgeTab(model: model).tabItem { Label("Bridge", systemImage: "point.3.connected.trianglepath.dotted") }.tag(SettingsTab.bridge)
            NotificationsTab(model: model).tabItem { Label("Notifications", systemImage: "bell.badge") }.tag(SettingsTab.notifications)
            PairedMacsTab(model: model).tabItem { Label("Paired Macs", systemImage: "laptopcomputer.and.arrow.down") }.tag(SettingsTab.pairedMacs)
            AboutTab(model: model).tabItem { Label("About", systemImage: "info.circle") }.tag(SettingsTab.about)
        }
        .frame(width: 620, height: 480)
    }
}

// MARK: - General

struct GeneralTab: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Open Claude Bridge at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle("Bridge on", isOn: Binding(get: { model.config.enabled }, set: { model.setEnabled($0) }))
                Toggle(isOn: Binding(get: { model.autoFixWrongAccount }, set: { model.autoFixWrongAccount = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reopen profiles opened from the wrong Dock icon")
                        Text("If a profile's Claude starts without its profile (and so on the Default account), quit it within a minute and reopen it on the right account.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: Binding(get: { model.updater.autoCheck }, set: { model.updater.autoCheck = $0 }))
                Toggle("Install updates automatically", isOn: Binding(get: { model.updater.autoInstall }, set: { model.updater.autoInstall = $0 }))
                    .disabled(!model.updater.autoCheck)
                HStack {
                    Text(updateText).foregroundStyle(.secondary).font(.callout)
                    Spacer()
                    if case .available(let r) = model.updater.state {
                        Button("Install \(r.version)") { model.updater.install(r) }
                    }
                    Button("Check Now") { model.updater.check(userInitiated: true) }
                }
                Text(model.updater.usesSparkle
                     ? "Updates come from Claude Bridge's GitHub releases and are installed only when their signature matches the key built into this app."
                     : "Updates come from the private GitHub repository through the GitHub CLI (gh), and are installed only when their signature matches the key built into this app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Safety") {
                Stepper("At most \(model.config.maxMessagesPerMinute) messages a minute per session",
                        value: binding(\.maxMessagesPerMinute), in: 1...120)
                Stepper("Remember who talks to whom for \(Int(model.config.replyMemoryHours)) hours",
                        value: binding(\.replyMemoryHours), in: 1...168, step: 1)
                Toggle("Pause when an untested Claude Code version appears", isOn: binding(\.pauseOnUnknownVersion))
                Toggle("Trust a new version by itself when it passes the compatibility check", isOn: binding(\.autoTrustCompatibleVersions))
                    .help("Same peer protocol, every registry field present, and its sessions' inboxes answering. Nothing is sent to the sessions.")
                Toggle("Write message text to the log", isOn: binding(\.logMessageText))
                if model.config.logMessageText {
                    Text("The log then holds everything your sessions send each other.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if let err = model.lastError {
                Text(err).foregroundStyle(.red).font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    private var updateText: String {
        let v = "Version \(model.updater.currentVersion)"
        switch model.updater.state {
        case .idle: return v
        case .checking: return "\(v) · checking…"
        case .upToDate: return "\(v) · up to date"
        case .available(let r): return "\(v) · \(r.version) available"
        case .downloading: return "\(v) · installing…"
        case .failed(let e): return "\(v) · \(e)"
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<BridgeConfig, T>) -> Binding<T> {
        Binding(get: { model.config[keyPath: kp] }, set: { model.config[keyPath: kp] = $0; model.persist() })
    }
}

// MARK: - Profiles

struct ProfilesTab: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var selection: String?
    @State private var removing: ClaudeProfile?
    @State private var trashDesktop = false
    @State private var trashCode = false

    var selected: ClaudeProfile? { model.profiles.first { $0.id == selection } }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(model.profiles, selection: $selection) { p in
                    HStack(spacing: 8) {
                        ProfileBadge(profile: p, account: model.accounts[p.id], photo: model.photos[p.id], size: 20)
                        VStack(alignment: .leading) {
                            Text(p.displayName)
                            Text(p.isDefault ? "Stock install" : p.type).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(p.id)
                }
                HStack {
                    Button { openWindow(id: "new-profile"); activateApp() } label: { Image(systemName: "plus") }
                    Button { removing = selected } label: { Image(systemName: "minus") }
                        .disabled(selected == nil || selected?.isDefault == true)
                    Spacer()
                }
                .buttonStyle(.borderless).padding(6)
            }
            .frame(minWidth: 170, maxWidth: 200)

            Group {
                if let p = selected { ProfileDetail(model: model, profile: p) }
                else { Text("Select a profile").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .frame(minWidth: 380)
        }
        .onAppear { model.refreshProfiles(); if selection == nil { selection = model.profiles.first?.id } }
        .sheet(item: $removing) { p in
            VStack(alignment: .leading, spacing: 12) {
                Text("Remove the profile \"\(p.displayName)\"?").font(.headline)
                Text("The launcher and the terminal command are removed, and the profile leaves the registry. Its folders stay unless you tick them below; ticked folders go to the Trash.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let d = p.desktop { Toggle("Move Desktop data to the Trash (\(ProfileManager.tildify(d.dataDir)))", isOn: $trashDesktop) }
                if let c = p.code { Toggle("Move Code folder to the Trash (\(ProfileManager.tildify(c.configDir)))", isOn: $trashCode) }
                HStack {
                    Spacer()
                    Button("Cancel") { removing = nil }.keyboardShortcut(.cancelAction)
                    Button("Remove", role: .destructive) {
                        model.removeProfile(p, options: .init(trashDesktopData: trashDesktop, trashCodeConfig: trashCode))
                        removing = nil; selection = model.profiles.first?.id
                    }
                }
            }
            .padding(20).frame(width: 460)
            .onAppear { trashDesktop = false; trashCode = false }
        }
    }
}

private struct ProfileDetail: View {
    @Bindable var model: AppModel
    let profile: ClaudeProfile

    var body: some View {
        let st = model.statuses[profile.id] ?? ProfileStatus()
        Form {
            if st.openOnWrongAccount || !st.sharesAccountWith.isEmpty {
                Section {
                    if st.openOnWrongAccount {
                        Label("This profile's copy of Claude is open without its profile, so it is on the Default account. Quit it, then open the profile from Claude Bridge or its launcher.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if !st.sharesAccountWith.isEmpty {
                        Label("Signed in to the same Claude account as \(st.sharesAccountWith.joined(separator: ", ")). Quit every Claude window, open only this profile, sign out and sign in again.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section(profile.displayName) {
                PhotoRow(model: model, profile: profile)
                if let a = model.accounts[profile.id] {
                    LabeledContent("Claude account") {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(a.fullName ?? a.displayName ?? "")
                            if let s = a.summary { Text(s).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } else if profile.code != nil {
                    LabeledContent("Claude account", value: "Not signed in to Claude Code")
                }
                if let d = profile.desktop {
                    LabeledContent("Desktop") {
                        HStack {
                            Text(st.desktopRunning ? "Open" : "Closed").foregroundStyle(.secondary)
                            Text(st.desktopSignedIn ? "· signed in" : "· not signed in").foregroundStyle(.secondary)
                            Button(st.desktopRunning ? "Bring to front" : "Open") { model.openDesktop(profile) }
                        }
                    }
                    FolderRow(label: "Data folder", path: d.dataDir)
                    if !profile.isDefault {
                        FolderRow(label: "Launcher", path: d.appPath)
                        LabeledContent("Dock colour") {
                            ColorSwatches(selection: Binding(get: { profile.desktop?.color },
                                                             set: { model.setColor($0, for: profile) }))
                                .disabled(st.copy == .missing)
                        }
                        LabeledContent("Own copy of Claude") {
                            HStack {
                                Text(copyText(st.copy)).foregroundStyle(.secondary)
                                if st.copy == .missing {
                                    Button("Create") { model.adoptCopy(profile) }
                                        .help("Makes an APFS clone of Claude.app for this profile and points its launcher at it, so clicking it focuses the open window.")
                                }
                            }
                        }
                    }
                }
                if let c = profile.code {
                    LabeledContent("Code") {
                        HStack {
                            if !profile.isDefault { Text(c.aliasName).font(.body.monospaced()) }
                            Button("Open in Terminal") { model.openTerminal(profile) }
                        }
                    }
                    FolderRow(label: "Config folder", path: c.configDir)
                    if let gh = c.ghConfigDir { FolderRow(label: "GitHub CLI", path: gh) }
                }
                if let created = profile.createdAt {
                    LabeledContent("Created", value: String(created.prefix(10)))
                }
            }
            if !profile.isDefault, model.cliPath != nil {
                Section("claude-multiprofile") {
                    Text("Extra care (own copy of Claude, Dock colours, managed updates) is done by the claude-multiprofile command, which runs in Terminal.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Doctor") { model.runCLI(["doctor"]) }
                        Button("Doctor --fix") { model.runCLI(["doctor", "--fix"]) }
                        Button("Colour…") { model.runCLI(["color", profile.name]) }
                    }
                }
            }
            if let err = model.lastError { Text(err).foregroundStyle(.red).font(.caption) }
            ForEach(model.lastNotes, id: \.self) { Text("• \($0)").font(.caption) }
        }
        .formStyle(.grouped)
    }
}

/// The profile's picture: choose a file, or drop an image (file or picture) on the badge.
private struct PhotoRow: View {
    @Bindable var model: AppModel
    let profile: ClaudeProfile
    @State private var targeted = false

    var body: some View {
        LabeledContent("Photo") {
            HStack(spacing: 10) {
                if model.photos[profile.id] != nil {
                    Button("Remove") { model.removePhoto(for: profile) }
                }
                Button("Choose…") { choose() }
                ProfileBadge(profile: profile, account: model.accounts[profile.id], photo: model.photos[profile.id], size: 44)
                    .overlay(Circle().stroke(targeted ? Color.accentColor : Color.clear, lineWidth: 3))
                    .help("Drop an image here, or click Choose…")
                    .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in drop(providers) }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a photo for \(profile.displayName)"
        activateApp()
        if panel.runModal() == .OK, let url = panel.url { model.setPhoto(from: url, for: profile) }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        if p.canLoadObject(ofClass: NSURL.self) {
            _ = p.loadObject(ofClass: NSURL.self) { url, _ in
                guard let url = url as? URL else { return }
                Task { @MainActor in model.setPhoto(from: url, for: profile) }
            }
            return true
        }
        if p.canLoadObject(ofClass: NSImage.self) {
            _ = p.loadObject(ofClass: NSImage.self) { image, _ in
                guard let image = image as? NSImage else { return }
                Task { @MainActor in model.setPhoto(image, for: profile) }
            }
            return true
        }
        return false
    }
}

private func copyText(_ s: ProfileManager.CopyState) -> String {
    switch s {
    case .missing: return "None (uses the shared Claude.app)"
    case .current: return "Up to date"
    case .behind: return "Will update when closed"
    case .ahead: return "Newer than Claude.app"
    case .unknown: return "Version unknown"
    }
}

private struct FolderRow: View {
    let label: String
    let path: String
    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                Text(ProfileManager.tildify(path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                    Image(systemName: "arrow.right.circle")
                }
                .buttonStyle(.borderless).help("Show in Finder")
                .disabled(!FileManager.default.fileExists(atPath: path))
            }
        }
    }
}

// MARK: - Bridge

struct BridgeTab: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                TextField("Bridge name", text: Binding(
                    get: { model.config.bridgeName },
                    set: { model.config.bridgeName = $0 }))
                    .onSubmit { model.persist() }
            } header: {
                Text("Name")
            } footer: {
                Text("To your Claude Code sessions, the bridge looks like one more session with this name: it shows up in their session list (/list-agents), and a session reaches another account by sending a message to it, for example \"send to \(model.config.bridgeName): @Tests: run the suite\". Pick a name none of your sessions use. Press Return to save.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Accounts") {
                ForEach($model.config.accounts) { $account in
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: Binding(get: { account.enabled }, set: { account.enabled = $0; model.persist() })) {
                            VStack(alignment: .leading) {
                                Text(ProfileNaming.titleCase(account.label))
                                Text(ProfileManager.tildify(account.sessionsDir)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        if !account.allowedSessions.isEmpty {
                            Text("Allowed: " + account.allowedSessions.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Allow sessions from the menu bar, while they run. Only allowed sessions can send through the bridge or receive from it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Compatibility") {
                LabeledContent("Tested Claude Code versions", value: model.config.trustedVersions.joined(separator: ", "))
                if !model.snapshot.untrustedVersions.isEmpty {
                    LabeledContent("Running, not tested", value: model.snapshot.untrustedVersions.joined(separator: ", "))
                    Button("Trust them") { model.trustCurrentVersions() }
                }
                LabeledContent("Socket folder", value: model.config.socketDir)
                if let s = model.snapshot.socketPath { LabeledContent("Bridge socket", value: s) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About

enum SettingsTab: Hashable { case general, account, profiles, bridge, notifications, pairedMacs, about }

struct AboutTab: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Claude Bridge").font(.title2.weight(.semibold))
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                .foregroundStyle(.secondary)
            Text("Runs several Claude accounts side by side and lets their Claude Code sessions message each other.")
            VStack(alignment: .leading, spacing: 6) {
                Text("How to use the bridge").font(.headline)
                Text("1. Allow the sessions that may talk, in the menu bar.")
                Text("2. In an allowed session, ask Claude to send a message to \"\(model.config.bridgeName)\" starting with “@Session name:”.")
                Text("3. Replies come back through the bridge; after the first message, “@…” is optional.")
                Text("Use “@profile/Session name:” when two accounts have sessions with the same name.")
            }
            .font(.callout)
            Text("This relies on undocumented parts of Claude Code. The bridge pauses itself when an untested Claude Code version appears.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Show Welcome…") { openWindow(id: "welcome"); activateApp() }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
