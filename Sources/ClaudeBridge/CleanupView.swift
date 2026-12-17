import SwiftUI
import BridgeCore

enum CleanupWhen: String { case whenClosed, now }

extension AppModel {
    func cleanupPlan(for p: ClaudeProfile, options: SessionCleanup.Options) -> SessionCleanup.Plan {
        let running = Set(snapshot.sessions.compactMap(\.sessionId))
        let allowed = Set(config.account(p.sessionsDir ?? "")?.allowedSessions ?? [])
        return SessionCleanup.plan(SessionMover.appSessions(of: p), codeFolder: p.code?.configDir,
                                   running: running, allowedNames: allowed, options: options)
    }

    /// Archives or deletes sessions; returns a line for the user, or an error.
    func runCleanup(_ sessions: [SessionMover.AppSession], in p: ClaudeProfile, delete: Bool, when: CleanupWhen) async -> (ok: Bool, message: String) {
        let what = delete ? "moved to the Trash" : "archived"
        if !desktopRunning(p) {
            let n = SessionCleanup.apply(sessions, delete: delete, codeFolder: p.code?.configDir)
            refreshProfiles()
            return (true, "\(n) session\(n == 1 ? "" : "s") \(what). Claude \(p.displayName) shows the change when you open it.")
        }
        if when == .now {
            if let busy = liveSessions(of: p).first(where: { $0.status == "busy" }) {
                return (false, "Claude \(p.displayName) is working in \"\(busy.name)\". Try again when it's idle, or choose \"when it next closes\".")
            }
            await quitDesktop(p)
            let n = SessionCleanup.apply(sessions, delete: delete, codeFolder: p.code?.configDir)
            openDesktop(p)
            refreshProfiles()
            return (true, "\(n) session\(n == 1 ? "" : "s") \(what). Claude \(p.displayName) restarted without them.")
        }
        SessionCleanup.queue(sessions, profileID: p.id, delete: delete, codeFolder: p.code?.configDir)
        return (true, "\(sessions.count) session\(sessions.count == 1 ? "" : "s") will be \(what) the next time Claude \(p.displayName) closes.")
    }
}

struct CleanupView: View {
    @Bindable var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var profileID = ""
    @State private var options = SessionCleanup.Options()
    @State private var selected: Set<SessionCleanup.Kind> = [.broken, .empty, .oldScheduledRuns]
    @State private var expanded: Set<SessionCleanup.Kind> = []
    @State private var delete = false
    @State private var when: CleanupWhen = .whenClosed
    @State private var plan = SessionCleanup.Plan()
    @State private var working = false
    @State private var outcome: (ok: Bool, message: String)?

    private var profiles: [ClaudeProfile] { model.profiles.filter { $0.desktop != nil && $0.code != nil } }
    private var profile: ClaudeProfile? { profiles.first { $0.id == profileID } }
    private var chosen: [SessionMover.AppSession] { SessionCleanup.Kind.allCases.filter(selected.contains).flatMap { plan.byKind[$0] ?? [] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Clean up sessions").font(.title3.weight(.semibold))
                Spacer()
                Picker("", selection: $profileID) { ForEach(profiles) { Text("Claude \($0.displayName)").tag($0.id) } }
                    .labelsHidden().fixedSize()
            }
            if let p = profile {
                let listed = SessionMover.appSessions(of: p).count
                Text("Claude \(p.displayName) lists \(listed) Code session\(listed == 1 ? "" : "s"). Running, starred and allowed sessions, and each scheduled task's latest run, are never touched.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SessionCleanup.Kind.allCases) { k in kindRow(k) }
                }

                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Picker("", selection: $delete) {
                        Text("Archive them (they stay in Claude's archive)").tag(false)
                        Text("Delete them (entries and history go to the Trash)").tag(true)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    if model.desktopRunning(p) {
                        Picker("", selection: $when) {
                            Text("When Claude \(p.displayName) next closes (nothing is interrupted)").tag(CleanupWhen.whenClosed)
                            Text("Now: restart Claude \(p.displayName) (its running sessions stop for a moment)").tag(CleanupWhen.now)
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                        Text("Claude for Mac only accepts these changes while it's closed. Don't pick \"Now\" for the Claude you're chatting in.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let o = outcome {
                Label(o.message, systemImage: o.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(o.ok ? .green : .red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(outcome?.ok == true ? "Done" : "Cancel") { dismissWindow(id: "cleanup") }
                Button(chosen.isEmpty ? "Clean Up" : "Clean Up \(chosen.count) Session\(chosen.count == 1 ? "" : "s")") { run() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || working || outcome?.ok == true)
            }
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            profileID = model.cleanupProfile ?? (profileID.isEmpty ? profiles.first?.id ?? "" : profileID)
            model.cleanupProfile = nil
            reload()
        }
        .onChange(of: profileID) { outcome = nil; reload() }
        .onChange(of: options.unusedDays) { reload() }
    }

    private func kindRow(_ k: SessionCleanup.Kind) -> some View {
        let items = plan.byKind[k] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: Binding(get: { selected.contains(k) }, set: { if $0 { selected.insert(k) } else { selected.remove(k) } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(k.title)
                            Text("\(items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(detail(k)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox).disabled(items.isEmpty)
                Spacer()
                if k == .unused {
                    Stepper("\(options.unusedDays) days", value: $options.unusedDays, in: 7...365, step: 7).fixedSize()
                }
                if !items.isEmpty {
                    Button(expanded.contains(k) ? "Hide" : "Show") {
                        if expanded.contains(k) { expanded.remove(k) } else { expanded.insert(k) }
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
            if expanded.contains(k) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items.prefix(30)) { s in
                        HStack {
                            Text(s.title).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(s.lastActivity.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    if items.count > 30 { Text("and \(items.count - 30) more").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.leading, 22)
            }
        }
    }

    private func detail(_ k: SessionCleanup.Kind) -> String {
        switch k {
        case .broken: return "Their history is gone, so they can't be opened."
        case .empty: return "Started but never used (older than an hour)."
        case .oldScheduledRuns: return "Each run of a scheduled task is a session; the latest run of each task stays."
        case .unused: return "Not opened for this long."
        }
    }

    private func reload() {
        guard let p = profile else { plan = .init(); return }
        plan = model.cleanupPlan(for: p, options: options)
    }

    private func run() {
        guard let p = profile else { return }
        working = true
        let items = chosen
        Task {
            outcome = await model.runCleanup(items, in: p, delete: delete, when: when)
            working = false
            reload()
        }
    }
}
