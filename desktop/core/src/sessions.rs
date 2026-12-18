//! Moves Claude Code sessions between profiles (Mac: SessionMover.swift). A session is its history
//! in `projects/`, and for the desktop app's Code tab a record that points at it.
use crate::profiles::{self, Profile};
use crate::registry::Session;
use crate::{files, platform};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::HashSet;
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Candidate {
    pub id: String,
    pub title: String,
    pub cwd: String,
    /// running, busy or inactive
    pub state: &'static str,
    /// Milliseconds since 1970.
    pub last_activity: i64,
    #[serde(skip)] pub pid: Option<u32>,
    #[serde(skip)] pub history: PathBuf,
    #[serde(skip)] pub record: Option<PathBuf>,
}

/// Session ids become file names and arguments: nothing but letters, digits and hyphens.
pub fn valid_id(id: &str) -> bool { !id.is_empty() && id.len() <= 64 && !id.starts_with('-') && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') }

/// Where a session's history is, in a Claude Code folder.
pub fn history_file(id: &str, config_dir: &Path) -> Option<PathBuf> {
    if !valid_id(id) { return None; }
    std::fs::read_dir(config_dir.join("projects")).ok()?.flatten().map(|d| d.path().join(format!("{id}.jsonl"))).find(|f| f.is_file())
}

/// Claude Code names a project's folder after its path, everything but letters and digits as "-".
pub fn project_folder(path: &str) -> String {
    path.chars().map(|c| if c.is_ascii_alphanumeric() { c.to_string() } else { "-".repeat(c.len_utf16()) }).collect()
}

fn record_files(p: &Profile) -> Vec<PathBuf> {
    let Some(root) = p.data_dir.as_ref().map(|d| d.join("claude-code-sessions")) else { return vec![] };
    walkdir::WalkDir::new(root).min_depth(3).max_depth(3).into_iter().flatten().map(|e| e.into_path())
        .filter(|f| f.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("local_") && n.ends_with(".json"))).collect()
}
fn modified(p: &Path) -> SystemTime { std::fs::metadata(p).and_then(|m| m.modified()).unwrap_or(SystemTime::UNIX_EPOCH) }
fn millis(t: SystemTime) -> i64 { t.duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64) }

/// Sessions of a profile that can move: the desktop app's, and those running in a terminal.
pub fn candidates(p: &Profile, live: &[Session]) -> Vec<Candidate> {
    let Some(dir) = &p.config_dir else { return vec![] };
    let running = |id: &str| live.iter().find(|s| s.session_id.as_deref() == Some(id) && Some(&s.account) == p.sessions_dir().as_ref());
    let state = |s: Option<&Session>| match s { None => "inactive", Some(s) if s.status.as_deref() == Some("busy") => "busy", _ => "running" };
    let (mut out, mut known) = (vec![], HashSet::new());
    for file in record_files(p) {
        let Some(o) = files::read_json(&file) else { continue };
        let Some(id) = o["cliSessionId"].as_str().filter(|_| o["recordKind"] == "ccd") else { continue };
        known.insert(id.to_owned());
        // Runs of scheduled tasks stay with their task.
        if o["isArchived"] == true || o["scheduledTaskId"].is_string() { continue; }
        let Some(history) = history_file(id, dir) else { continue };
        let s = running(id);
        out.push(Candidate { id: id.into(), title: o["title"].as_str().unwrap_or("Untitled").into(), cwd: o["cwd"].as_str().unwrap_or_default().into(), state: state(s),
                             last_activity: o["lastActivityAt"].as_f64().unwrap_or(0.0) as i64, pid: s.map(|s| s.pid), history, record: Some(file) });
    }
    for s in live.iter().filter(|s| Some(&s.account) == p.sessions_dir().as_ref()) {
        let Some(id) = s.session_id.as_ref().filter(|i| !known.contains(*i)) else { continue };
        let Some(history) = history_file(id, dir) else { continue };
        out.push(Candidate { id: id.clone(), title: s.name.clone(), cwd: first_cwd(&history).or_else(|| s.cwd.clone()).unwrap_or_default(), state: state(Some(s)),
                             last_activity: millis(modified(&history)), pid: Some(s.pid), history, record: None });
    }
    out.sort_by_key(|c| std::cmp::Reverse(c.last_activity));
    out
}

pub fn first_cwd(history: &Path) -> Option<String> {
    let f = std::fs::File::open(history).ok()?.take(256 * 1024);
    BufReader::new(f).lines().map_while(Result::ok).find_map(|l| serde_json::from_str::<Value>(&l).ok()?["cwd"].as_str().map(str::to_owned))
}

