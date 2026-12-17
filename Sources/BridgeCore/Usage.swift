import Foundation

/// Token use of Claude Code, read from the transcripts each account keeps on this Mac
/// (`<config dir>/projects/**/*.jsonl`). Only the usage numbers, model, time, project and session
/// are kept; message text is never stored. Claude for Mac chats are not on disk, so they aren't counted.
public struct UsageRecord: Codable, Hashable, Sendable {
    public var time: Date
    public var model: String
    public var input: Int
    public var output: Int
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    public var cacheRead: Int
    public var fast: Bool
    public var project: String
    public var session: String

    public var totalTokens: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }
    public var cost: Double? { Pricing.cost(of: self) }
}

/// Public API prices in dollars per million tokens, to estimate what the usage would cost on the API.
/// Subscription plans aren't billed this way: for them it shows the value used, not a charge.
public enum Pricing {
    public struct Rate: Sendable { public var input, output, cacheRead: Double }

    /// Longest prefix wins. From the Claude API pricing table (2026-11).
    static let rates: [(prefix: String, rate: Rate)] = [
        ("claude-fable-5-2", Rate(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", Rate(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-fable-5-1", Rate(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-mythos-5-1", Rate(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-fable-5", Rate(input: 10, output: 50, cacheRead: 1.00)),
        ("claude-mythos-5", Rate(input: 10, output: 50, cacheRead: 1.00)),
        ("claude-opus-5-5", Rate(input: 4, output: 20, cacheRead: 0.20)),
        ("claude-opus-5", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4", Rate(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-sonnet-5-5", Rate(input: 2, output: 10, cacheRead: 0.10)),
        ("claude-sonnet-5", Rate(input: 2, output: 10, cacheRead: 0.20)),
        ("claude-sonnet-4", Rate(input: 3, output: 15, cacheRead: 0.30)),
        ("claude-haiku-5-5", Rate(input: 0.10, output: 0.50, cacheRead: 0.01)),
        ("claude-haiku-4", Rate(input: 1, output: 5, cacheRead: 0.10)),
    ]

    public static func rate(for model: String) -> Rate? {
        rates.filter { model.hasPrefix($0.prefix) }.max { $0.prefix.count < $1.prefix.count }?.rate
    }

    /// Cache writes cost 1.25× input (5 minutes) or 2× (1 hour). Fast mode doubles everything.
    public static func cost(of r: UsageRecord) -> Double? {
        guard let p = rate(for: r.model) else { return nil }
        let dollars = (Double(r.input) * p.input + Double(r.output) * p.output
                       + Double(r.cacheWrite5m) * p.input * 1.25 + Double(r.cacheWrite1h) * p.input * 2
                       + Double(r.cacheRead) * p.cacheRead) / 1_000_000
        return r.fast ? dollars * 2 : dollars
    }
}

/// Reads transcripts incrementally: each file is read from where the last scan stopped,
/// and the result is cached on disk so a restart doesn't read gigabytes again.
public final class UsageScanner: @unchecked Sendable {
    struct FileState: Codable { var offset: UInt64; var records: [UsageRecord] }
    struct Store: Codable { var version = 1; var files: [String: FileState] = [:] }

    private var store = Store()
    private let cacheURL: URL?
    private let lock = NSLock()
    /// Files not touched for this long are skipped (and dropped from the cache).
    public var horizon: TimeInterval = 40 * 86_400

    public init(cacheURL: URL? = UsageScanner.defaultCacheURL) {
        self.cacheURL = cacheURL
        if let u = cacheURL, let d = try? Data(contentsOf: u), let s = try? JSONDecoder().decode(Store.self, from: d), s.version == 1 {
            store = s
        }
    }

    public static var defaultCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/ClaudeBridge/usage.json")
    }

    /// Every record (deduplicated) under each config dir, keyed by config dir.
    public func scan(configDirs: [String]) -> [String: [UsageRecord]] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: [UsageRecord]] = [:]
        var live = Set<String>()
        let cutoff = Date().addingTimeInterval(-horizon)
        for dir in configDirs {
            let root = (dir as NSString).appendingPathComponent("projects")
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                         includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
            var records: [UsageRecord] = []
            for case let url as URL in e where url.pathExtension == "jsonl" {
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let m = v?.contentModificationDate, m > cutoff else { continue }
                live.insert(url.path)
                records += update(url, size: UInt64(v?.fileSize ?? 0))
            }
            out[dir] = records
        }
        store.files = store.files.filter { live.contains($0.key) }
        save()
        return out
    }

    private func update(_ url: URL, size: UInt64) -> [UsageRecord] {
        var st = store.files[url.path] ?? FileState(offset: 0, records: [])
        if size < st.offset { st = FileState(offset: 0, records: []) }   // rewritten
        if size > st.offset, let h = try? FileHandle(forReadingFrom: url) {
            defer { try? h.close() }
            try? h.seek(toOffset: st.offset)
            if let data = try? h.readToEnd(), let lastNL = data.lastIndex(of: 0x0A) {
                let chunk = data[data.startIndex...lastNL]
                st.records += Self.parse(chunk, alreadyHave: Set(st.records.map(Self.key)))
                st.offset += UInt64(chunk.count)
            }
        }
        store.files[url.path] = st
        return st.records
    }

    private static func key(_ r: UsageRecord) -> String { "\(r.session)|\(r.time.timeIntervalSince1970)|\(r.output)|\(r.input)" }

    nonisolated(unsafe) static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    /// Parses transcript lines. Claude Code writes one line per content block of a reply, each
    /// carrying the same usage: they share message id and request id, so only the last is kept.
    static func parse(_ data: Data, alreadyHave: Set<String> = []) -> [UsageRecord] {
        let needle = Data("\"usage\"".utf8)
        var byRequest: [String: UsageRecord] = [:]
        var order: [String] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[start..<end]
            start = end < data.endIndex ? data.index(after: end) : end
            guard line.range(of: needle) != nil,
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let m = o["message"] as? [String: Any], let u = m["usage"] as? [String: Any],
                  let model = m["model"] as? String, model.hasPrefix("claude"),
                  let ts = o["timestamp"] as? String, let time = iso.date(from: ts) else { continue }
            func n(_ d: [String: Any]?, _ k: String) -> Int { (d?[k] as? NSNumber)?.intValue ?? 0 }
            let cc = u["cache_creation"] as? [String: Any]
            var w5 = n(cc, "ephemeral_5m_input_tokens"), w1 = n(cc, "ephemeral_1h_input_tokens")
            if cc == nil { w5 = n(u, "cache_creation_input_tokens") }
            let cwd = o["cwd"] as? String ?? ""
            let r = UsageRecord(time: time, model: model, input: n(u, "input_tokens"), output: n(u, "output_tokens"),
                                cacheWrite5m: w5, cacheWrite1h: w1, cacheRead: n(u, "cache_read_input_tokens"),
                                fast: (u["speed"] as? String) == "fast",
                                project: cwd.isEmpty ? "?" : (cwd as NSString).lastPathComponent,
                                session: o["sessionId"] as? String ?? "")
            let id = "\(m["id"] as? String ?? UUID().uuidString)|\(o["requestId"] as? String ?? "")"
            if byRequest[id] == nil { order.append(id) }
            byRequest[id] = r
        }
        return order.compactMap { byRequest[$0] }.filter { !alreadyHave.contains(key($0)) }
    }

    private func save() {
        guard let u = cacheURL else { return }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(store) { try? d.write(to: u, options: .atomic) }
    }
}

