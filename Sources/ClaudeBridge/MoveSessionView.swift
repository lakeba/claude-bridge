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

/// What happens in the target account after the copy.
enum AfterMove: String, CaseIterable, Identifiable {
    case addToApp, terminal
    var id: String { rawValue }
}

/// What happens to the original.
enum OriginalMode: String, CaseIterable, Identifiable {
    case removeNow, removeWhenClosed, keep
    var id: String { rawValue }
}

extension AppModel {
    func moveCandidates(from p: ClaudeProfile) -> [MoveCandidate] {
        let code = p.code?.configDir ?? ""
        // Scheduled-task runs stay with their task: they can't move.
        let scheduled = Set(SessionMover.appSessions(of: p).filter(\.isScheduledRun).map(\.cliSessionId))
        var out = SessionMover.appSessions(of: p)
            .filter { !$0.isScheduledRun }
            .filter { SessionMover.historyFile(cliSessionId: $0.cliSessionId, in: code) != nil }
            .map { MoveCandidate(cliSessionId: $0.cliSessionId, title: $0.title, cwd: $0.cwd, appRecord: $0.path, lastActivity: $0.lastActivity) }
        let known = Set(out.map(\.cliSessionId))
        for s in snapshot.sessions where s.accountID == p.sessionsDir {
            guard let id = s.sessionId, !known.contains(id), !scheduled.contains(id), let code = p.code?.configDir,
                  let h = SessionMover.historyFile(cliSessionId: id, in: code) else { continue }
            out.append(MoveCandidate(cliSessionId: id, title: s.name, cwd: SessionMover.firstCwd(h) ?? "~",
                                     appRecord: nil, lastActivity: SessionMover.modified(h)))
        }
        return out.sorted { $0.lastActivity > $1.lastActivity }
    }

    func liveSession(_ cliSessionId: String, in p: ClaudeProfile) -> SessionRecord? {
        snapshot.sessions.first { $0.sessionId == cliSessionId && $0.accountID == p.sessionsDir }
    }
    func liveSessions(of p: ClaudeProfile) -> [SessionRecord] { snapshot.sessions.filter { $0.accountID == p.sessionsDir } }
    func desktopRunning(_ p: ClaudeProfile) -> Bool { statuses[p.id]?.desktopRunning == true }

    func usageRecords(session cliSessionId: String, in p: ClaudeProfile) -> [UsageRecord] {
        (usage[p.id] ?? []).filter { $0.session == cliSessionId }
    }

    /// Sessions that came from another account: Claude Code session id → that account's name.
    var movedFrom: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: "movedSessions") as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "movedSessions") }
    }

    /// Archives originals whose app has closed since they were moved.
    func applyPendingArchives() {
        let running = Set(profiles.filter { desktopRunning($0) }.map(\.id))
        PendingArchives.apply(runningProfiles: running)
    }

    /// Moves a session, reporting each step. Returns nil when everything worked, else what went wrong.
    func performMove(_ c: MoveCandidate, from: ClaudeProfile, to: ClaudeProfile, original: OriginalMode, deleteOriginal: Bool = false,
                     then after: AfterMove, step: @escaping @MainActor (String) -> Void) async -> String? {
        // 1. Nothing that would be stopped may be working.
        if liveSession(c.cliSessionId, in: from)?.status == "busy" {
            return "\"\(c.title)\" is working right now. Try again when its dot is green."
        }
        if original == .removeNow, c.appRecord != nil, desktopRunning(from),
           let busy = liveSessions(of: from).first(where: { $0.status == "busy" }) {
            return "Claude \(from.displayName) is busy in \"\(busy.name)\". Try again when it's idle, or remove the original later."
        }
        step("Checked that no session it affects is working")

        // 2. Copy.
        let result: SessionMover.Result
        // A running Claude for Mac adds the session itself, through its resume link; a closed one reads our record when it starts.
        let targetApp = instances.first { $0.profileID == to.id }?.appPath
        do { result = try SessionMover.move(cliSessionId: c.cliSessionId, appRecord: c.appRecord, from: from, to: to,
                                            addAppRecord: after == .addToApp && targetApp == nil) }
        catch { return "\(error)" }
        movedFrom[c.cliSessionId] = from.displayName
        step("Copied the conversation to \(to.displayName)")

        // 3. The original.
        if original != .keep {
            let verb = deleteOriginal ? "Deleted it from" : "Removed it from"
            let done = deleteOriginal ? " (its files are in the Trash)" : " (it's in the app's archive)"
            func remove(_ rec: String?) throws {
                if deleteOriginal {
                    try SessionMover.trash(recordAt: rec, cliSessionId: c.cliSessionId, codeFolder: from.code?.configDir)
                } else if let rec { try SessionMover.archive(recordAt: rec) }
            }
            if let rec = c.appRecord {
                if !desktopRunning(from) {
                    do { try remove(rec) } catch { return "\(error)" }
                    step("\(verb) Claude \(from.displayName)\(done)")
                } else if original == .removeNow {
                    await quitDesktop(from)
                    step("Closed Claude \(from.displayName)")
                    do { try remove(rec) } catch { return "\(error)" }
                    step("\(verb) Claude \(from.displayName)\(done)")
                    openDesktop(from)
                    step("Opened Claude \(from.displayName) again")
                } else {
                    PendingArchives.add(profileID: from.id, recordPath: rec, delete: deleteOriginal,
                                        cliSessionId: c.cliSessionId, codeFolder: from.code?.configDir)
                    step("It leaves Claude \(from.displayName) the next time that app closes")
                }
            } else {
                if let live = liveSession(c.cliSessionId, in: from) {
                    kill(live.pid, SIGTERM)
                    step("Stopped the original in its terminal")
                }
                if deleteOriginal {
                    try? await Task.sleep(for: .seconds(1))
                    do { try remove(nil) } catch { return "\(error)" }
                    step("Moved its history in \(from.displayName) to the Trash")
                }
            }
        }

        // 4. The new place.
        switch after {
        case .terminal:
            do { try ProfileManager.openTerminal(to, resume: c.cliSessionId, in: c.cwd) } catch { return "Terminal didn't open: \(error)" }
            step("Opened it in Terminal as \(to.displayName)")
        case .addToApp:
            if let app = targetApp {
                SessionMover.addToRunningApp(at: app, cliSessionId: c.cliSessionId)
                step("Added it to Claude \(to.displayName)'s Code sidebar (it may ask you to confirm taking it over)")
            } else if result.appRecordPath != nil {
                step("Claude \(to.displayName) isn't open: it's in the Code sidebar when you open it")
            } else {
                step("Claude \(to.displayName) has no Code tab sessions yet: open it in Terminal, or run claude --resume there")
            }
        }
        refreshProfiles()
        return nil
    }

    /// Quits a profile's Claude for Mac by its own processes, never another profile's.
    func quitDesktop(_ p: ClaudeProfile) async {
        let pids = instances.filter { $0.profileID == p.id }.map(\.pid)
        for pid in pids { kill(pid, SIGTERM) }
        for _ in 0..<40 where pids.contains(where: { kill($0, 0) == 0 }) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(1))
    }
}

