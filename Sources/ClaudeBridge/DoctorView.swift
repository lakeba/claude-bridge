import SwiftUI
import AppKit
import BridgeCore

extension AppModel {
    /// The facts the app already knows live; the rest is read from disk off the main thread.
    func runDoctor() {
        doctorRunning = true
        var f = Doctor.Facts()
        f.profiles = profiles
        f.statuses = statuses
        f.bridgeEnabled = config.enabled
        f.bridgeStatus = snapshot.status
        f.untrustedVersions = snapshot.untrustedVersions.filter { !$0.hasPrefix("peer protocol") }
        f.socketDir = config.socketDir
        f.bridgeName = config.bridgeName
        f.sessionsNamedLikeBridge = snapshot.sessions.filter { $0.name == config.bridgeName }.map { label(for: $0.accountID) }
        f.usesSparkle = updater.usesSparkle
        let running = instances.compactMap { i in i.profileID.map { ($0, i.pid) } }
        for p in profiles where p.desktop != nil && p.code != nil {
            let plan = cleanupPlan(for: p, options: .init())
            f.sidebarCounts[p.id] = (SessionMover.appSessions(of: p).count, plan.total)
        }
        Task {
            let checks = await Task.detached { () -> [Doctor.Check] in
                var facts = f
                for (id, pid) in running { if let dir = Doctor.configDir(ofPID: pid) { facts.runningConfigDirs[id] = dir } }
                Doctor.gatherLocalFacts(into: &facts)
                return Doctor.run(facts)
            }.value
            doctorChecks = checks
            doctorRunning = false
            doctorCheckedAt = Date()
        }
    }

    func apply(_ fix: Doctor.Fix) {
        switch fix {
        case .updateCopy(let id):
            guard let p = profiles.first(where: { $0.id == id }) else { break }
            do { _ = try ProfileManager.ensureCopy(p, force: true); lastError = nil } catch { lastError = "\(error)" }
        case .reapplyColor(let id):
            guard let p = profiles.first(where: { $0.id == id }), let c = p.desktop?.color else { break }
            do { try ProfileColors.apply(c, to: p); lastError = nil } catch { lastError = "\(error)" }
        case .trustVersions: trustCurrentVersions()
        case .turnBridgeOn: setEnabled(true)
        case .installClaude: NSWorkspace.shared.open(URL(string: "https://claude.ai/download")!)
        case .installGH: NSWorkspace.shared.open(URL(string: "https://cli.github.com")!)
        case .revealLog: NSWorkspace.shared.open(logFileURL)
        case .cleanUp: return   // DoctorView opens the window
        case .restartDesktop(let id):
            guard let p = profiles.first(where: { $0.id == id }) else { break }
            if let busy = liveSessions(of: p).first(where: { $0.status == "busy" }) {
                lastError = "Claude \(p.displayName) is working in \"\(busy.name)\". Try again when it's idle."
                return
            }
            Task { await quitDesktop(p); openDesktop(p); try? await Task.sleep(for: .seconds(3)); runDoctor() }
            return
        }
        refreshProfiles()
        // Give the bridge a moment to pick up a config change before checking again.
        Task { try? await Task.sleep(for: .seconds(1)); runDoctor() }
    }

    var doctorIssues: Int { doctorChecks.filter { $0.level >= .warning }.count }
}

struct DoctorView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false

    private var areas: [(String, [Doctor.Check])] {
        var order: [String] = []
        var groups: [String: [Doctor.Check]] = [:]
        for c in model.doctorChecks {
            if groups[c.area] == nil { order.append(c.area) }
            groups[c.area, default: []].append(c)
        }
        return order.map { ($0, groups[$0]!) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.doctorChecks.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(areas, id: \.0) { area, checks in
                        Section(area) {
                            ForEach(checks) { CheckRow(check: $0) { fix in
                                if case .cleanUp(let id) = fix {
                                    model.cleanupProfile = id
                                    openWindow(id: "cleanup"); activateApp()
                                } else { model.apply(fix) }
                            } }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).padding(8)
            }
        }
        .frame(width: 560, height: 520)
        .onAppear { model.runDoctor() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: summarySymbol).font(.system(size: 28)).foregroundStyle(summaryColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryTitle).font(.headline)
                Text(model.doctorCheckedAt.map { "Checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "Checking…")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(copied ? "Copied" : "Copy Report") {
                let text = Doctor.report(model.doctorChecks, appVersion: model.updater.currentVersion)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .help("A plain-text summary to paste into a GitHub issue. It holds paths and versions, no account details.")
            Button("Check Again") { copied = false; model.runDoctor() }
                .disabled(model.doctorRunning)
        }
        .padding(16)
    }

    private var worst: Doctor.Level { Doctor.worst(model.doctorChecks) }
    private var summaryTitle: String {
        if model.doctorChecks.isEmpty { return "Checking your setup…" }
        switch worst {
        case .ok, .info: return "Everything looks right"
        case .warning: return model.doctorIssues == 1 ? "1 thing to look at" : "\(model.doctorIssues) things to look at"
        case .problem: return "Something needs fixing"
        }
    }
    private var summarySymbol: String {
        switch worst {
        case .ok, .info: return "checkmark.seal.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        }
    }
    private var summaryColor: Color { CheckRow.color(worst) }
}

struct CheckRow: View {
    let check: Doctor.Check
    let fix: (Doctor.Fix) -> Void

    static func color(_ l: Doctor.Level) -> Color {
        switch l {
        case .ok: return .green
        case .info: return .secondary
        case .warning: return .orange
        case .problem: return .red
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Self.color(check.level)).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                if !check.detail.isEmpty {
                    Text(check.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let f = check.fix {
                Button(check.fixLabel ?? "Fix") { fix(f) }
            }
        }
    }

    private var symbol: String {
        switch check.level {
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.circle.fill"
        }
    }
}
