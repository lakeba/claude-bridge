//! What Claude Code used, from the transcripts each account keeps (Mac: Usage.swift). Only
//! numbers, model, time and project are read into memory, never message text.
use chrono::{DateTime, Datelike, Days, Local, NaiveDate, Utc};
use serde::Serialize;
use serde_json::Value;
use std::collections::{BTreeMap, HashMap};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

#[derive(Debug, Clone, PartialEq)]
pub struct Record {
    pub time: DateTime<Utc>, pub model: String, pub project: String,
    pub input: u64, pub output: u64, pub write_5m: u64, pub write_1h: u64, pub read: u64, pub fast: bool,
}

/// Dollars per million tokens: input, output, cache read. The same table as the Mac app; the
/// longest matching start of the model's name wins.
const RATES: [(&str, f64, f64, f64); 14] = [
    ("claude-fable-5-2", 8.0, 40.0, 0.20), ("claude-mythos-5-2", 8.0, 40.0, 0.20), ("claude-fable-5-1", 10.0, 50.0, 0.25),
    ("claude-mythos-5-1", 10.0, 50.0, 0.25), ("claude-fable-5", 10.0, 50.0, 1.00), ("claude-mythos-5", 10.0, 50.0, 1.00),
    ("claude-opus-5-5", 4.0, 20.0, 0.20), ("claude-opus-5", 5.0, 25.0, 0.50), ("claude-opus-4", 5.0, 25.0, 0.50),
    ("claude-sonnet-5-5", 2.0, 10.0, 0.10), ("claude-sonnet-5", 2.0, 10.0, 0.20), ("claude-sonnet-4", 3.0, 15.0, 0.30),
    ("claude-haiku-5-5", 0.10, 0.50, 0.01), ("claude-haiku-4", 1.0, 5.0, 0.10),
];

impl Record {
    pub fn tokens(&self) -> u64 { self.input + self.output + self.write_5m + self.write_1h + self.read }
    /// None when the model's price isn't known.
    pub fn cost(&self) -> Option<f64> {
        let r = RATES.iter().filter(|r| self.model.starts_with(r.0)).max_by_key(|r| r.0.len())?;
        let d = (self.input as f64 * r.1 + self.output as f64 * r.2 + self.write_5m as f64 * r.1 * 1.25 + self.write_1h as f64 * r.1 * 2.0 + self.read as f64 * r.3) / 1e6;
        Some(if self.fast { d * 2.0 } else { d })
    }
}

/// Reads transcript lines. A reply is written as one line per part, all with the same usage:
/// they share message and request ids, so only the last counts.
fn parse(data: &[u8], into: &mut HashMap<String, Record>) {
    for line in data.split(|b| *b == b'\n') {
        if !line.windows(7).any(|w| w == b"\"usage\"") { continue; }
        let Ok(o) = serde_json::from_slice::<Value>(line) else { continue };
        let (m, u) = (&o["message"], &o["message"]["usage"]);
        let (Some(model), Some(time)) = (m["model"].as_str().filter(|m| m.starts_with("claude")), o["timestamp"].as_str().and_then(|t| t.parse().ok())) else { continue };
        if !u.is_object() { continue; }
        let n = |v: &Value| v.as_u64().unwrap_or(0);
        let cc = &u["cache_creation"];
        let cwd = o["cwd"].as_str().unwrap_or_default();
        let id = match m["id"].as_str() { Some(i) => format!("{i}|{}", o["requestId"].as_str().unwrap_or_default()), None => uuid::Uuid::new_v4().to_string() };
        into.insert(id, Record {
            time, model: model.into(), project: cwd.rsplit(['/', '\\']).find(|s| !s.is_empty()).unwrap_or("?").into(),
            input: n(&u["input_tokens"]), output: n(&u["output_tokens"]),
            write_5m: if cc.is_object() { n(&cc["ephemeral_5m_input_tokens"]) } else { n(&u["cache_creation_input_tokens"]) },
            write_1h: n(&cc["ephemeral_1h_input_tokens"]), read: n(&u["cache_read_input_tokens"]), fast: u["speed"] == "fast",
        });
    }
}

#[derive(Default)]
struct FileState { offset: u64, records: HashMap<String, Record> }

/// Reads each transcript on from where the last scan stopped.
#[derive(Default)]
pub struct Scanner { files: HashMap<PathBuf, FileState> }

impl Scanner {
    pub fn scan(&mut self, config_dir: &Path) -> Vec<Record> {
        let cutoff = SystemTime::now() - Duration::from_secs(40 * 86_400);
        let mut all: HashMap<String, Record> = HashMap::new();
        for e in walkdir::WalkDir::new(config_dir.join("projects")).into_iter().flatten().filter(|e| e.path().extension().is_some_and(|x| x == "jsonl")) {
            let Ok(meta) = e.metadata() else { continue };
            if meta.modified().is_ok_and(|m| m < cutoff) { self.files.remove(e.path()); continue; }
            let st = self.files.entry(e.path().into()).or_default();
            if meta.len() < st.offset { *st = FileState::default(); } // rewritten
            if meta.len() > st.offset { let _ = read_on(e.path(), st); }
            all.extend(st.records.iter().map(|(k, v)| (k.clone(), v.clone())));
        }
        all.into_values().collect()
    }
}

