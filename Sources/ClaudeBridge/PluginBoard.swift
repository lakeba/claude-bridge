import AppKit
import SwiftUI
import BridgeCore

/// The state behind the Plugins window: what each profile has, the changes being made, and the
/// follow rules. Claude's own commands make every change (see PluginChanger), one at a time.
@MainActor
@Observable
final class PluginBoard {
    struct Item: Hashable { var profile: String; var plugin: String }
    struct Job: Hashable { var from: String; var to: String; var plugin: InstalledPlugin; var update: Bool }
    /// A change waiting for the person's yes.
    struct Ask: Identifiable {
        let id = UUID()
        var title: String, action: String
        var jobs: [Job]
        var note: String?
        var confirm: () -> Void
    }
    struct Message { var text: String; var failed = false; var undo: (() -> Void)? }

    @ObservationIgnored weak var model: AppModel?
    var plugins: [String: [InstalledPlugin]] = [:]
    @ObservationIgnored var marketplaces: [String: [String: MarketplaceSource?]] = [:]
    var follows: [String: PluginFollow]
    /// Plugins a follower would get, held back until the person has looked at them.
    var waiting: [String: [String]] = [:]
    var loaded = false
    var working: String?
    var ask: Ask?
    var message: Message?
    var selection: Set<Item> = []
    var dragging: [Item] = []
    @ObservationIgnored private(set) var queue: Task<Void, Never>?
    @ObservationIgnored private let followsURL: URL
    /// Profiles given by a test instead of the app's.
    @ObservationIgnored private let fixedProfiles: [ClaudeProfile]?
    @ObservationIgnored private var cli: String?
    /// Follow steps already tried, so one that can't succeed isn't repeated every minute.
    @ObservationIgnored private var tried: [String: Date] = [:]
    @ObservationIgnored private var lastFollow = Date.distantPast
    @ObservationIgnored private var announced: Set<String> = []

    init(followsURL: URL = PluginFollowStore.fileURL, profiles: [ClaudeProfile]? = nil) {
        self.followsURL = followsURL
        fixedProfiles = profiles
        follows = PluginFollowStore.load(followsURL)
    }

    var profiles: [ClaudeProfile] { (fixedProfiles ?? model?.profiles ?? []).filter { $0.code != nil } }
    func profile(_ id: String) -> ClaudeProfile? { profiles.first { $0.id == id } }
    func name(_ id: String) -> String { profile(id)?.displayName ?? id }
    func plugin(_ i: Item) -> InstalledPlugin? { plugins[i.profile]?.first { $0.id == i.plugin } }

    func move(_ i: Item, to target: String) -> PluginMove {
        guard i.profile != target else { return .blocked("Copying from here") }
        guard let p = plugin(i) else { return .same }
        return PluginReader.move(p, to: plugins[target] ?? [], marketplaces: marketplaces[target] ?? [:])
    }

    /// The newest copy of a plugin among the profiles that can share it.
    func newest(_ id: String) -> Item? {
        let have = profiles.compactMap { p in plugin(Item(profile: p.id, plugin: id)).map { (p.id, $0) } }.filter { $0.1.source != nil }
        return have.reduce(nil as (String, InstalledPlugin)?) { best, x in
            guard let best else { return x }
            return PluginReader.isNewer(x.1, than: best.1) ? x : best
        }.map { Item(profile: $0.0, plugin: id) }
    }
    func outdated(_ i: Item) -> Bool {
        guard let mine = plugin(i), let best = newest(i.plugin), best.profile != i.profile, let p = plugin(best) else { return false }
        return PluginReader.isNewer(p, than: mine)
    }

    // MARK: Reading

    func reload() async {
        let list = profiles
        show(await Task.detached { Self.read(list) }.value)
    }

    /// Reads at once, for `--snapshot`.
    func previewLoad() { show(Self.read(profiles)) }

    private typealias Read = (String, [InstalledPlugin], [String: MarketplaceSource?])