/// Settings in a record that belong to the account or the running app, not to the conversation.
const ACCOUNT_BOUND: [&str; 16] = ["remoteMcpServersConfig", "bridgeSessionIds", "pinCopyId", "cuAllowedApps", "cuGrantFlags", "cuGrantsLastActiveAt", "toolSurfaceSnapshot",
    "promptAppendSnapshot", "connectorKeyHolders", "remoteControlAutoEligible", "remoteControlUserEnabled", "spawnSeed", "turnOpenAt", "interruptedAwaitingPerson",
    "steeredByRemoteClient", "peerMessaged"];

/// Lists a session in a profile's desktop app, which reads its records when it starts. False when
/// that app has no session of its own yet: then there is no telling which folder is the account's.
pub fn add_record(id: &str, cwd: &str, title: &str, from: Option<Map<String, Value>>, to: &Profile) -> bool {
    let Some(folder) = record_files(to).iter().filter_map(|f| f.parent()).max_by_key(|d| modified(d)).map(Path::to_path_buf) else { return false };
    let mut o = from.unwrap_or_else(|| json!({"recordKind": "ccd", "cliSessionId": id, "cwd": cwd, "originCwd": cwd, "folderPlace": {"cwd": cwd, "realPath": cwd},
                                              "isStarred": false}).as_object().cloned().unwrap_or_default());
    for k in ACCOUNT_BOUND { o.remove(k); }
    let (name, now) = (format!("local_{}", uuid::Uuid::new_v4()), chrono::Utc::now().timestamp_millis());
    for (k, v) in [("sessionId", json!(name)), ("title", json!(title)), ("titleSource", json!("user")), ("titleSetAtMs", json!(now)), ("createdAt", json!(now)),
                   ("lastActivityAt", json!(now)), ("lastFocusedAt", json!(now)), ("isArchived", json!(false))] { o.insert(k.into(), v); }
    files::write_atomic(&folder.join(format!("{name}.json")), Value::Object(o).to_string().as_bytes(), true).is_ok()
}

/// Shows a session in a profile: in its running app, else in its sidebar at the next start, else
/// in a terminal. Returns what happened.
pub fn show(id: &str, title: &str, cwd: &str, record: Option<Map<String, Value>>, p: &Profile) -> Result<String, String> {
    if !valid_id(id) { return Err("That session's id isn't valid.".into()); }
    if platform::claude_desktop().is_some() {
        if profiles::desktop_pid(p).is_some() {
            profiles::open_desktop(p, Some(&format!("claude://resume?session={id}")))?;
            return Ok(format!("Opened in Claude {}", p.title));
        }
        if add_record(id, cwd, title, record, p) { return Ok(format!("In Claude {}'s sidebar when you open it", p.title)); }
    }
    profiles::open_terminal_in(p, Path::new(cwd), Some(id))?;
    Ok(format!("Opened in a terminal as {}", p.title))
}

/// Copies a session into another profile and shows it there. The original is stopped, and
/// archived once its app is closed; its history stays.
pub fn move_to(c: &Candidate, from: &Profile, to: &Profile) -> Result<String, String> {
    let dst = to.config_dir.as_ref().filter(|_| from.id != to.id).ok_or("Pick another account that has Claude Code.")?;
    if c.state == "busy" { return Err("Claude is working in that session. Wait until it has finished.".into()); }
    if history_file(&c.id, dst).is_some() { return Err("This session is already in that account.".into()); }
    let record = match &c.record {
        None => None,
        Some(r) => {
            let o = files::read_object(r);
            if o.get("recordKind") != Some(&json!("ccd")) || !o.get("cwd").is_some_and(Value::is_string) { return Err("The app's session file looks different from what Claude Bridge knows. Nothing was moved.".into()); }
            Some(o)
        }
    };
    let project = c.history.parent().and_then(Path::file_name).ok_or("This session's history wasn't found.")?;
    if let Some(pid) = c.pid { stop(pid); }
    copy_history(&c.history, &dst.join("projects").join(project), &c.id).map_err(|e| format!("The session couldn't be copied: {e}"))?;
    if let Some(r) = &c.record { archive_later(&from.id, r); }
    show(&c.id, &format!("{} (from {})", c.title, from.title), &c.cwd, record, to)
}

/// The history file and the folder of the same name (subagents).
fn copy_history(history: &Path, folder: &Path, id: &str) -> std::io::Result<()> {
    std::fs::create_dir_all(folder)?;
    std::fs::copy(history, folder.join(format!("{id}.jsonl")))?;
    copy_folder(&history.with_extension(""), &folder.join(id))
}

