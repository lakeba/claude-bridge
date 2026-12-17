import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import BridgeCore

enum UsageFormat {
    static func dollars(_ d: Double) -> String {
        d >= 100 ? String(format: "$%.0f", d) : String(format: "$%.2f", d)
    }
    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.1fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.1fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.0fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }
}

// MARK: - Model

extension AppModel {
    /// Profiles that run Claude Code (only those have usage on disk).
    var usageProfiles: [ClaudeProfile] { profiles.filter { $0.code != nil } }

    func refreshUsage() {
        guard !usageLoading else { return }
        usageLoading = true
        lastUsageScan = Date()
        let dirs = usageProfiles.compactMap { p in p.code.map { (p.id, $0.configDir) } }
        let scanner = usageScanner
        Task {
            let byDir = await Task.detached { scanner.scan(configDirs: dirs.map(\.1)) }.value
            var out: [String: [UsageRecord]] = [:]
            for (id, dir) in dirs { out[id] = byDir[dir] ?? [] }
            usage = out
            usageLoading = false
            usageUpdatedAt = Date()
            checkBudgets()
        }
    }

    func records(of p: ClaudeProfile, in period: UsagePeriod) -> [UsageRecord] {
        let start = period.start()
        return (usage[p.id] ?? []).filter { $0.time >= start }
    }

    func cost(of p: ClaudeProfile, in period: UsagePeriod) -> Double? {
        guard usage[p.id] != nil else { return nil }
        return UsageTotals.of(records(of: p, in: period)).cost
    }

    func weekCost(of p: ClaudeProfile) -> Double {
        let start = UsageReport.weekStart()
        return UsageTotals.of((usage[p.id] ?? []).filter { $0.time >= start }).cost
    }

    // Weekly budgets, in estimated dollars, per profile.
    var budgets: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: "usageBudgets") as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "usageBudgets") }
    }

    func setBudget(_ value: Double?, for p: ClaudeProfile) {
        var b = budgets
        b[p.id] = (value ?? 0) > 0 ? value : nil
        budgets = b
        checkBudgets()
    }

    /// Notifies once per week and level (80%, 100%) for each profile with a budget.
    func checkBudgets() {
        let week = ISO8601DateFormatter().string(from: UsageReport.weekStart())
        var sent = (UserDefaults.standard.dictionary(forKey: "usageBudgetAlerts") as? [String: String]) ?? [:]
        for p in usageProfiles {
            guard let budget = budgets[p.id], budget > 0 else { continue }
            let spent = weekCost(of: p)
            let level = spent >= budget ? "100" : spent >= budget * 0.8 ? "80" : nil
            guard let level, sent[p.id] != "\(week)|\(level)", sent[p.id] != "\(week)|100" else { continue }
            sent[p.id] = "\(week)|\(level)"
            notify(title: level == "100" ? "\(p.displayName) is over its weekly budget" : "\(p.displayName) has used 80% of its weekly budget",
                   body: "\(UsageFormat.dollars(spent)) of \(UsageFormat.dollars(budget)) this week (estimated, Claude Code).")
        }
        UserDefaults.standard.set(sent, forKey: "usageBudgetAlerts")
    }

    func exportUsageCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Claude usage \(Date().formatted(.iso8601.year().month())).csv"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let csv = UsageReport.csv(usageProfiles.map { (name: $0.displayName, records: records(of: $0, in: .month)) })
        do { try csv.write(to: url, atomically: true, encoding: .utf8) } catch { lastError = "\(error.localizedDescription)" }
    }
}

// MARK: - View

struct UsageView: View {
    @Bindable var model: AppModel
    @AppStorage("usagePeriod") private var periodRaw = UsagePeriod.week.rawValue
    private var period: UsagePeriod { UsagePeriod(rawValue: periodRaw) ?? .week }

    struct Point: Identifiable { var id: String { "\(account)\(day.timeIntervalSince1970)" }; var day: Date; var account: String; var cost: Double }

    private var points: [Point] {
        let days = period == .month ? 30 : 7
        return model.usageProfiles.flatMap { p in
            UsageReport.daily(model.records(of: p, in: .month), days: days).map { Point(day: $0.0, account: p.displayName, cost: $0.1) }
        }
    }