    private nonisolated static func read(_ list: [ClaudeProfile]) -> [Read] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return list.compactMap { p in
            guard let dir = p.code?.configDir else { return nil }
            return (p.id, PluginReader.plugins(configDir: dir, accountFile: p.isDefault ? "\(home)/.claude.json" : "\(dir)/.claude.json"),
                    PluginReader.marketplaces(configDir: dir))
        }
    }

    private func show(_ read: [Read]) {
        let new = Dictionary(uniqueKeysWithValues: read.map { ($0.0, $0.1) })
        marketplaces = Dictionary(uniqueKeysWithValues: read.map { ($0.0, $0.2) })
        if new != plugins { plugins = new }
        loaded = true
        selection = selection.filter { plugin($0) != nil }
    }

    // MARK: Dragging

    func beginDrag(_ i: Item) {
        dragging = selection.contains(i) ? Array(selection) : [i]
        // A drag that ends outside the window tells nobody; the mouse button does.
        Task {
            while NSEvent.pressedMouseButtons & 1 == 1 { try? await Task.sleep(for: .milliseconds(120)) }
            try? await Task.sleep(for: .milliseconds(250))
            dragging = []
        }
    }

    // MARK: Changes

    /// What dropping these here would change. Changes nothing.
    func jobs(_ items: [Item], on targets: [String]) -> [Job] {
        var jobs: [Job] = []
        for t in targets { for i in items {
            let m = move(i, to: t)
            if m.changes, let p = plugin(i), !jobs.contains(where: { $0.to == t && $0.plugin.id == p.id }) {
                jobs.append(Job(from: i.profile, to: t, plugin: p, update: m == .update))
            }
        } }
        return jobs
    }

    /// The question before these changes, if they need one.
    func question(_ jobs: [Job]) -> Ask? {
        guard jobs.contains(where: { $0.update || $0.plugin.contents.asksFirst }) else { return nil }
        let one = Set(jobs.map(\.plugin.id)).count == 1 ? jobs[0].plugin.name : "\(Set(jobs.map(\.plugin.id)).count) plugins"
        let verb = jobs.allSatisfy(\.update) ? "Update" : "Copy"
        return Ask(title: "\(verb) \(one)?", action: verb, jobs: jobs) { [weak self] in self?.start(jobs, approved: true) }
    }

    func drop(_ items: [Item], on targets: [String]) {
        let jobs = jobs(items, on: targets)
        guard !jobs.isEmpty else {
            let reasons = items.flatMap { i in targets.filter { $0 != i.profile }.map { move(i, to: $0) } }
            if case .blocked(let why)? = reasons.first(where: { if case .blocked = $0 { return true }; return false }) { message = Message(text: "\(why).", failed: true) }
            else { message = Message(text: "Already there, in the same or a newer version.") }
            return
        }
        if let q = question(jobs) { ask = q } else { start(jobs, approved: false) }
    }

    private func start(_ jobs: [Job], approved: Bool) {
        selection = []
        enqueue { board, changer in
            var receipts: [(String, PluginChanger.Receipt)] = [], errors: [String] = [], off: [String] = []
            for j in jobs {
                guard let to = board.profile(j.to), let code = to.code else { continue }
                board.working = "\(j.update ? "Updating" : "Copying") \(j.plugin.name) \(j.update ? "in" : "to") \(to.displayName)…"
                // Only what the sheet showed as running code is agreed to.
                let agreed = approved && j.plugin.contents.runsCode
                do {
                    if j.update {
                        if try await Self.off({ try changer.update(j.plugin.id, in: code, isDefault: to.isDefault, approvedCode: agreed) }) == .turnedOff { off.append(j.plugin.name) }
                    } else {
                        let r = try await Self.off { try changer.copy(j.plugin, to: code, isDefault: to.isDefault, approvedCode: agreed) }
                        receipts.append((j.to, r))
                        if r.outcome == .turnedOff { off.append(j.plugin.name) }
                    }
                    board.edit(j.to) { $0.skipped.remove(j.plugin.id); if approved && j.plugin.contents.asksFirst { $0.approved.insert(j.plugin.id) } }
                } catch { errors.append("\(j.plugin.name), \(to.displayName): \(error)") }
            }
            await board.reload()
            let done = jobs.count - errors.count
            var text = jobs.count == 1 && done == 1
                ? "\(jobs[0].plugin.name) \(jobs[0].update ? "updated in" : "copied to") \(board.name(jobs[0].to))."
                : "\(done) of \(jobs.count) changes made."
            if !off.isEmpty { text += " \(off.joined(separator: ", ")): its current version runs code on this Mac, so it's turned off until you turn it on." }
            if !errors.isEmpty { text = (done > 0 ? text + " " : "") + errors.joined(separator: " ") }
            let undo = receipts
            board.message = Message(text: text, failed: !errors.isEmpty, undo: undo.isEmpty ? nil : { [weak board] in board?.undo(undo) })
            board.followSoon()
        }
    }

    private func undo(_ receipts: [(String, PluginChanger.Receipt)]) {
        enqueue { board, changer in
            var errors: [String] = []
            for (id, r) in receipts.reversed() {
                guard let p = board.profile(id), let code = p.code else { continue }
                board.working = "Undoing in \(p.displayName)…"
                do { try await Self.off { try changer.undo(r, in: code, isDefault: p.isDefault) } } catch { errors.append("\(error)") }
                board.edit(id) { $0.managed.remove(r.pluginID); $0.skipped.insert(r.pluginID) }
            }
            await board.reload()
            board.message = Message(text: errors.isEmpty ? "Undone." : errors.joined(separator: " "), failed: !errors.isEmpty)
        }
    }

    func remove(_ items: [Item]) {
        let going = items.compactMap { i in plugin(i).map { (i.profile, $0) } }.filter { !$0.1.fromAccount }
        guard !going.isEmpty else { message = Message(text: "It comes from the claude.ai account, so it can't be removed here.", failed: true); return }
        // Without a marketplace to fetch it from again, there is no undo.
        if going.contains(where: { $0.1.source == nil }) {
            ask = Ask(title: "Remove \(going.count == 1 ? going[0].1.name : "\(going.count) plugins")?", action: "Remove", jobs: [],
                      note: "Claude Bridge couldn't put \(going.count == 1 ? "it" : "all of them") back: the marketplace can't be added from here.") { [weak self] in self?.startRemoving(going) }
        } else { startRemoving(going) }
    }

    private func startRemoving(_ going: [(String, InstalledPlugin)]) {
        selection = []
        enqueue { board, changer in
            var gone: [(String, InstalledPlugin)] = [], errors: [String] = []
            for (id, plugin) in going {
                guard let p = board.profile(id), let code = p.code else { continue }
                board.working = "Removing \(plugin.name) from \(p.displayName)…"
                do {
                    try await Self.off { try changer.remove(plugin.id, from: code, isDefault: p.isDefault) }
                    gone.append((id, plugin))
                    board.edit(id) { $0.managed.remove(plugin.id); $0.skipped.insert(plugin.id) }
                } catch { errors.append("\(plugin.name): \(error)") }
            }
            await board.reload()
            let text = errors.isEmpty ? (gone.count == 1 ? "\(gone[0].1.name) removed from \(board.name(gone[0].0))." : "\(gone.count) plugins removed.") : errors.joined(separator: " ")
            let back = gone.filter { $0.1.source != nil }
            board.message = Message(text: text, failed: !errors.isEmpty, undo: back.isEmpty ? nil : { [weak board] in board?.restore(back) })
            board.followSoon()
        }
    }

    private func restore(_ back: [(String, InstalledPlugin)]) {
        enqueue { board, changer in
            var errors: [String] = []
            for (id, plugin) in back {
                guard let p = board.profile(id), let code = p.code else { continue }
                board.working = "Putting \(plugin.name) back in \(p.displayName)…"
                do {
                    try await Self.off {
                        // Only as much trust as it had: if it didn't run code before, it may not now.
                        _ = try changer.copy(plugin, to: code, isDefault: p.isDefault, approvedCode: plugin.contents.runsCode)
                        if !plugin.enabled { try changer.setEnabled(plugin.id, false, in: code, isDefault: p.isDefault) }
                    }
                    board.edit(id) { $0.skipped.remove(plugin.id) }
                } catch { errors.append("\(plugin.name): \(error)") }
            }
            await board.reload()
            board.message = Message(text: errors.isEmpty ? "Undone." : errors.joined(separator: " "), failed: !errors.isEmpty)
        }
    }

    func setEnabled(_ i: Item, _ on: Bool) {
        enqueue { board, changer in
            guard let p = board.profile(i.profile), let code = p.code, let plugin = board.plugin(i) else { return }
            board.working = "Turning \(plugin.name) \(on ? "on" : "off") in \(p.displayName)…"
            do {
                try await Self.off { try changer.setEnabled(i.plugin, on, in: code, isDefault: p.isDefault) }
                if on { board.edit(i.profile) { $0.approved.insert(i.plugin) } }
                board.message = Message(text: "\(plugin.name) turned \(on ? "on" : "off") in \(p.displayName).", undo: { [weak board] in board?.setEnabled(i, !on) })
            } catch { board.message = Message(text: "\(error)", failed: true) }
            await board.reload()
            board.followSoon()
        }
    }

    // MARK: Following

    private func edit(_ follower: String, _ change: (inout PluginFollow) -> Void) {
        guard var f = follows[follower] else { return }
        let before = f
        change(&f)
        if f != before { follows[follower] = f; saveFollows() }
    }
    private func saveFollows() {
        do { try PluginFollowStore.save(follows, to: followsURL) } catch { message = Message(text: "The follow settings couldn't be saved: \(error.localizedDescription)", failed: true) }
    }

    private func plan(_ follower: String, _ f: PluginFollow) -> [PluginFollow.Step] {
        f.plan(leader: plugins[f.leader] ?? [], follower: plugins[follower] ?? [], marketplaces: marketplaces[follower] ?? [:])
    }

    /// Sets or clears who a profile follows, showing first what that brings.
    func follow(_ follower: String, _ leader: String?) {
        guard let leader else {
            follows[follower] = nil; waiting[follower] = nil; saveFollows()
            message = Message(text: "\(name(follower)) no longer follows anyone. Its plugins stay as they are.")
            return
        }
        guard PluginFollowStore.allowed(follower, follows: leader, in: follows) else {
            message = Message(text: "\(name(leader)) already follows \(name(follower)).", failed: true); return
        }
        let rule = PluginFollow(leader: leader)
        var jobs: [Job] = []
        for s in plan(follower, rule) {
            let id: String
            switch s { case .copy(let x), .update(let x), .ask(let x): id = x; default: continue }
            if let p = plugin(Item(profile: leader, plugin: id)) {
                jobs.append(Job(from: leader, to: follower, plugin: p, update: plugins[follower]?.contains { $0.id == id } ?? false))
            }
        }
        let go = { [weak self] in
            guard let self else { return }
            var f = rule
            f.approved = Set(jobs.map(\.plugin).filter(\.contents.asksFirst).map(\.id))
            follows[follower] = f
            saveFollows()
            tried = [:]
            message = Message(text: "\(name(follower)) now follows \(name(leader)).")
            followSoon()
        }
        ask = Ask(title: "\(name(follower)) follows \(name(leader))?", action: "Follow", jobs: jobs,
                  note: "From now on \(name(follower)) gets what \(name(leader)) gets: new plugins, updates, and turning on or off. New plugins that run code wait for your OK. \(name(follower))'s own plugins stay.", confirm: go)
    }

    /// Looks at the plugins waiting for an OK.
    func review(_ follower: String) {
        guard let f = follows[follower], let ids = waiting[follower] else { return }
        let jobs = ids.compactMap { id in plugin(Item(profile: f.leader, plugin: id)).map { p in
            Job(from: f.leader, to: follower, plugin: p, update: plugins[follower]?.contains { $0.id == id } ?? false) } }
        ask = Ask(title: "Let \(name(follower)) have \(jobs.count == 1 ? jobs[0].plugin.name : "\(jobs.count) plugins")?", action: "Allow", jobs: jobs) { [weak self] in
            self?.edit(follower) { $0.approved.formUnion(ids) }
            self?.waiting[follower] = nil
            self?.followSoon()
        }
    }

    func followSoon() { lastFollow = .distantPast; followTick() }

    /// Called every few seconds; does its work at most once a minute.
    func followTick() {
        guard !follows.isEmpty, queue == nil, Date().timeIntervalSince(lastFollow) > 60 else { return }
        lastFollow = Date()
        enqueue(quiet: true) { board, changer in
            await board.reload()
            for follower in board.follows.keys.sorted() { await board.bringInLine(follower, changer) }
            await board.reload()
        }
    }

    private func bringInLine(_ follower: String, _ changer: PluginChanger) async {
        guard let f = follows[follower], let p = profile(follower), let code = p.code, let leader = profile(f.leader), leader.code != nil else { return }
        // A leader whose files can't be read right now looks like one that lost every plugin.
        guard !(plugins[f.leader] ?? []).isEmpty || FileManager.default.fileExists(atPath: "\(leader.code!.configDir)/plugins/installed_plugins.json") else { return }
        var held: [String] = [], done: [String] = []
        for step in plan(follower, f) {
            // The rule may have changed while an earlier step was running.
            guard follows[follower]?.leader == f.leader else { return }
            if case .ask(let id) = step { held.append(id); continue }
            if case .skip(let id) = step { edit(follower) { $0.managed.remove(id); $0.skipped.insert(id) }; continue }
            let key = "\(follower) \(step) \(plugins[f.leader]?.map { "\($0.id) \($0.version)" }.joined() ?? "")"
            if let t = tried[key], Date().timeIntervalSince(t) < 3600 { continue }
            tried[key] = Date()
            func from(_ id: String) -> InstalledPlugin? { plugin(Item(profile: f.leader, plugin: id)) }
            working = "Bringing \(p.displayName) in line with \(leader.displayName)…"
            do {
                switch step {
                case .copy(let id):
                    guard let x = from(id) else { continue }
                    let ok = f.approved.contains(id) && x.contents.runsCode
                    let r = try await Self.off { () -> PluginChanger.Receipt in
                        let r = try changer.copy(x, to: code, isDefault: p.isDefault, approvedCode: ok)
                        if !x.enabled && r.outcome == .done { try changer.setEnabled(id, false, in: code, isDefault: p.isDefault) }
                        return r
                    }
                    edit(follower) { $0.managed.insert(id) }
                    done.append(x.name)
                    if r.outcome == .turnedOff { held.append(id) }
                case .update(let id):
                    let ok = f.approved.contains(id) && from(id)?.contents.runsCode == true
                    if try await Self.off({ try changer.update(id, in: code, isDefault: p.isDefault, approvedCode: ok) }) == .turnedOff { held.append(id) }
                    done.append(from(id)?.name ?? id)
                case .remove(let id):
                    try await Self.off { try changer.remove(id, from: code, isDefault: p.isDefault) }
                    edit(follower) { $0.managed.remove(id); $0.approved.remove(id) }
                    done.append(String(id.prefix { $0 != "@" }))
                case .enable(let id): try await Self.off { try changer.setEnabled(id, true, in: code, isDefault: p.isDefault) }
                case .disable(let id): try await Self.off { try changer.setEnabled(id, false, in: code, isDefault: p.isDefault) }
                case .ask, .skip: break
                }
            } catch { message = Message(text: "\(p.displayName) couldn't follow \(leader.displayName): \(error)", failed: true) }
        }
        waiting[follower] = held.isEmpty ? nil : held
        let fresh = held.filter { announced.insert("\(follower) \($0)").inserted }
        if !fresh.isEmpty { model?.notify(title: "\(p.displayName) has plugins waiting", body: "They run code or need a sign-in. Open Plugins in Claude Bridge to look at them.") }
        if !done.isEmpty { message = Message(text: "\(p.displayName) is in line with \(leader.displayName): \(done.joined(separator: ", ")).") }
    }

    // MARK: Running

    private func enqueue(quiet: Bool = false, _ work: @escaping @MainActor (PluginBoard, PluginChanger) async -> Void) {
        let before = queue
        if !quiet { message = nil }
        let task = Task { [weak self] in
            await before?.value
            guard let self else { return }
            if cli == nil { cli = await Task.detached { ProfileManager.claudeCLI() }.value }
            if let cli { await work(self, PluginChanger(cli: cli)) }
            else if !quiet { message = Message(text: "Claude Code isn't installed. Claude Bridge uses it to change plugins.", failed: true) }
            working = nil
        }
        queue = task
        Task { [weak self] in
            await task.value
            if self?.queue == task { self?.queue = nil }
        }
    }

    private nonisolated static func off<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: work).value
    }
}