pub fn copy_folder(from: &Path, to: &Path) -> std::io::Result<()> {
    for e in walkdir::WalkDir::new(from).into_iter().flatten() {
        let Ok(rel) = e.path().strip_prefix(from) else { continue };
        if e.file_type().is_dir() { std::fs::create_dir_all(to.join(rel))?; } else if e.file_type().is_file() { std::fs::copy(e.path(), to.join(rel))?; }
    }
    Ok(())
}

/// Ends a Claude Code process. It has written everything it finished to its history.
pub fn stop(pid: u32) {
    #[cfg(unix)]
    // SAFETY: a plain signal to a process found alive in its session record.
    unsafe { libc::kill(pid as i32, libc::SIGTERM); }
    #[cfg(windows)]
    let _ = platform::command("taskkill.exe").args(["/PID", &pid.to_string(), "/T", "/F"]).output();
    for _ in 0..50 { if !platform::is_alive(pid) { break; } std::thread::sleep(std::time::Duration::from_millis(100)); }
}

// MARK: Originals to archive once their app is closed (it rewrites its records while it runs)

#[derive(Serialize, Deserialize)]
struct Pending { profile: String, record: PathBuf, added: i64 }

fn pending_file() -> PathBuf { platform::app_dir().join("pending-archives.json") }
fn pending() -> Vec<Pending> { files::read_json(&pending_file()).and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default() }

pub fn archive_later(profile: &str, record: &Path) {
    let mut all = pending();
    all.retain(|p| p.record != record);
    all.push(Pending { profile: profile.into(), record: record.into(), added: chrono::Utc::now().timestamp() });
    let _ = files::write_json(&pending_file(), &all);
}

pub fn apply_pending() {
    let mut all = pending();
    if all.is_empty() { return; }
    let profiles = profiles::all();
    let before = all.len();
    all.retain(|p| {
        if !p.record.exists() || chrono::Utc::now().timestamp() - p.added > 30 * 86_400 { return false; }
        if profiles.iter().any(|x| x.id == p.profile && profiles::desktop_pid(x).is_some()) { return true; }
        let mut o = files::read_object(&p.record);
        if o.get("recordKind") != Some(&json!("ccd")) { return false; }
        o.insert("isArchived".into(), json!(true));
        files::write_atomic(&p.record, Value::Object(o).to_string().as_bytes(), true).is_err()
    });
    if all.len() != before { let _ = files::write_json(&pending_file(), &all); }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_and_ids() {
        assert_eq!(project_folder("/Users/gp/TestProjects/claude-bridge"), "-Users-gp-TestProjects-claude-bridge");
        assert_eq!(project_folder(r"C:\Users\me\a.b"), "C--Users-me-a-b");
        for bad in ["", "../x", "a/b", "-x", "a b"] { assert!(!valid_id(bad)); }
    }

    #[test]
    fn finds_desktop_sessions_and_adds_records() {
        let t = tempfile::tempdir().unwrap();
        let mut p = profiles::default_profile();
        p.is_default = false;
        p.config_dir = Some(t.path().join("code"));
        p.data_dir = Some(t.path().join("app"));
        let folder = t.path().join("app/claude-code-sessions/acc/org");
        let w = |f: PathBuf, v: String| { std::fs::create_dir_all(f.parent().unwrap()).unwrap(); std::fs::write(f, v).unwrap(); };
        assert!(!add_record("abc", "/x", "T", None, &p));
        w(folder.join("local_1.json"), json!({"recordKind": "ccd", "sessionId": "local_1", "cliSessionId": "abc", "title": "Shop", "cwd": "/x", "lastActivityAt": 5}).to_string());
        w(folder.join("local_2.json"), json!({"recordKind": "ccd", "cliSessionId": "run", "scheduledTaskId": "t", "cwd": "/x"}).to_string());
        for id in ["abc", "run"] { w(t.path().join(format!("code/projects/-x/{id}.jsonl")), "{\"cwd\":\"/x\"}\n".into()); }
        let c = candidates(&p, &[]);
        assert_eq!((c.len(), c[0].title.as_str(), c[0].state), (1, "Shop", "inactive"));
        assert!(add_record("def", "/y", "Moved", Some(json!({"recordKind": "ccd", "cliSessionId": "def", "cwd": "/y", "spawnSeed": 1}).as_object().unwrap().clone()), &p));
        w(t.path().join("code/projects/-y/def.jsonl"), "{}\n".into());
        assert_eq!(candidates(&p, &[]).len(), 2);
    }
}
