import SwiftUI
import UniformTypeIdentifiers
import BridgeCore

/// Every profile side by side, with its plugins. Drag one onto another profile to copy it.
struct PluginsView: View {
    @Bindable var model: AppModel
    @State private var search = ""
    @State private var onlyDifferences = false
    @State private var table = false
    private var board: PluginBoard { model.plugins }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search plugins", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                Toggle("Only differences", isOn: $onlyDifferences)
                Spacer()
                Button { Task { await board.reload() } } label: { Image(systemName: "arrow.clockwise") }.help("Read the plugins again")
                Picker("View", selection: $table) { Text("Side by side").tag(false); Text("Table").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(12)
            Divider()
            if !board.loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if table { PluginTable(board: board, show: show) }
            else {
                columns
                HStack(spacing: 12) {
                    DropArea(board: board, text: "Drop here to copy to every profile", icon: "square.on.square") { board.drop(board.dragging, on: board.profiles.map(\.id)) }
                    DropArea(board: board, text: "Drop here to remove", icon: "trash") { board.remove(board.dragging) }.frame(maxWidth: 280)
                }
                .padding([.horizontal, .bottom], 12)
            }
            Divider()
            status
        }
        .frame(minWidth: 620, idealWidth: 940, minHeight: 480, idealHeight: 640)
        .task { await board.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await board.reload() } }
        .sheet(item: Binding(get: { board.ask }, set: { board.ask = $0 })) { AskSheet(model: model, ask: $0) }
    }

    private func show(_ p: InstalledPlugin) -> Bool {
        (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || p.marketplace.localizedCaseInsensitiveContains(search))
            && (!onlyDifferences || board.profiles.contains { pr in
                guard let x = board.plugins[pr.id]?.first(where: { $0.id == p.id }) else { return true }
                return x.version != p.version || x.enabled != p.enabled
            })
    }

    private var columns: some View {
        GeometryReader { g in
            let n = CGFloat(max(board.profiles.count, 1))
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(board.profiles) { p in
                        ProfileColumn(model: model, profile: p, plugins: (board.plugins[p.id] ?? []).filter(show))
                            .frame(width: max(264, (g.size.width - 24 - 12 * (n - 1)) / n))
                    }
                }
                .padding(12)
                .frame(height: g.size.height)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if let w = board.working { ProgressView().controlSize(.small); Text(w) }
            else if let m = board.message {
                Image(systemName: m.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(m.failed ? .orange : .green)
                Text(m.text).lineLimit(3).textSelection(.enabled)
                if let undo = m.undo { Button("Undo", action: undo).keyboardShortcut("z") }
            } else {
                Text("Drag a plugin onto another profile to copy it. Open Claude Code sessions see changes after a restart.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 14).frame(minHeight: 44)
    }
}

private struct ProfileColumn: View {
    @Bindable var model: AppModel
    let profile: ClaudeProfile
    let plugins: [InstalledPlugin]
    @State private var over = false
    private var board: PluginBoard { model.plugins }

    /// What letting go here would do, while something is being dragged.
    private var offer: (text: String, ok: Bool)? {
        guard !board.dragging.isEmpty else { return nil }
        let moves = board.dragging.map { board.move($0, to: profile.id) }
        if moves.contains(.copy) { return ("Copy to \(profile.displayName)", true) }
        if moves.contains(.update) { return ("Update in \(profile.displayName)", true) }
        if moves.contains(.same) { return ("Already up to date", false) }
        if case .blocked(let why)? = moves.first { return (why, false) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProfileBadge(profile: profile, account: model.accounts[profile.id], photo: model.photos[profile.id], size: 34)
                VStack(alignment: .leading, spacing: 0) {
                    Text(profile.displayName).font(.headline)
                    Text(model.accounts[profile.id]?.email ?? "Not signed in").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if board.profiles.count > 1 {
                Picker("Follow", selection: Binding(get: { board.follows[profile.id]?.leader ?? "" }, set: { board.follow(profile.id, $0.isEmpty ? nil : $0) })) {
                    Text("No one").tag("")
                    ForEach(board.profiles.filter { $0.id != profile.id }) { Text($0.displayName).tag($0.id) }
                }
                .help("A profile that follows another keeps getting its plugins")
            }
            if let w = board.waiting[profile.id], !w.isEmpty {
                Button { board.review(profile.id) } label: {
                    Label("\(w.count) plugin\(w.count == 1 ? "" : "s") waiting for your OK…", systemImage: "hand.raised.fill").frame(maxWidth: .infinity)
                }
                .tint(.orange)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(plugins) { PluginCard(board: board, item: .init(profile: profile.id, plugin: $0.id), plugin: $0) }
                    if plugins.isEmpty { Text("No plugins").foregroundStyle(.secondary).padding(.top, 24) }
                }
                .padding(2)
            }
            Text(offer?.text ?? "Drop plugins here")
                .font(.callout.weight(offer?.ok == true ? .semibold : .regular))
                .foregroundStyle(offer?.ok == true ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(offer?.ok == true ? Color.accentColor : .secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(over && offer?.ok == true ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(offer?.ok == true ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onDrop(of: [.text], delegate: PluginDrop(board: board, over: $over, allowed: { offer?.ok == true }) { board.drop(board.dragging, on: [profile.id]) })
    }
}

private struct PluginCard: View {
    let board: PluginBoard
    let item: PluginBoard.Item
    let plugin: InstalledPlugin

    private var selected: Bool { board.selection.contains(item) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PluginIcon(name: plugin.name).saturation(plugin.enabled ? 1 : 0).opacity(plugin.enabled ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name).fontWeight(.semibold).lineLimit(2)
                Text([plugin.marketplace, plugin.version, plugin.enabled ? "" : "off"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text(plugin.contents.summary).font(.caption).foregroundStyle(.secondary)
                if board.outdated(item) { Text("Newer in another profile").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor) }
                if plugin.fromAccount { Label("Stays with this account", systemImage: "lock.fill").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(plugin.name)")
        }
        .padding(9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
        .opacity(board.dragging.contains(item) ? 0.4 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !plugin.fromAccount { if selected { board.selection.remove(item) } else { board.selection.insert(item) } } }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onDrag {
            board.beginDrag(item)
            return NSItemProvider(object: plugin.name as NSString)
        } preview: {
            HStack { PluginIcon(name: plugin.name); Text(selected && board.selection.count > 1 ? "\(board.selection.count) plugins" : plugin.name).fontWeight(.semibold) }
                .padding(9).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        }
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        if plugin.fromAccount { Text("Comes from the claude.ai account, so it stays here") }
        else {
            ForEach(board.profiles.filter { $0.id != item.profile }) { p in
                let m = board.move(item, to: p.id)
                Button(m == .update ? "Update in \(p.displayName)…" : m == .same ? "Already in \(p.displayName)" : "Copy to \(p.displayName)") { board.drop([item], on: [p.id]) }
                    .disabled(m == .same)
            }
            Divider()
            Button(plugin.enabled ? "Turn Off" : "Turn On") { board.setEnabled(item, !plugin.enabled) }
            Button("Remove", role: .destructive) { board.remove([item]) }
        }
    }
}

struct PluginIcon: View {
    let name: String
    private static let colors: [Color] = [.purple, .blue, .orange, .green, .pink, .brown, .teal, .indigo]
    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Self.colors[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % Self.colors.count].gradient)
            .frame(width: 34, height: 34)
            .overlay(Text(name.prefix(1).uppercased()).font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }
}

private struct DropArea: View {
    let board: PluginBoard
    let text: String
    let icon: String
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Label(text, systemImage: icon)
            .foregroundStyle(over ? AnyShapeStyle(.white) : board.dragging.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(over ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.secondary.opacity(board.dragging.isEmpty ? 0.4 : 1), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .contentShape(Rectangle())
            .onDrop(of: [.text], delegate: PluginDrop(board: board, over: $over, allowed: { true }, perform: action))
    }
}

/// Accepts only plugins dragged inside this window (anything else is text from another app).
private struct PluginDrop: DropDelegate {
    let board: PluginBoard
    @Binding var over: Bool
    let allowed: () -> Bool
    let perform: () -> Void
    func validateDrop(info: DropInfo) -> Bool { !board.dragging.isEmpty }
    func dropEntered(info: DropInfo) { over = true }
    func dropExited(info: DropInfo) { over = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: allowed() ? .copy : .forbidden) }
    func performDrop(info: DropInfo) -> Bool {
        over = false
        guard !board.dragging.isEmpty, allowed() else { return false }
        perform()
        board.dragging = []
        return true
    }
}

struct PluginTable: View {
    let board: PluginBoard
    let show: (InstalledPlugin) -> Bool

    private var rows: [InstalledPlugin] {
        var seen: Set<String> = []
        return board.profiles.flatMap { board.plugins[$0.id] ?? [] }.filter { seen.insert($0.id).inserted && show($0) }
            .sorted { ($0.fromAccount ? 1 : 0, $0.name.lowercased()) < ($1.fromAccount ? 1 : 0, $1.name.lowercased()) }
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 10) {
                GridRow {
                    Text("Plugin")
                    ForEach(board.profiles) { Text($0.displayName) }
                }
                .font(.headline)
                ForEach(rows) { p in
                    Divider()
                    GridRow {
                        HStack { PluginIcon(name: p.name); VStack(alignment: .leading) { Text(p.name).fontWeight(.medium); Text(p.marketplace).font(.caption).foregroundStyle(.secondary) } }
                        ForEach(board.profiles) { cell(p, $0) }
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func cell(_ p: InstalledPlugin, _ pr: ClaudeProfile) -> some View {
        let here = board.plugins[pr.id]?.first { $0.id == p.id }
        if let here, !board.outdated(.init(profile: pr.id, plugin: p.id)) {
            Label("\(here.version)\(here.enabled ? "" : " (off)")", systemImage: "checkmark").foregroundStyle(here.enabled ? .primary : .secondary)
        } else if let from = board.newest(p.id), board.move(from, to: pr.id).changes {
            Button(here.map { "Update from \($0.version)…" } ?? "Copy") { board.drop([from], on: [pr.id]) }
        } else { Text("–").foregroundStyle(.secondary).help("It can't be copied here") }
    }
}

/// What a change brings, before it is made.
struct AskSheet: View {
    @Bindable var model: AppModel
    let ask: PluginBoard.Ask
    @Environment(\.dismiss) private var dismiss

    private var all: [InstalledPlugin] { var s: Set<String> = []; return ask.jobs.map(\.plugin).filter { s.insert($0.id).inserted } }
    private func names(_ test: (InstalledPlugin) -> Bool) -> String { all.filter(test).map(\.name).joined(separator: ", ") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ask.title).font(.title3.weight(.semibold))
            if let first = ask.jobs.first {
                HStack(spacing: 10) {
                    who(first.from)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    ForEach(Array(Set(ask.jobs.map(\.to))).sorted(), id: \.self) { who($0) }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 9) {
                    let updates = ask.jobs.filter(\.update)
                    row("Comes across", .green, all.map { "\($0.name): \($0.contents.summary)" }.joined(separator: "\n"))
                    if !updates.isEmpty { row("Updates", .blue, "\(Set(updates.map(\.plugin.name)).sorted().joined(separator: ", ")) to the newest version. This can't be undone.") }
                    let code = names(\.contents.runsCode)
                    if !code.isEmpty { row("Runs code", .orange, "\(code) can run programs on this Mac by itself.") }
                    let setup = names(\.contents.needsSetup)
                    if !setup.isEmpty { row("Set up again", .orange, "\(setup) may ask for a sign-in or settings, so each profile keeps its own access.") }
                    let deps = names { $0.contents.dependencies > 0 }
                    if !deps.isEmpty { row("Brings others", .orange, "\(deps) installs other plugins it needs.") }
                    row("Stays put", .secondary, "Sign-ins, options and the plugin's saved data.")
                }
            }
            if let n = ask.note { Text(n).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(ask.action) { dismiss(); ask.confirm() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func who(_ id: String) -> some View {
        HStack(spacing: 6) {
            if let p = model.plugins.profile(id) { ProfileBadge(profile: p, account: model.accounts[id], photo: model.photos[id], size: 26) }
            Text(model.plugins.name(id)).fontWeight(.medium)
        }
    }
    private func row(_ title: String, _ color: Color, _ text: String) -> some View {
        GridRow { Text(title).fontWeight(.semibold).foregroundStyle(color).gridColumnAlignment(.leading); Text(text).fixedSize(horizontal: false, vertical: true) }
    }
}
