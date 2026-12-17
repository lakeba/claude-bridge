import SwiftUI
import BridgeCore

struct MenuView: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !model.snapshot.untrustedVersions.isEmpty, case .paused = model.snapshot.status {
                untrustedBanner
            }
            if let err = model.lastError {
                Label(err, systemImage: "xmark.octagon.fill")
                    .font(.caption).foregroundStyle(.red).lineLimit(3)
            }
            Divider()
            profilesSection
            Divider()
            bridgeSection
            Divider()
            activitySection
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 360)
        .onAppear { model.refreshProfiles() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: model.statusSymbol)
                .font(.title2)
                .foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude Bridge").font(.headline)
                Text(model.snapshot.status.detail ?? model.snapshot.status.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { model.config.enabled }, set: { model.setEnabled($0) }))
                .toggleStyle(.switch).labelsHidden()
                .help(model.config.enabled ? "Turn the bridge off" : "Turn the bridge on")
        }
    }

    private var statusColor: Color {
        switch model.snapshot.status {
        case .running: return .green
        case .paused, .waiting: return .orange
        case .failed: return .red
        default: return .secondary
        }
    }

    private var untrustedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("A Claude Code version the bridge has not been tested with is running: \(model.snapshot.untrustedVersions.joined(separator: ", ")). The bridge stepped out of every account.")
                .font(.caption)
            Button("Trust these versions and resume") { model.trustCurrentVersions() }
                .controlSize(.small)
        }
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Profiles

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("Profiles")
                Spacer()
                Button {
                    openWindow(id: "new-profile"); activateApp()
                } label: { Label("New", systemImage: "plus") }
                .buttonStyle(.borderless).controlSize(.small)
            }
            ForEach(model.profiles) { p in
                ProfileRow(profile: p, status: model.statuses[p.id] ?? ProfileStatus(),
                           sessions: model.snapshot.sessions.filter { $0.accountID == p.sessionsDir }.count,
                           openDesktop: { model.openDesktop(p) },
                           openTerminal: { model.openTerminal(p) })
            }
        }
    }

    // MARK: Bridge

    private var bridgeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("Sessions")
                Spacer()
                Text("Allowed").font(.caption2).foregroundStyle(.secondary)
            }
            let accounts = model.config.accounts.filter { $0.enabled && !model.sessions(in: $0).isEmpty }
            if accounts.isEmpty {
                Text("No Claude Code sessions are running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(accounts) { account in
                        Text(account.label).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                        ForEach(model.sessions(in: account)) { s in
                            HStack(spacing: 6) {
                                Circle().fill(s.status == "busy" ? Color.orange : Color.green).frame(width: 6, height: 6)
                                Text(s.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Toggle("", isOn: Binding(get: { model.isAllowed(s) }, set: { model.setAllowed(s, $0) }))
                                    .toggleStyle(.checkbox).labelsHidden()
                            }
                            .font(.callout)
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: accounts.flatMap { model.sessions(in: $0) }.count < 9)
            Text("From an allowed session, message \"\(model.config.bridgeName)\" with \"@Session name: text\".")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Activity

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionTitle("Activity")
                Spacer()
                Text("\(model.snapshot.forwarded) forwarded · \(model.snapshot.rejected) not delivered")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            let events = model.snapshot.events.filter { $0.kind != .info }.prefix(5)
            if events.isEmpty {
                Text("Nothing yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(events)) { e in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon(e.kind)).foregroundStyle(color(e.kind)).font(.caption2)
                    Text(e.text).font(.caption).lineLimit(2)
                    Spacer()
                    Text(e.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func icon(_ k: BridgeEvent.Kind) -> String {
        switch k {
        case .forwarded: return "arrow.left.arrow.right"
        case .rejected: return "arrow.uturn.backward"
        case .dropped: return "minus.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.octagon"
        case .info: return "info.circle"
        }
    }

    private func color(_ k: BridgeEvent.Kind) -> Color {
        switch k {
        case .forwarded: return .green
        case .rejected, .warning: return .orange
        case .error: return .red
        default: return .secondary
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button("Settings…") { openSettings(); activateApp() }
            Button("Log") { NSWorkspace.shared.open(model.logFileURL) }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }
}

struct ProfileRow: View {
    let profile: ClaudeProfile
    let status: ProfileStatus
    let sessions: Int
    let openDesktop: () -> Void
    let openTerminal: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: profile.isDefault ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                .foregroundStyle(status.desktopRunning ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.displayName).font(.callout)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if profile.desktop != nil {
                Button(action: openDesktop) { Image(systemName: "macwindow") }
                    .help("Open Claude Desktop (\(profile.displayName))")
            }
            if profile.code != nil {
                Button(action: openTerminal) { Image(systemName: "terminal") }
                    .help("Open Claude Code in Terminal (\(profile.displayName))")
            }
        }
        .buttonStyle(.borderless)
    }

    private var subtitle: String {
        var parts: [String] = []
        if profile.desktop != nil { parts.append(status.desktopRunning ? "Desktop open" : "Desktop") }
        if profile.code != nil { parts.append(sessions == 1 ? "1 Code session" : "\(sessions) Code sessions") }
        return parts.joined(separator: " · ")
    }
}
