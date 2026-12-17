import SwiftUI
import AppKit
import BridgeCore

/// A session that can move: a Code tab session of Claude for Mac, or a running terminal session.
struct MoveCandidate: Identifiable, Hashable {
    var id: String { cliSessionId }
    var cliSessionId: String
    var title: String
    var cwd: String
    var appRecord: String?
    var lastActivity: Date
}

enum AfterMove: String, CaseIterable, Identifiable {
    case restartApp, terminal, later
    var id: String { rawValue }
}

extension AppModel {
    func moveCandidates(from p: ClaudeProfile) -> [MoveCandidate] {
        var out = SessionMover.appSessions(of: p).map {
            MoveCandidate(cliSessionId: $0.cliSessionId, title: $0.title, cwd: $0.cwd, appRecord: $0.path, lastActivity: $0.lastActivity)
        }
        let known = Set(out.map(\.cliSessionId))
        for s in snapshot.sessions where s.accountID == p.sessionsDir && s.kind != nil {
            guard let id = s.sessionId, !known.contains(id), let code = p.code?.configDir,
                  let h = SessionMover.historyFile(cliSessionId: id, in: code) else { continue }
            out.append(MoveCandidate(cliSessionId: id, title: s.name, cwd: SessionMover.firstCwd(h) ?? "~",
                                     appRecord: nil, lastActivity: SessionMover.modified(h)))
        }
        return out.sorted { $0.lastActivity > $1.lastActivity }
    }

    func liveSession(_ cliSessionId: String) -> SessionRecord? {
        snapshot.sessions.first { $0.sessionId == cliSessionId }
    }

    func liveSessions(of p: ClaudeProfile) -> [SessionRecord] {
        snapshot.sessions.filter { $0.accountID == p.sessionsDir }
    }

    func usageRecords(session cliSessionId: String, in p: ClaudeProfile) -> [UsageRecord] {
        (usage[p.id] ?? []).filter { $0.session == cliSessionId }
    }

    /// Moves a session and then does what was chosen. Returns a line for the user.
    func performMove(_ c: MoveCandidate, from: ClaudeProfile, to: ClaudeProfile, then after: AfterMove) async -> (ok: Bool, message: String) {
        if liveSession(c.cliSessionId)?.status == "busy" {
            return (false, "\"\(c.title)\" is working right now. Try again when its dot is green.")
        }
        if after == .restartApp, let busy = liveSessions(of: to).first(where: { $0.status == "busy" }) {
            return (false, "Claude \(to.displayName) is busy in \"\(busy.name)\". Try again when its sessions are idle, or pick another option.")
        }
        let result: SessionMover.Result
        do {
            result = try SessionMover.move(cliSessionId: c.cliSessionId, appRecord: c.appRecord, from: from, to: to)
        } catch {
            return (false, "\(error)")
        }
        var note = "Moved to \(to.displayName). The original stays in \(from.displayName)."
        switch after {
        case .terminal:
            do { try ProfileManager.openTerminal(to, resume: c.cliSessionId, in: c.cwd) } catch { return (true, note + " Terminal didn't open: \(error)") }
            note += " It's open in Terminal."
        case .restartApp:
            if result.appRecordPath == nil {
                note += " Claude \(to.displayName) has no Code sessions yet, so it can't list it: open it in Terminal instead."
            } else {
                await restartDesktop(to)
                note += " Claude \(to.displayName) restarted: it's in the Code sidebar."
            }
        case .later:
            note += result.appRecordPath == nil ? "" : " It shows in Claude \(to.displayName) after its next restart."
        }
        refreshProfiles()
        return (true, note)
    }

    /// Quits a profile's Claude for Mac (by its own processes, never another profile's) and opens it again.
    func restartDesktop(_ p: ClaudeProfile) async {
        let pids = instances.filter { $0.profileID == p.id }.map(\.pid)
        for pid in pids { kill(pid, SIGTERM) }
        for _ in 0..<40 where pids.contains(where: { kill($0, 0) == 0 }) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(1))
        openDesktop(p)
    }
}

struct MoveSessionView: View {
    @Bindable var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var fromID = ""
    @State private var toID = ""
    @State private var sessionID = ""
    @State private var after: AfterMove = .later
    @State private var candidates: [MoveCandidate] = []
    @State private var working = false
    @State private var outcome: (ok: Bool, message: String)?
    @State private var confirmed = false

    private var profiles: [ClaudeProfile] { model.profiles.filter { $0.code != nil } }
    private var from: ClaudeProfile? { profiles.first { $0.id == fromID } }
    private var to: ClaudeProfile? { profiles.first { $0.id == toID } }
    private var session: MoveCandidate? { candidates.first { $0.cliSessionId == sessionID } }

