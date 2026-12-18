//! Claude Code's records of live sessions, `<config dir>/sessions/<pid>.json` (Mac: Registry.swift).
use crate::config::{Account, Config};
use crate::{files, platform};
use serde::Serialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Session {
    /// The account's session folder.
    pub account: PathBuf,
    pub pid: u32,
    pub name: String,
    /// Its inbox: a socket on Linux, a named pipe on Windows.
    pub address: Option<String>,
    pub version: Option<String>,
    pub protocol: Option<i64>,
    pub status: Option<String>,
    pub session_id: Option<String>,
    pub cwd: Option<String>,
    /// The record has every field the bridge relies on.
    pub complete: bool,
    #[serde(skip)]
    pub pid_domain: Option<String>,
}

const REQUIRED: [&str; 11] = ["pid", "sessionId", "procStart", "version", "peerProtocol", "messagingSocketPath", "name", "status",
                              "kind", "pidDomain", "updatedAt"];

fn records(dir: &Path) -> impl Iterator<Item = (PathBuf, Value)> {
    std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x == "json"))
        .filter_map(|p| files::read_json(&p).map(|v| (p, v)))
}

/// Live sessions of an account, without this process's own record.
pub fn scan(account: &Account, own_pid: u32) -> Vec<Session> {
    let mut out: Vec<Session> = records(&account.sessions_dir).filter_map(|(_, o)| {
        let pid = u32::try_from(o["pid"].as_u64()?).ok()?;
        if pid == own_pid || !platform::is_alive(pid) { return None; }
        // A number reused by another program after the session died.
        if let (Some(then), Some(now)) = (o["procStart"].as_str(), platform::proc_start(pid)) {
            if cfg!(any(windows, target_os = "linux")) && !same_start(then, &now) { return None; }
        }
        let s = |k: &str| o[k].as_str().map(str::to_owned);
        Some(Session {
            account: account.sessions_dir.clone(), pid, name: s("name").unwrap_or_else(|| format!("pid {pid}")),
            address: s("messagingSocketPath"), version: s("version"), protocol: o["peerProtocol"].as_i64(), status: s("status"),
            session_id: s("sessionId"), cwd: s("cwd"), complete: REQUIRED.iter().all(|k| !o[*k].is_null()), pid_domain: s("pidDomain"),
        })
    }).collect();
    out.sort_by_key(|s| s.name.to_lowercase());
    out
}

/// Start times as strings; on Windows Claude Code rounds the last digits.
fn same_start(a: &str, b: &str) -> bool {
    a == b || matches!((a.parse::<u64>(), b.parse::<u64>()), (Ok(x), Ok(y)) if cfg!(windows) && x.abs_diff(y) < 20_000_000)
}

/// The name of the file holding the key to a session's inbox.
pub fn key_file(dir: &Path, pid: u32, address: &str) -> PathBuf {
    let hash = Sha256::digest(address.to_lowercase().as_bytes());
    dir.join(format!("{pid}.{}.key", hash.iter().map(|b| format!("{b:02x}")).collect::<String>()))
}

/// The key that must open a connection to a session (always on Windows).
pub fn peer_token(s: &Session) -> Option<String> {
    files::read_json(&key_file(&s.account, s.pid, s.address.as_deref()?))?["peerToken"].as_str().map(str::to_owned)
}

pub struct Own<'a> {
    pub address: &'a str,
    pub token: &'a str,
    pub session_id: &'a str,
    pub version: &'a str,
    pub pid_domain: &'a str,
    pub started_ms: i64,
}

/// Writes the bridge's own record and key in an account, so its sessions can see and reach it.
pub fn join(account: &Account, name: &str, own: &Own) -> std::io::Result<()> {
    let pid = std::process::id();
    let start = platform::proc_start(pid).unwrap_or_default();
    let now = chrono::Utc::now().timestamp_millis();
    let rec = json!({
        "pid": pid, "sessionId": own.session_id, "cwd": platform::home(), "startedAt": own.started_ms, "procStart": start,
        "version": own.version, "peerProtocol": 1, "peerFeatures": [], "kind": "interactive", "entrypoint": "cli",
        "pidDomain": own.pid_domain, "asksForConvertedSkills": null, "messagingSocketPath": own.address, "name": name,
        "nameSource": "user", "nameSince": own.started_ms, "status": "idle", "updatedAt": now, "statusUpdatedAt": now,
    });
    let key = key_file(&account.sessions_dir, pid, own.address);
    if !key.exists() {
        let field = if cfg!(windows) { "procStartFt" } else { "procStart" };
        let k = json!({"peerToken": own.token, field: start, "pidDomain": own.pid_domain});
        files::write_atomic(&key, k.to_string().as_bytes(), true)?;
    }
    files::write_atomic(&account.sessions_dir.join(format!("{pid}.json")), rec.to_string().as_bytes(), true)
}

pub fn leave(sessions_dir: &Path) {
    let pid = std::process::id();
    for e in std::fs::read_dir(sessions_dir).into_iter().flatten().flatten() {
        let n = e.file_name().to_string_lossy().into_owned();
        if n == format!("{pid}.json") || (n.starts_with(&format!("{pid}.")) && n.ends_with(".key")) { let _ = std::fs::remove_file(e.path()); }
    }
}

/// Removes records left by earlier runs of the bridge that died without cleaning up.
pub fn remove_stale(config: &Config) {
    for a in &config.accounts {
        for (path, o) in records(&a.sessions_dir) {
            let Some(pid) = o["pid"].as_u64().and_then(|p| u32::try_from(p).ok()) else { continue };
            if o["name"] == config.bridge_name.as_str() && o["nameSource"] == "user" && !platform::is_alive(pid) {
                let _ = std::fs::remove_file(path);
                if let Some(addr) = o["messagingSocketPath"].as_str() {
                    let _ = std::fs::remove_file(key_file(&a.sessions_dir, pid, addr));
                    if cfg!(unix) && addr.ends_with(&format!("/{pid}.sock")) { let _ = std::fs::remove_file(addr); }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn joins_and_leaves() {
        let t = tempfile::tempdir().unwrap();
        let a = Account { sessions_dir: t.path().into(), label: "a".into(), allowed_sessions: vec![], enabled: true };
        let own = Own { address: "/tmp/X.sock", token: "secret", session_id: "s", version: "2", pid_domain: "d", started_ms: 1 };
        join(&a, "Hub", &own).unwrap();
        let found = scan(&a, 0);
        assert_eq!(found.len(), 1);
        assert!(found[0].complete && found[0].name == "Hub");
        assert_eq!(peer_token(&found[0]).as_deref(), Some("secret"));
        assert!(scan(&a, std::process::id()).is_empty());
        leave(t.path());
        assert_eq!(std::fs::read_dir(t.path()).unwrap().count(), 0);
    }

    #[test]
    fn dead_and_reused_pids_are_ignored() {
        let t = tempfile::tempdir().unwrap();
        let a = Account { sessions_dir: t.path().into(), label: "a".into(), allowed_sessions: vec![], enabled: true };
        std::fs::write(t.path().join("1.json"), r#"{"pid":4294967000,"name":"dead"}"#).unwrap();
        if cfg!(any(windows, target_os = "linux")) {
            std::fs::write(t.path().join("2.json"), format!(r#"{{"pid":{},"name":"other","procStart":"1"}}"#, std::process::id())).unwrap();
        }
        assert!(scan(&a, 0).is_empty());
    }
}