fn read_on(path: &Path, st: &mut FileState) -> std::io::Result<()> {
    let mut f = std::fs::File::open(path)?;
    f.seek(SeekFrom::Start(st.offset))?;
    let mut data = vec![];
    f.read_to_end(&mut data)?;
    // Up to the last full line: the next may still be being written.
    if let Some(end) = data.iter().rposition(|b| *b == b'\n') {
        parse(&data[..=end], &mut st.records);
        st.offset += end as u64 + 1;
    }
    Ok(())
}

#[derive(Debug, Default, Clone, Serialize, PartialEq)]
pub struct Total { pub cost: f64, pub tokens: u64, pub replies: u64, /** Replies of models without a known price. */ pub unpriced: u64 }
impl Total {
    fn add(&mut self, r: &Record) {
        self.tokens += r.tokens();
        self.replies += 1;
        match r.cost() { Some(c) => self.cost += c, None => self.unpriced += 1 }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct Named { pub name: String, #[serde(flatten)] pub total: Total }

#[derive(Debug, Clone, Serialize)]
pub struct Report {
    pub today: Total, pub week: Total, pub month: Total,
    /// Since Monday, for the weekly budget.
    pub budget_week: f64,
    /// The last 30 days' cost, oldest first.
    pub days: Vec<(NaiveDate, f64)>,
    pub models: Vec<Named>, pub projects: Vec<Named>,
}

pub fn report(records: &[Record], today: NaiveDate) -> Report {
    let first = |back: u64| today.checked_sub_days(Days::new(back)).unwrap_or(today);
    let monday = first(u64::from(today.weekday().num_days_from_monday()));
    let mut r = Report { today: Total::default(), week: Total::default(), month: Total::default(), budget_week: 0.0,
                         days: (0..30).rev().map(|i| (first(i), 0.0)).collect(), models: vec![], projects: vec![] };
    let (mut models, mut projects) = (BTreeMap::<String, Total>::new(), BTreeMap::<String, Total>::new());
    for rec in records {
        let day = rec.time.with_timezone(&Local).date_naive();
        if day >= monday { r.budget_week += rec.cost().unwrap_or(0.0); }
        if day < first(29) || day > today { continue; }
        r.month.add(rec);
        if day >= first(6) { r.week.add(rec); }
        if day == today { r.today.add(rec); }
        if let Some(d) = r.days.iter_mut().find(|d| d.0 == day) { d.1 += rec.cost().unwrap_or(0.0); }
        models.entry(rec.model.clone()).or_default().add(rec);
        projects.entry(rec.project.clone()).or_default().add(rec);
    }
    let sorted = |m: BTreeMap<String, Total>| {
        let mut v: Vec<Named> = m.into_iter().map(|(name, total)| Named { name, total }).collect();
        v.sort_by(|a, b| b.total.cost.total_cmp(&a.total.cost).then(b.total.tokens.cmp(&a.total.tokens)));
        v
    };
    r.models = sorted(models);
    r.projects = sorted(projects);
    r
}

#[cfg(test)]
mod tests {
    use super::*;
    fn line(id: &str, req: &str, model: &str, out: u64, time: &str) -> String {
        serde_json::json!({"type": "assistant", "timestamp": time, "cwd": "C:\\work\\shop", "requestId": req, "message": {"id": id, "model": model, "usage": {
            "input_tokens": 1000, "output_tokens": out, "cache_read_input_tokens": 2000, "cache_creation_input_tokens": 500,
            "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 500}, "speed": "standard"}}}).to_string() + "\n"
    }

    #[test]
    fn counts_each_reply_once_at_the_macs_prices() {
        let t = "2026-12-17T10:00:00.000Z";
        let text = line("m1", "r1", "claude-opus-5-5", 10, t) + &line("m1", "r1", "claude-opus-5-5", 1000, t) + "{\"type\":\"user\"}\n" + &line("m2", "r2", "<synthetic>", 5, t);
        let mut m = HashMap::new();
        parse(text.as_bytes(), &mut m);
        assert_eq!(m.len(), 1);
        let r = m.values().next().unwrap().clone();
        assert_eq!((r.output, r.project.as_str(), r.write_1h), (1000, "shop", 500));
        assert!((r.cost().unwrap() - 0.0284).abs() < 1e-9);
        assert!((Record { fast: true, ..r.clone() }.cost().unwrap() - 0.0568).abs() < 1e-9);
        assert_eq!(Record { model: "claude-unknown-9".into(), ..r }.cost(), None);
    }

    #[test]
    fn reads_on_and_reports() {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("projects").join("p");
        std::fs::create_dir_all(&dir).unwrap();
        let (f, now) = (dir.join("s.jsonl"), Utc::now());
        let stamp = |days: i64| (now - chrono::Duration::days(days)).to_rfc3339();
        std::fs::write(&f, line("a", "1", "claude-opus-5-5", 1, &stamp(0))).unwrap();
        let mut s = Scanner::default();
        assert_eq!(s.scan(t.path()).len(), 1);
        std::fs::write(&f, std::fs::read_to_string(&f).unwrap() + &line("b", "2", "claude-opus-5-5", 1, &stamp(3)) + "{\"half").unwrap();
        let all = s.scan(t.path());
        assert_eq!(all.len(), 2);
        let r = report(&all, now.with_timezone(&Local).date_naive());
        assert_eq!((r.today.replies, r.week.replies, r.month.replies, r.days.len(), r.models.len()), (1, 2, 2, 30, 1));
        assert!((r.days.iter().map(|d| d.1).sum::<f64>() - r.month.cost).abs() < 1e-9);
    }
}
