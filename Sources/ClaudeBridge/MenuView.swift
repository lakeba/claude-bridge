import SwiftUI
import BridgeCore

struct MenuView: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header.padding(.horizontal, 10).padding(.top, 4)
            if Backend.isConfigured {
                MenuDivider()
                MenuAccountSection(model: model)
            }
            if !model.snapshot.untrustedVersions.isEmpty, case .paused = model.snapshot.status {
                untrustedBanner
            }
            if case .available(let r) = model.updater.state {
                HStack {
                    Label("Claude Bridge \(r.version) is available.", systemImage: "arrow.down.circle.fill")
                    Spacer()
                    Button("Install") { model.updater.install(r) }.controlSize(.small)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 5)
            } else if case .downloading = model.updater.state {
                Label("Installing the update…", systemImage: "arrow.down.circle").padding(.horizontal, 10)
            }
            if !model.claudeInstalled {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Claude isn't installed on this Mac yet.", systemImage: "info.circle")
                    Text("Claude Bridge works with Claude Desktop and Claude Code. Install Claude, sign in, then come back here to add profiles.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                MenuItem("Get Claude for Mac…") { NSWorkspace.shared.open(URL(string: "https://claude.ai/download")!) }
            }
            if model.claudeInstalled && model.profiles.count < 2 {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "person.2.badge.plus").foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Add your other Claude account as a profile. With two, their Claude Code sessions can talk to each other.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("New Profile…") { MenuPanel.close(); openWindow(id: "new-profile"); activateApp() }
                            .controlSize(.small)
                    }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 5)
            }
            ForEach(model.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
            if let err = model.lastError {
                Label(err, systemImage: "xmark.octagon.fill")
                    .font(.callout).foregroundStyle(.red).lineLimit(3)
                    .padding(.horizontal, 10)
            }
            MenuDivider()
            profilesSection
            MenuDivider()
            bridgeSection.padding(.horizontal, 10)
            if !model.snapshot.inbox.isEmpty {
                MenuDivider()
                inboxSection.padding(.horizontal, 10)
            }
            MenuDivider()
            activitySection.padding(.horizontal, 10)
            MenuDivider()
            footer
        }
        .font(.body)
        .padding(5)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in Color.clear.preference(key: MenuHeightKey.self, value: g.size.height) })
        .onPreferenceChange(MenuHeightKey.self) { menuHeight = $0 }
        .background(MenuWindowSizer(height: menuHeight))
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { model.refreshProfiles() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: model.statusSymbol)
                .font(.title3)
                .foregroundStyle(statusColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude Bridge")
                Text(model.snapshot.status.detail ?? model.snapshot.status.title)
                    .foregroundStyle(.secondary).lineLimit(2)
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
                .font(.callout)
            Button("Trust these versions and resume") { model.trustCurrentVersions() }
                .controlSize(.small)
        }
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 5)
    }

    // MARK: Profiles

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Profiles").padding(.horizontal, 10)
            ForEach(model.profiles) { p in
                ProfileRow(profile: p, account: model.accounts[p.id], photo: model.photos[p.id], status: model.statuses[p.id] ?? ProfileStatus(),
                           hasDesktop: model.claudeAppInstalled, hasCode: model.claudeCLIInstalled,
                           sessions: model.config.account(p.sessionsDir ?? "").map { model.sessions(in: $0).count } ?? 0,
                           todayCost: model.cost(of: p, in: .today),
                           openDesktop: { MenuPanel.close(); model.openDesktop(p) },
                           openTerminal: { MenuPanel.close(); model.openTerminal(p) })
                    .padding(.horizontal, 10)
            }
            MenuItem("New Profile…") { openWindow(id: "new-profile"); activateApp() }
        }
    }

    // MARK: Bridge

    private var bridgeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("Sessions")
                Spacer()
                Text("Allowed").font(.callout).foregroundStyle(.secondary)
            }
            // Smaller groups first, so a long list never pushes another account out of sight.
            let accounts = model.config.accounts.filter { $0.enabled && (!model.sessions(in: $0).isEmpty || !model.idleSidebarSessions(in: $0).isEmpty) }
                .sorted { model.sessions(in: $0).count < model.sessions(in: $1).count }
            if accounts.isEmpty {
                Text("No Claude Code sessions are running.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(accounts) { account in
                        accountHeader(account)
                        ForEach(visibleSessions(account)) { s in sessionRow(s) }
                        if isExpanded(account) { inactiveRow(account) }
                    }
                }
                .padding(.trailing, 4)
                .background(GeometryReader { g in
                    Color.clear.preference(key: ListHeightKey.self, value: g.size.height)
                })
            }
            // A menu bar window takes each view's smallest height, and a ScrollView's is almost
            // zero: size it to its measured content (up to 340 pt) or the list disappears.
            .frame(height: min(340, listHeight))
            .onPreferenceChange(ListHeightKey.self) { listHeight = $0 }
            ForEach(model.relay.paired) { m in pairedMacGroup(m) }
            Text("From an allowed session, message \"\(model.config.bridgeName)\" with \"@Session name: text\".")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @State private var listHeight: CGFloat = 60
    @State private var menuHeight: CGFloat = 0

    /// Account groups the user opened. Closed groups still show their allowed sessions.
    @AppStorage("expandedAccounts") private var expandedAccounts = ""

    private func isExpanded(_ a: AccountConfig) -> Bool {
        expandedAccounts.split(separator: "\n").contains { $0 == a.id }
    }

    private func toggle(_ a: AccountConfig) {
        var set = Set(expandedAccounts.split(separator: "\n").map(String.init))
        if set.contains(a.id) { set.remove(a.id) } else { set.insert(a.id) }
        expandedAccounts = set.sorted().joined(separator: "\n")
    }

    private func visibleSessions(_ a: AccountConfig) -> [SessionRecord] {
        let all = model.sessions(in: a)
        return isExpanded(a) ? all : all.filter { model.isAllowed($0) }
    }

    private func accountHeader(_ a: AccountConfig) -> some View {
        let all = model.sessions(in: a)
        let allowed = all.filter { model.isAllowed($0) }.count
        return Button { withAnimation(.snappy(duration: 0.15)) { toggle(a) } } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded(a) ? 90 : 0))
                    .font(.caption.weight(.semibold))
                    .frame(width: 10)
                Text(ProfileNaming.titleCase(a.label)).fontWeight(.medium)
                Text("\(all.count) session\(all.count == 1 ? "" : "s") · \(allowed) allowed")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.top, 2)
        .help(isExpanded(a) ? "Show only allowed sessions" : "Show all sessions")
    }

    @State private var showAllIdle: Set<String> = []

    /// Sessions on a paired Mac, by profile, each with Bring Here.
    @ViewBuilder private func pairedMacGroup(_ m: PairedMac) -> some View {
        let all = model.relay.remoteSessions[m.pairID] ?? []
        HStack(spacing: 4) {
            Image(systemName: "laptopcomputer").font(.caption).frame(width: 10)
            Text(m.peerName).fontWeight(.medium)
            Spacer()
            Circle().fill(model.relay.isOnline(m) ? Color.green : Color.secondary).frame(width: 6, height: 6)
            Text(model.relay.isOnline(m) ? "online" : "offline").font(.callout)
        }
        .foregroundStyle(.secondary).padding(.top, 6)
        .onAppear { model.relay.refreshRemoteSessions() }
        if all.isEmpty {
            Text(model.relay.isOnline(m) ? "Asking for its sessions…" : "It needs to be awake with Claude Bridge running.")
                .font(.callout).foregroundStyle(.secondary).padding(.leading, 14)
        }
        let profiles = all.reduce(into: [String]()) { if !$0.contains($1.profile) { $0.append($1.profile) } }
        ForEach(profiles, id: \.self) { prof in
            let list = all.filter { $0.profile == prof }
            let active = list.filter { $0.state != "inactive" }
            let inactive = list.filter { $0.state == "inactive" }
            let key = "peer-\(m.pairID)-\(prof)"
            let open = inactiveExpandedIDs.split(separator: "\n").contains { $0 == key }
            let more = showAllIdle.contains(key)
            Text(prof.isEmpty ? "Sessions" : prof).font(.callout).foregroundStyle(.secondary).padding(.leading, 14).padding(.top, 2)
            ForEach(active) { s in remoteRow(s, m).padding(.leading, 8) }
            if !inactive.isEmpty {
                Button {
                    var set = Set(inactiveExpandedIDs.split(separator: "\n").map(String.init))
                    if open { set.remove(key) } else { set.insert(key) }
                    inactiveExpandedIDs = set.sorted().joined(separator: "\n")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption2.weight(.semibold)).frame(width: 10)
                        Text("Inactive sessions"); Text("\(inactive.count)").foregroundStyle(.tertiary); Spacer()
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout).padding(.leading, 22)
                if open {
                    ForEach(more ? inactive : Array(inactive.prefix(8))) { s in remoteRow(s, m).padding(.leading, 20) }
                    if !more && inactive.count > 8 {
                        Button("\(inactive.count - 8) more…") { showAllIdle.insert(key) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout).padding(.leading, 40)
                    }
                }
            }
        }
    }

    private func remoteRow(_ s: RemoteSession, _ m: PairedMac) -> some View {
        HStack(spacing: 6) {
            if s.state == "inactive" { Circle().stroke(Color.secondary, lineWidth: 1).frame(width: 6, height: 6) }
            else { Circle().fill(s.state == "busy" ? Color.orange : Color.green).frame(width: 6, height: 6) }
            Text(s.title).lineLimit(1).truncationMode(.middle).foregroundStyle(s.state == "inactive" ? .secondary : .primary)
            if s.state == "busy" { Text("working").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button("Bring Here…") { MenuPanel.close(); model.openBring(s, from: m) }.controlSize(.small)
        }
        .padding(.leading, 14)
    }
    /// Account groups whose inactive sessions are shown.
    @AppStorage("inactiveExpanded") private var inactiveExpandedIDs = ""

    /// The last row of an account group: its sidebar sessions that aren't running, collapsed.
    @ViewBuilder private func inactiveRow(_ a: AccountConfig) -> some View {
        let idle = model.idleSidebarSessions(in: a).count
        if idle > 0 {
            let open = inactiveExpandedIDs.split(separator: "\n").contains { $0 == a.id }
            Button {
                var set = Set(inactiveExpandedIDs.split(separator: "\n").map(String.init))
                if open { set.remove(a.id) } else { set.insert(a.id) }
                withAnimation(.snappy(duration: 0.15)) { inactiveExpandedIDs = set.sorted().joined(separator: "\n") }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                        .font(.caption2.weight(.semibold)).frame(width: 10)
                    Text("Inactive sessions")
                    Text("\(idle)").foregroundStyle(.tertiary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout).padding(.leading, 14)
            .help("Sessions in Claude's sidebar that aren't running. Click one to open it.")
            if open { idleRows(a).padding(.leading, 12) }
        }
    }

    /// Sessions in that account's Claude sidebar that aren't running: greyed, click to open them there.
    @ViewBuilder private func idleRows(_ a: AccountConfig) -> some View {
        let idle = model.idleSidebarSessions(in: a)
        let shown = showAllIdle.contains(a.id) ? idle : Array(idle.prefix(6))
        ForEach(shown) { s in
            Button { MenuPanel.close(); model.openInClaude(s, account: a) } label: {
                HStack(spacing: 6) {
                    Circle().stroke(Color.secondary, lineWidth: 1).frame(width: 6, height: 6)
                    Text(s.title).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    if let src = model.movedFrom[s.cliSessionId] {
                        Text("from \(src)").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { model.config.account(a.id)?.allowedSessions.contains(s.title) == true },
                                             set: { model.setAllowed(name: s.title, in: a, $0) }))
                        .toggleStyle(.checkbox).labelsHidden()
                }
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Not running. Click to open it in Claude \(model.profile(forAccount: a)?.displayName ?? "").")
        }
        if idle.count > shown.count {
            Button("\(idle.count - shown.count) more not running…") { showAllIdle.insert(a.id) }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout).padding(.leading, 26)
        }
    }

    private func sessionRow(_ s: SessionRecord) -> some View {
        HStack(spacing: 6) {
            Circle().fill(s.status == "busy" ? Color.orange : Color.green).frame(width: 6, height: 6)
            Text(s.name).lineLimit(1).truncationMode(.middle)
            if let id = s.sessionId, let src = model.movedFrom[id] {
                Text("from \(src)").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.15), in: Capsule()).foregroundStyle(Color.accentColor)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { model.isAllowed(s) }, set: { model.setAllowed(s, $0) }))
                .toggleStyle(.checkbox).labelsHidden()
        }
        .padding(.leading, 14)
        .contentShape(Rectangle())
        .contextMenu {
            if let p = model.profiles.first(where: { $0.sessionsDir == s.accountID }), s.sessionId != nil {
                Button("Move to Another Account…") {
                    model.moveRequest = MoveRequest(from: p.id, session: s.sessionId)
                    MenuPanel.close(); openWindow(id: "move-session"); activateApp()
                }
            }
        }
    }

    // MARK: Inbox

    private var inboxSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionTitle("Replies to you")
                if model.unreadReplies > 0 {
                    Text("\(model.unreadReplies) new").font(.caption.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                }
                Spacer()
                Button("Open") { MenuPanel.close(); openWindow(id: "messages"); activateApp() }
                    .buttonStyle(.borderless).controlSize(.small)
            }
            ForEach(model.snapshot.inbox.prefix(2)) { m in
                Text("\(m.from): \(m.text)").font(.callout).lineLimit(2)
            }
        }
    }

    // MARK: Activity

    /// Whether the Activity section is open. Closed, it shows only its heading and counts.
    @AppStorage("activityExpanded") private var activityExpanded = false

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.snappy(duration: 0.15)) { activityExpanded.toggle() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(activityExpanded ? 90 : 0))
                        .font(.caption.weight(.semibold))
                        .frame(width: 10)
                        .foregroundStyle(.secondary)
                    SectionTitle("Activity")
                    Spacer()
                    Text("\(model.snapshot.forwarded) forwarded · \(model.snapshot.rejected) not delivered")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(activityExpanded ? "Hide recent activity" : "Show recent activity")
            if activityExpanded {
                let events = model.snapshot.events.filter { $0.kind != .info }.prefix(5)
                if events.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary).padding(.leading, 14)
                }
                ForEach(Array(events)) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: icon(e.kind)).foregroundStyle(color(e.kind)).font(.callout)
                        Text(e.text).font(.callout).lineLimit(2)
                        Spacer()
                        Text(e.date, style: .time).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 14)
                }
            }
        }
    }

    private func icon(_ k: BridgeEvent.Kind) -> String {
        switch k {
        case .forwarded: return "arrow.left.arrow.right"
        case .sent: return "paperplane"
        case .received: return "tray.and.arrow.down"
        case .rejected: return "arrow.uturn.backward"
        case .dropped: return "minus.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.octagon"
        case .info: return "info.circle"
        }
    }

    private func color(_ k: BridgeEvent.Kind) -> Color {
        switch k {
        case .forwarded, .sent, .received: return .green
        case .rejected, .warning: return .orange
        case .error: return .red
        default: return .secondary
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 0) {
            MenuItem("Message a Session…") {
                openWindow(id: "messages"); activateApp()
            }
            MenuItem("Settings…", shortcut: "⌘,") { model.settingsTab = .general; openSettings(); activateApp() }
                .keyboardShortcut(",", modifiers: .command)
            MenuItem(model.plugins.waiting.isEmpty ? "Plugins…" : "Plugins… (waiting for your OK)") { openWindow(id: "plugins"); activateApp() }
            MenuItem("Usage…") { openWindow(id: "usage"); activateApp() }
            MenuItem("Clean Up Sessions…") { openWindow(id: "cleanup"); activateApp() }
            MenuItem(model.doctorIssues > 0 ? "Doctor… (\(model.doctorIssues) to look at)" : "Doctor…") {
                openWindow(id: "doctor"); activateApp()
            }
            MenuItem("Open Log") { NSWorkspace.shared.open(model.logFileURL) }
            MenuDivider()
            MenuItem("Quit Claude Bridge", shortcut: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
    }
}

struct ProfileRow: View {
    let profile: ClaudeProfile
    let account: AccountInfo?
    let photo: NSImage?
    let status: ProfileStatus
    var hasDesktop = true
    var hasCode = true
    let sessions: Int
    var todayCost: Double? = nil
    let openDesktop: () -> Void
    let openTerminal: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProfileBadge(profile: profile, account: account, photo: photo, size: 32)
                .overlay(alignment: .bottomTrailing) {
                    if status.desktopRunning {
                        Circle().fill(.green).frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.displayName)
                if let email = account?.email {
                    Text(email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if profile.desktop != nil {
                Button(action: openDesktop) {
                    Image(systemName: status.desktopRunning ? "macwindow.on.rectangle" : "macwindow")
                }
                .help(!hasDesktop ? "Claude Desktop isn't installed" : status.desktopRunning ? "Bring Claude \(profile.displayName) to the front" : "Open Claude Desktop (\(profile.displayName))")
                .disabled(!hasDesktop)
            }
            if profile.code != nil {
                Button(action: openTerminal) { Image(systemName: "terminal") }
                    .help(hasCode ? "Open Claude Code in Terminal (\(profile.displayName))" : "Claude Code isn't installed")
                    .disabled(!hasCode)
            }
        }
        .buttonStyle(.borderless)
    }

    private var subtitle: String {
        var parts: [String] = []
        if profile.isDefault && !hasDesktop && !hasCode { return "Claude not installed" }
        if profile.desktop != nil && hasDesktop {
            parts.append(status.desktopRunning ? (status.desktopSignedIn ? "Open" : "Open, not signed in") : "Closed")
        }
        if profile.code != nil && hasCode { parts.append("\(sessions) running") }
        if let c = todayCost, c >= 0.01 { parts.append("\(UsageFormat.dollars(c)) today") }
        return parts.joined(separator: " · ")
    }
}

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct MenuHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// SwiftUI's menu bar window grows with its content but does not shrink back: the content
/// ends up centred in a taller, see-through window. This sets the window to the content's
/// height whenever it changes, keeping its top edge under the menu bar icon.
private struct MenuWindowSizer: NSViewRepresentable {
    let height: CGFloat
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let height = height
        DispatchQueue.main.async {
            guard height > 0, let window = view.window else { return }
            MenuPanel.window = window
            let current = window.contentRect(forFrameRect: window.frame)
            guard abs(current.height - height) > 0.5 else { return }
            var content = current
            content.origin.y = current.maxY - height
            content.size.height = height
            window.setFrame(window.frameRect(forContentRect: content), display: true, animate: false)
        }
    }
}

/// A full-width menu row that highlights on hover, like the items of a native menu.
/// The menu bar window, so anything that opens another window can close the menu first.
@MainActor
enum MenuPanel {
    static weak var window: NSWindow?
    static func close() { window?.close() }
}

struct MenuItem: View {
    let title: String
    var shortcut: String?
    let action: () -> Void
    @State private var hover = false

    init(_ title: String, shortcut: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button { MenuPanel.close(); action() } label: {
            HStack {
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).foregroundStyle(hover ? Color.white.opacity(0.75) : Color.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(hover ? Color.white : Color.primary)
            .background(hover ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A native-looking menu separator (inset, hairline).
struct MenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 10).padding(.vertical, 2)
    }
}
