import SwiftUI
import AppKit
import BridgeCore

/// Opens small windows from anywhere (a link handler has no SwiftUI environment).
@MainActor
enum Windows {
    private static var open: [String: NSWindow] = [:]

    static func show<V: View>(_ id: String, title: String, @ViewBuilder _ view: () -> V) {
        if let w = open[id] { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: view()))
        w.title = title
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        open[id] = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            Task { @MainActor in open[id] = nil }
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func close(_ id: String) { open[id]?.close() }
}

// MARK: - Invite (the Mac that has the sessions)

struct InviteView: View {
    @Bindable var relay: RelayService
    @State private var copied = false
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch relay.invite {
            case .none, .creating:
                HStack { ProgressView().controlSize(.small); Text("Making an invite…") }
            case .waiting(let link, let expires):
                Text("Open this link on the other Mac").font(.headline)
                Text("It works once and expires in 15 minutes. Anyone with it could pair, so send it only to yourself.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(link).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                HStack {
                    Button(copied ? "Copied" : "Copy Link") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string); copied = true
                    }.buttonStyle(.borderedProminent)
                    Button("Send with Messages…") { NSSharingService(named: .composeMessage)?.perform(withItems: [link]) }
                    Button("Mail…") { NSSharingService(named: .composeEmail)?.perform(withItems: [link]) }
                }
                Divider()
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the other Mac…")
                    Spacer()
                    let left = max(0, Int(expires.timeIntervalSince(now)))
                    Text(String(format: "%d:%02d left", left / 60, left % 60)).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack { Spacer(); Button("Cancel Invite") { relay.cancelInvite(); Windows.close("invite") } }
            case .askAllow(let claimer):
                VStack(spacing: 10) {
                    Text("Allow \u{201C}\(claimer)\u{201D} to pair?").font(.headline)
                    Text("It opened your invite link just now.").font(.callout).foregroundStyle(.secondary)
                    Toggle(isOn: $relay.allowPeerToBringDefault) {
                        VStack(alignment: .leading) {
                            Text("Let it bring sessions from this Mac")
                            Text("When you're away. Stopped sessions are archived when Claude next closes here.").font(.caption).foregroundStyle(.secondary)
                        }
                    }.toggleStyle(.checkbox)
                    HStack { Button("Don't Allow") { relay.allow(false) }; Button("Allow") { relay.allow(true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
                }.frame(maxWidth: .infinity)
            case .showCode(let code, let claimer):
                VStack(spacing: 8) {
                    Text("Pairing code").font(.headline)
                    Text("Enter this code on \u{201C}\(claimer)\u{201D}.").font(.callout).foregroundStyle(.secondary)
                    Text(code.prefix(3) + " " + code.suffix(3)).font(.system(size: 40, weight: .semibold)).monospacedDigit().tracking(4).padding(.vertical, 6)
                    HStack { ProgressView().controlSize(.small); Text("Waiting for the code to be typed there…").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity)
            case .done(let name):
                Label("Paired with \u{201C}\(name)\u{201D}", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                HStack { Spacer(); Button("Done") { relay.invite = .none; Windows.close("invite") }.keyboardShortcut(.defaultAction) }
            case .failed(let why):
                Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { relay.invite = .none; Windows.close("invite") }; Button("New Invite") { relay.createInvite() } }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onReceive(tick) { now = $0 }
    }
}

// MARK: - Join (the Mac that opened the link)

struct JoinView: View {
    @Bindable var relay: RelayService
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            switch relay.join {
            case .none, .loading:
                HStack { ProgressView().controlSize(.small); Text("Opening the invite…") }
            case .enterCode(let peer, let tries, let error):
                Text("Enter the code shown on \u{201C}\(peer)\u{201D}").font(.headline)
                Text("Click Allow there first.").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { i in
                        let ch = i < code.count ? String(Array(code)[i]) : ""
                        Text(ch).font(.system(size: 24, weight: .semibold)).frame(width: 36, height: 44)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(i == code.count ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: i == code.count ? 2 : 1))
                        if i == 2 { Spacer().frame(width: 8) }
                    }
                }
                .overlay(TextField("", text: $code).textFieldStyle(.plain).focusEffectDisabled().focused($focused).opacity(0.02))
                .onTapGesture { focused = true }
                if let error { Text("\(error) \(tries) tr\(tries == 1 ? "y" : "ies") left.").foregroundStyle(.red).font(.callout) }
                Text("Pairs as soon as the sixth digit is right.").font(.caption).foregroundStyle(.secondary)
                Button("Cancel") { relay.cancelJoin(); Windows.close("join") }
            case .pairing:
                HStack { ProgressView().controlSize(.small); Text("Pairing…") }
            case .done(let name):
                Label("Paired with \u{201C}\(name)\u{201D}", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                Text("Its sessions are in the Claude Bridge menu.").font(.callout).foregroundStyle(.secondary)
                Button("Done") { relay.join = .none; Windows.close("join") }.keyboardShortcut(.defaultAction)
            case .failed(let why):
                Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Button("Close") { relay.join = .none; Windows.close("join") }
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear { focused = true }
        .onChange(of: code) {
            let digits = String(code.filter(\.isNumber).prefix(6))
            if digits != code { code = digits; return }
            if digits.count == 6 { relay.enter(code: digits); code = "" }
        }
    }
}

// MARK: - Settings: Paired Macs

struct PairedMacsTab: View {
    @Bindable var model: AppModel
    var relay: RelayService { model.relay }

    var body: some View {
        Form {
            Section {
                Text("Pair your Macs to bring a Claude Code session from one to the other, with its conversation and project. Everything is locked on the Mac before it leaves it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !relay.isConfigured {
                Section { Text("This build of Claude Bridge has no relay set up.").foregroundStyle(.secondary) }
            } else if relay.paired.isEmpty {
                Section {
                    VStack(spacing: 4) {
                        Image(systemName: "laptopcomputer.and.arrow.down").font(.title2).foregroundStyle(.secondary)
                        Text("No paired Macs yet").fontWeight(.semibold)
                        Text("Invite the other Mac with a link you send yourself.").font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 10)
                }
            } else {
                Section("Paired Macs") {
                    ForEach(relay.paired) { m in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.peerName).fontWeight(.semibold)
                                HStack(spacing: 4) {
                                    Circle().fill(relay.isOnline(m) ? .green : .secondary).frame(width: 7, height: 7)
                                    Text(relay.isOnline(m) ? "Online" : "Offline").font(.caption).foregroundStyle(.secondary)
                                    Text("· paired \(m.pairedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                                }
                                Toggle("Let it bring sessions from this Mac without asking", isOn: Binding(get: { m.allowPeerToBring }, set: { relay.setAllowPeerToBring(m, $0) }))
                                    .toggleStyle(.switch).controlSize(.mini).font(.callout)
                            }
                            Spacer()
                            Button("Unpair", role: .destructive) { relay.unpair(m) }
                        }
                    }
                }
            }
            if relay.isConfigured {
                Section {
                    HStack { Spacer(); Button("Invite a Mac…") { model.openInvite() } }
                    if let e = relay.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Bring a session here

struct BringView: View {
    @Bindable var model: AppModel
    let session: RemoteSession
    let mac: PairedMac
    @State private var includeProject = true
    @State private var includeSecrets = false
    @State private var stopOriginal = true
    @State private var dest = ""
    @State private var profileID = ""
    @State private var transferID: String?
    var relay: RelayService { model.relay }
    private var profiles: [ClaudeProfile] { model.profiles.filter { $0.code != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = transferID, let tr = relay.transfers.first(where: { $0.id == t }) { progress(tr) } else { form }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            relay.requestInfo(session, from: mac)
            dest = SessionPackage.destination(for: .init(cliSessionId: session.cliSessionId, title: session.title, cwd: session.cwd,
                                                         sourceHome: homeOf(session.cwd), sourceName: mac.peerName, isGit: false, hasProject: false, hasSecrets: false))
            profileID = profiles.first(where: { $0.displayName == session.profile })?.id ?? profiles.first?.id ?? ""
        }
    }

    /// The other Mac's home folder, guessed from the path (/Users/<name>/…).
    private func homeOf(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count >= 2 && parts[0] == "Users" ? "/Users/\(parts[1])" : NSHomeDirectory()
    }

    @ViewBuilder private var form: some View {
        Text("Bring \u{201C}\(session.title)\u{201D} here").font(.headline)
        Text("From \(mac.peerName) · \((session.cwd as NSString).lastPathComponent)\(relay.remoteTokens[session.cliSessionId].map { " · \(UsageFormat.tokens($0)) tokens of conversation" } ?? "")")
            .font(.callout).foregroundStyle(.secondary)
        Toggle(isOn: .constant(true)) {
            VStack(alignment: .leading) { Text("Conversation, subagents"); Text("Folder paths inside are updated for this Mac.").font(.caption).foregroundStyle(.secondary) }
        }.toggleStyle(.checkbox).disabled(true)
        let info = relay.remoteInfo[session.cliSessionId]
        Toggle(isOn: $includeProject) {
            VStack(alignment: .leading) {
                if let info {
                    Text(info.isGit ? "Project: git, branch \(info.branch ?? "?"), \(info.changedFiles) changed file\(info.changedFiles == 1 ? "" : "s")" : "Project folder (no git)")
                    Text(info.isGit ? "If you have this repo here, it arrives as a new branch; nothing of yours is touched." : "Heavy folders like node_modules and build output are left out.")
                        .font(.caption).foregroundStyle(.secondary)
                    if info.isGit, let left = info.leftOut, !left.isEmpty {
                        Text("Stays on \(mac.peerName): \(SessionPackage.names(left)). Git ignores these, or they are projects of their own.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).help(left.joined(separator: "\n"))
                    } else if info.isGit, info.leftOut == nil {
                        Text("Folders that git ignores, and other projects inside this one, stay on \(mac.peerName). Update Claude Bridge there to see which.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack { Text("Project"); ProgressView().controlSize(.mini) }
                }
            }
        }.toggleStyle(.checkbox)
        if includeProject {
            HStack { Text("Folder").foregroundStyle(.secondary).frame(width: 60, alignment: .leading); TextField("", text: $dest).textFieldStyle(.roundedBorder) }
        }
        if let s = info?.secretFiles, !s.isEmpty {
            Toggle(isOn: $includeSecrets) {
                VStack(alignment: .leading) { Text("\(s.count) secret file\(s.count == 1 ? "" : "s") (\(SessionPackage.names(s)))").help(s.joined(separator: "\n")); Text("Not sent unless ticked.").font(.caption).foregroundStyle(.secondary) }
            }.toggleStyle(.checkbox)
        }
        Picker("Open in", selection: $profileID) { ForEach(profiles) { Text("Claude \($0.displayName)").tag($0.id) } }
        Toggle(isOn: $stopOriginal) {
            VStack(alignment: .leading) { Text("Stop it on \(mac.peerName)"); Text("Waits until it's idle. Archived there when its Claude next closes.").font(.caption).foregroundStyle(.secondary) }
        }.toggleStyle(.checkbox)
        if let tokens = relay.remoteTokens[session.cliSessionId], let p = profiles.first(where: { $0.id == profileID }) {
            Divider()
            Text("The first reply here re-reads about \(UsageFormat.tokens(tokens)) tokens. \(p.displayName == session.profile ? "" : "If Claude \(p.displayName) uses another account than on \(mac.peerName), the conversation and its code are read by that account.")")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("Cancel") { Windows.close("bring") }
            Button("Bring Here") {
                guard let p = profiles.first(where: { $0.id == profileID }) else { return }
                transferID = relay.bring(session, from: mac, includeProject: includeProject, includeSecrets: includeSecrets,
                                         stopOriginal: stopOriginal, dest: dest, profile: p)
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(session.state == "busy" && !stopOriginal)
        }
    }

    @ViewBuilder private func progress(_ t: RelayService.Transfer) -> some View {
        Text("Bringing \u{201C}\(t.title)\u{201D}").font(.headline)
        ForEach(Array(t.steps.enumerated()), id: \.offset) { _, s in Label(s, systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor) }
        if let c = t.current {
            VStack(alignment: .leading, spacing: 4) {
                HStack { ProgressView().controlSize(.small); Text(c) }
                if let f = t.fraction { ProgressView(value: f) }
            }
        }
        if let e = t.error { Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        HStack { Spacer(); Button(t.finished ? "Done" : "Hide") { Windows.close("bring") }.keyboardShortcut(.defaultAction) }
    }
}

extension AppModel {
    func openInvite() {
        relay.createInvite()
        Windows.show("invite", title: "Invite a Mac") { InviteView(relay: relay) }
    }

    func openJoin() {
        Windows.show("join", title: "Pair with Another Mac") { JoinView(relay: relay) }
    }

    func openBring(_ s: RemoteSession, from m: PairedMac) {
        Windows.close("bring")
        Windows.show("bring", title: "Bring Session") { BringView(model: self, session: s, mac: m) }
    }
}