/// Totals over a set of records.
public struct UsageTotals: Sendable, Equatable {
    public var tokens = 0, input = 0, output = 0, cacheWrite = 0, cacheRead = 0
    public var cost = 0.0
    /// Records whose model has no known price (counted in tokens, not in cost).
    public var unpriced = 0
    public var requests = 0
    public init() {}

    public mutating func add(_ r: UsageRecord) {
        tokens += r.totalTokens; input += r.input; output += r.output
        cacheWrite += r.cacheWrite5m + r.cacheWrite1h; cacheRead += r.cacheRead
        requests += 1
        if let c = r.cost { cost += c } else { unpriced += 1 }
    }

    public static func of(_ rs: some Sequence<UsageRecord>) -> UsageTotals {
        var t = UsageTotals(); for r in rs { t.add(r) }; return t
    }
}

public enum UsagePeriod: String, CaseIterable, Sendable, Identifiable {
    case today, week, month
    public var id: String { rawValue }
    public var title: String { ["today": "Today", "week": "7 days", "month": "30 days"][rawValue]! }

    public func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: now)
        switch self {
        case .today: return day
        case .week: return calendar.date(byAdding: .day, value: -6, to: day)!
        case .month: return calendar.date(byAdding: .day, value: -29, to: day)!
        }
    }
}

public enum UsageReport {
    /// Grouped totals, largest cost first.
    public static func grouped(_ rs: [UsageRecord], by key: (UsageRecord) -> String) -> [(String, UsageTotals)] {
        Dictionary(grouping: rs, by: key).map { ($0.key, UsageTotals.of($0.value)) }
            .sorted { ($0.1.cost, $0.1.tokens) > ($1.1.cost, $1.1.tokens) }
    }

    /// Cost per calendar day, oldest first, with zero days filled in.
    public static func daily(_ rs: [UsageRecord], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [(Date, Double)] {
        let today = calendar.startOfDay(for: now)
        var sums: [Date: Double] = [:]
        for r in rs { sums[calendar.startOfDay(for: r.time), default: 0] += r.cost ?? 0 }
        return (0..<days).reversed().map { i in
            let d = calendar.date(byAdding: .day, value: -i, to: today)!
            return (d, sums[d] ?? 0)
        }
    }

    /// Start of this budget week (Monday 00:00 in the user's calendar).
    public static func weekStart(now: Date = Date()) -> Date {
        var cal = Calendar(identifier: .iso8601); cal.timeZone = .current
        return cal.dateInterval(of: .weekOfYear, for: now)!.start
    }

    /// CSV of daily totals per account, for expenses.
    public static func csv(_ byAccount: [(name: String, records: [UsageRecord])]) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var lines = ["date,account,project,model,requests,input,output,cache_write,cache_read,estimated_usd"]
        for (name, rs) in byAccount {
            let groups = Dictionary(grouping: rs) { "\(f.string(from: $0.time))|\($0.project)|\($0.model)" }
            for k in groups.keys.sorted() {
                let p = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                let t = UsageTotals.of(groups[k]!)
                func q(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
                lines.append([p[0], q(name), q(p[1]), p[2], "\(t.requests)", "\(t.input)", "\(t.output)",
                              "\(t.cacheWrite)", "\(t.cacheRead)", String(format: "%.4f", t.cost)].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