// MARK: - Window

struct MoveSessionView: View {
    @Bindable var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var fromID = ""
    @State private var toID = ""
    @State private var sessionID = ""
    @State private var after: AfterMove = .addToApp
    @State private var original: OriginalMode = .removeWhenClosed
    @State private var deleteOriginal = false
    @State private var candidates: [MoveCandidate] = []
    @State private var confirmed = false
    @State private var steps: [String] = []
    @State private var working = false
    @State private var failure: String?
    @State private var finished = false

    private var profiles: [ClaudeProfile] { model.profiles.filter { $0.code != nil } }
    private var from: ClaudeProfile? { profiles.first { $0.id == fromID } }
    private var to: ClaudeProfile? { profiles.first { $0.id == toID } }
    private var session: MoveCandidate? { candidates.first { $0.cliSessionId == sessionID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if working || finished { progress } else { form }
        }
        .padding(20)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: start)
        .onChange(of: fromID) { reload() }
        .onChange(of: model.moveRequest) { if model.moveRequest != nil { start() } }
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        if let s = session, let f = from {
            VStack(alignment: .leading, spacing: 2) {
                Text("Move \u{201C}\(s.title)\u{201D}").font(.title3.weight(.semibold))
                Text(facts(s, f)).font(.callout).foregroundStyle(.secondary)
            }
        } else {
            Text("Move a session").font(.title3.weight(.semibold))
        }

        HStack(spacing: 10) {
            Picker("", selection: $fromID) { ForEach(profiles) { Text($0.displayName).tag($0.id) } }
                .labelsHidden().fixedSize()
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Picker("", selection: $toID) {
                ForEach(profiles.filter { $0.id != fromID }) { Text(budgetLabel($0)).tag($0.id) }
            }
            .labelsHidden().fixedSize()
            Spacer()
        }
        Picker("Session", selection: $sessionID) {
            if candidates.isEmpty { Text("No Code sessions").tag("") }
            ForEach(candidates) { c in Text("\(c.title)  ·  \((c.cwd as NSString).lastPathComponent)").tag(c.cliSessionId) }
        }
        .disabled(candidates.isEmpty)