    var body: some View {
        Form {
            Section {
                Picker("From", selection: $fromID) {
                    ForEach(profiles) { Text($0.displayName).tag($0.id) }
                }
                Picker("Session", selection: $sessionID) {
                    if candidates.isEmpty { Text("No Code sessions").tag("") }
                    ForEach(candidates) { c in
                        Text("\(c.title)  ·  \((c.cwd as NSString).lastPathComponent)").tag(c.cliSessionId)
                    }
                }
                .disabled(candidates.isEmpty)
                if let s = session, let f = from { sessionFacts(s, f) }
                Picker("To", selection: $toID) {
                    ForEach(profiles.filter { $0.id != fromID }) { p in
                        Text(budgetLabel(p)).tag(p.id)
                    }
                }
            }
            if let t = to {
                Section("Then") {
                    Picker("", selection: $after) {
                        let n = model.liveSessions(of: t).count
                        Text("Restart Claude \(t.displayName) so it shows in the Code sidebar\(n > 0 ? " (stops its \(n) session\(n == 1 ? "" : "s") for a moment)" : "")")
                            .tag(AfterMove.restartApp)
                        Text("Open it in Terminal as \(t.displayName)").tag(AfterMove.terminal)
                        Text("Nothing now: it shows after Claude \(t.displayName) next restarts").tag(AfterMove.later)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                }
                Section {
                    Toggle(isOn: $confirmed) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("The whole conversation moves to \(t.displayName)")
                            Text("Code, files and data it holds will be read by that account and its organization. Check that the owner of this work allows it.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if let o = outcome {
                Text(o.message).foregroundStyle(o.ok ? .green : .red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(outcome?.ok == true ? "Done" : "Cancel") { dismissWindow(id: "move-session") }
                Button("Move Session") { move() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || session == nil || to == nil || !confirmed || outcome?.ok == true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 600)
        .onAppear(perform: start)
        .onChange(of: fromID) { reload() }
        .onChange(of: model.moveRequest) { start() }
    }

    @ViewBuilder
    private func sessionFacts(_ s: MoveCandidate, _ f: ClaudeProfile) -> some View {
        let rs = model.usageRecords(session: s.cliSessionId, in: f)
        let week = UsageTotals.of(rs.filter { $0.time >= UsageReport.weekStart() }).cost
        let est = SessionMover.firstReplyCost(rs)
        let live = model.liveSession(s.cliSessionId)
        VStack(alignment: .leading, spacing: 3) {
            Text("\(ProfileManager.tildify(s.cwd)) · \(UsageFormat.dollars(week)) this week\(live == nil ? "" : live?.status == "busy" ? " · working now" : " · open, idle")")
            if let e = est {
                Text("The first reply in the new account reads the whole conversation again: about \(UsageFormat.tokens(e.tokens)) tokens, roughly \(UsageFormat.dollars(e.dollars)). Run /compact in the session first to make that smaller.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Its tools and connectors will be the new account's. Claude's earlier private reasoning doesn't carry over; the conversation does.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func budgetLabel(_ p: ClaudeProfile) -> String {
        guard let b = model.budgets[p.id] else { return p.displayName }
        let left = b - model.weekCost(of: p)
        return "\(p.displayName)  (\(left > 0 ? "\(UsageFormat.dollars(left)) left this week" : "over budget"))"
    }

    private func start() {
        outcome = nil; confirmed = false
        let req = model.moveRequest
        fromID = req?.from ?? fromID.nonEmpty ?? profiles.first?.id ?? ""
        reload(preselect: req?.session)
        model.moveRequest = nil
    }

    private func reload(preselect: String? = nil) {
        guard let f = from else { candidates = []; return }
        candidates = model.moveCandidates(from: f)
        sessionID = preselect.flatMap { id in candidates.first { $0.cliSessionId == id }?.cliSessionId } ?? candidates.first?.cliSessionId ?? ""
        if toID == fromID || to == nil {
            // Suggest the account with the most budget left, else the first other one.
            let others = profiles.filter { $0.id != fromID }
            toID = others.max { left($0) < left($1) }?.id ?? ""
        }
    }

    private func left(_ p: ClaudeProfile) -> Double { (model.budgets[p.id] ?? 0) - model.weekCost(of: p) }

    private func move() {
        guard let s = session, let f = from, let t = to else { return }
        working = true
        Task {
            outcome = await model.performMove(s, from: f, to: t, then: after)
            working = false
            if outcome?.ok == true { model.lastNotes = [outcome!.message] }
        }
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