    private var total: UsageTotals {
        UsageTotals.of(model.usageProfiles.flatMap { model.records(of: $0, in: period) })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.usage.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Reading Claude Code's history… the first time can take a minute.").foregroundStyle(.secondary).font(.callout)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        chart
                        ForEach(model.usageProfiles) { p in AccountUsageCard(model: model, profile: p, period: period) }
                        footnote
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 600, idealWidth: 640, minHeight: 560, idealHeight: 720)
        .onAppear { if Date().timeIntervalSince(model.lastUsageScan) > 60 { model.refreshUsage() } }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(UsageFormat.dollars(total.cost)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                Text("\(UsageFormat.tokens(total.tokens)) tokens · \(total.requests) replies · estimated at API prices")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $periodRaw) {
                ForEach(UsagePeriod.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            Menu {
                Button("Refresh") { model.refreshUsage() }
                Button("Export Last 30 Days as CSV…") { model.exportUsageCSV() }
            } label: { Image(systemName: model.usageLoading ? "arrow.triangle.2.circlepath" : "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(16)
    }

    private var chart: some View {
        Chart(points) { pt in
            BarMark(x: .value("Day", pt.day, unit: .day), y: .value("Cost", pt.cost))
                .foregroundStyle(by: .value("Account", pt.account))
        }
        .chartForegroundStyleScale(domain: model.usageProfiles.map(\.displayName),
                                   range: model.usageProfiles.map { ProfileColor.color(for: $0) })
        .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(UsageFormat.dollars(d)) } } } }
        .chartXAxis { AxisMarks(values: .stride(by: .day, count: period == .month ? 5 : 1)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
        .frame(height: 170)
    }

    private var footnote: some View {
        Text("Counts Claude Code only, read from each account's history on this Mac; Claude for Mac chats aren't stored locally. Costs are what the same tokens would cost on the Claude API. On a Pro or Max plan you pay the plan price, not this: read it as the value you got. \(model.usageUpdatedAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))." } ?? "")")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct AccountUsageCard: View {
    @Bindable var model: AppModel
    let profile: ClaudeProfile
    let period: UsagePeriod
    @State private var budgetText = ""
    @State private var showAllProjects = false

    var body: some View {
        let rs = model.records(of: profile, in: period)
        let t = UsageTotals.of(rs)
        let projects = UsageReport.grouped(rs) { $0.project }
        let models = UsageReport.grouped(rs) { $0.model }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProfileBadge(profile: profile, account: model.accounts[profile.id], photo: model.photos[profile.id], size: 22)
                Text(profile.displayName).font(.headline)
                Spacer()
                Text(UsageFormat.dollars(t.cost)).font(.headline).monospacedDigit()
            }
            HStack(spacing: 14) {
                stat("Input", t.input); stat("Output", t.output); stat("Cache write", t.cacheWrite); stat("Cache read", t.cacheRead)
                Spacer()
            }
            budget
            if let b = model.budgets[profile.id], model.weekCost(of: profile) >= b * 0.8, model.usageProfiles.count > 1 {
                HStack {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(.orange)
                    Text(model.weekCost(of: profile) >= b ? "Over this week's budget. Move a busy session to another account?" : "Near this week's budget. Move a busy session to another account?")
                        .font(.callout)
                    Spacer()
                    moveButton
                }
                .padding(8)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            } else if model.usageProfiles.count > 1 {
                HStack { Spacer(); moveButton.controlSize(.small) }
            }
            if !projects.isEmpty {
                Divider()
                Text("Projects").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array(projects.prefix(showAllProjects ? 50 : 5)), id: \.0) { name, pt in
                    row(name, pt, of: t.cost)
                }
                if projects.count > 5 {
                    Button(showAllProjects ? "Show fewer" : "Show all \(projects.count)") { showAllProjects.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
                Text("Models").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(models, id: \.0) { name, mt in row(name, mt, of: t.cost) }
            } else {
                Text("No Claude Code use in this period.").font(.callout).foregroundStyle(.secondary)
            }
            if t.unpriced > 0 {
                Text("\(t.unpriced) replies used a model without a known price and aren't in the cost.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { budgetText = model.budgets[profile.id].map { String(format: "%.0f", $0) } ?? "" }
    }

    private var budget: some View {
        let week = model.weekCost(of: profile)
        let b = model.budgets[profile.id]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Weekly budget").font(.callout)
                TextField("none", text: $budgetText)
                    .textFieldStyle(.roundedBorder).frame(width: 70).multilineTextAlignment(.trailing)
                    .onSubmit { model.setBudget(Double(budgetText.replacingOccurrences(of: "$", with: "")), for: profile) }
                Text("$").foregroundStyle(.secondary)
                Spacer()
                Text("This week \(UsageFormat.dollars(week))\(b.map { " of \(UsageFormat.dollars($0))" } ?? "")")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            if let b, b > 0 {
                ProgressView(value: min(week / b, 1))
                    .tint(week >= b ? .red : week >= b * 0.8 ? .orange : ProfileColor.color(for: profile))
            }
        }
        .help("Estimated dollars a week, Monday to Sunday. You get a notification at 80% and at 100%.")
    }

    @Environment(\.openWindow) private var openWindow

    private var moveButton: some View {
        Button("Move a Session…") {
            model.moveRequest = MoveRequest(from: profile.id, session: nil)
            openWindow(id: "move-session"); activateApp()
        }
    }

    private func stat(_ label: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(UsageFormat.tokens(n)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func row(_ name: String, _ t: UsageTotals, of total: Double) -> some View {
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(UsageFormat.tokens(t.tokens)).foregroundStyle(.secondary).monospacedDigit().frame(width: 60, alignment: .trailing)
            Text(UsageFormat.dollars(t.cost)).monospacedDigit().frame(width: 70, alignment: .trailing)
        }
        .font(.callout)
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 3).fill(ProfileColor.color(for: profile).opacity(0.12))
                    .frame(width: total > 0 ? g.size.width * t.cost / total : 0)
            }
        }
    }
}