        if let s = session, let f = from, let t = to {
            if let e = SessionMover.firstReplyCost(model.usageRecords(session: s.cliSessionId, in: f)) {
                note("The first reply in \(t.displayName) reads the whole conversation again: about \(UsageFormat.tokens(e.tokens)) tokens, roughly \(UsageFormat.dollars(e.dollars)). Run /compact in the session first to make that smaller.")
            }
            Divider()
            group("The original in \(f.displayName)") {
                if s.appRecord != nil && model.desktopRunning(f) {
                    let n = model.liveSessions(of: f).count
                    option("Remove it now", "Claude \(f.displayName) restarts to drop it\(n > 0 ? "; its \(n) running session\(n == 1 ? " stops" : "s stop") for a moment" : ""). Not for the Claude you're chatting in.", .removeNow, $original)
                    option("Remove it when Claude \(f.displayName) next closes", "It stays in the sidebar until then. Don't keep using it.", .removeWhenClosed, $original)
                } else {
                    option("Remove it", s.appRecord == nil ? "Stops it in its terminal; the history stays on disk." : "Claude \(f.displayName) isn't open, so it's removed right away.", .removeWhenClosed, $original)
                }
                option("Keep it", "Both copies stay. Use only one of them.", .keep, $original)
                if original != .keep {
                    Toggle(isOn: $deleteOriginal) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Delete it instead of archiving")
                            Text("Its entry and its history in \(f.displayName) go to the Trash, so it can't be reopened there. Archiving keeps a way back.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox).padding(.leading, 24)
                }
            }
            group("Then, in \(t.displayName)") {
                option("Add it to Claude \(t.displayName)", model.desktopRunning(t) ? "It appears in the Code sidebar right away. Nothing is interrupted." : "Claude \(t.displayName) isn't open: it's in the Code sidebar when you open it.", .addToApp, $after)
                option("Open it in Terminal", "Continues right away with claude --resume, as \(t.displayName).", .terminal, $after)
            }
            Toggle(isOn: $confirmed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The whole conversation moves to \(t.displayName)").foregroundStyle(.red)
                    Text("Code, files and data it holds will be read by that account and its organization. Check that the owner of this work allows it.")
                        .font(.caption).foregroundStyle(.red.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        HStack {
            Spacer()
            Button("Cancel") { dismissWindow(id: "move-session") }
            Button("Move Session") { move() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(session == nil || to == nil || !confirmed)
        }
    }

    private func facts(_ s: MoveCandidate, _ f: ClaudeProfile) -> String {
        let rs = model.usageRecords(session: s.cliSessionId, in: f)
        let week = UsageTotals.of(rs.filter { $0.time >= UsageReport.weekStart() }).cost
        let live = model.liveSession(s.cliSessionId, in: f)
        let state = live == nil ? "" : live?.status == "busy" ? " · working now" : " · open, idle"
        return "\((s.cwd as NSString).lastPathComponent) · \(UsageFormat.dollars(week)) this week\(state)"
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.semibold))
            content()
        }
    }

    private func option<T: Hashable>(_ title: String, _ detail: String, _ value: T, _ selection: Binding<T>) -> some View {
        Button { selection.wrappedValue = value } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selection.wrappedValue == value ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selection.wrappedValue == value ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Progress

    @ViewBuilder private var progress: some View {
        Text(session.map { "Moving \u{201C}\($0.title)\u{201D}" } ?? "Moving").font(.title3.weight(.semibold))
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, s in
                Label { Text(s) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            if working { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working…").foregroundStyle(.secondary) } }
            if let f = failure {
                Label(f, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Spacer()
            if failure != nil && !working { Button("Back") { steps = []; failure = nil; finished = false } }
            Button("Done") { dismissWindow(id: "move-session") }.keyboardShortcut(.defaultAction).disabled(working)
        }
    }

    // MARK: State

    private func budgetLabel(_ p: ClaudeProfile) -> String {
        guard let b = model.budgets[p.id] else { return p.displayName }
        let left = b - model.weekCost(of: p)
        return "\(p.displayName) (\(left > 0 ? "\(UsageFormat.dollars(left)) left this week" : "over budget"))"
    }

    private func start() {
        steps = []; failure = nil; finished = false; working = false; confirmed = false
        let req = model.moveRequest
        fromID = req?.from ?? (fromID.isEmpty ? profiles.first?.id ?? "" : fromID)
        reload(preselect: req?.session)
        model.moveRequest = nil
    }

    private func reload(preselect: String? = nil) {
        guard let f = from else { candidates = []; return }
        candidates = model.moveCandidates(from: f)
        sessionID = preselect.flatMap { id in candidates.first { $0.cliSessionId == id }?.cliSessionId } ?? candidates.first?.cliSessionId ?? ""
        if toID == fromID || to == nil {
            let others = profiles.filter { $0.id != fromID }
            toID = others.max { left($0) < left($1) }?.id ?? ""
        }
        if original == .removeNow && !model.desktopRunning(f) { original = .removeWhenClosed }
    }

    private func left(_ p: ClaudeProfile) -> Double { (model.budgets[p.id] ?? 0) - model.weekCost(of: p) }

    private func move() {
        guard let s = session, let f = from, let t = to else { return }
        working = true; steps = []; failure = nil
        Task {
            failure = await model.performMove(s, from: f, to: t, original: original, deleteOriginal: deleteOriginal, then: after) { steps.append($0) }
            working = false; finished = true
        }
    }
}
