//! The app's settings (Mac: Config.swift), in `config.json`.
use crate::{files, platform};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    /// The account's session folder; also its identity.
    pub sessions_dir: PathBuf,
    pub label: String,
    /// Session names that may use the bridge, to send and to receive.
    #[serde(default)]
    pub allowed_sessions: Vec<String>,
    #[serde(default = "yes")]
    pub enabled: bool,
}
fn yes() -> bool { true }

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Config {
    pub enabled: bool,
    pub bridge_name: String,
    pub accounts: Vec<Account>,
    pub supported_peer_protocols: Vec<i64>,
    pub trusted_versions: Vec<String>,
    pub pause_on_unknown_version: bool,
    pub auto_trust_compatible_versions: bool,
    pub max_messages_per_minute: usize,
    pub max_message_bytes: usize,
    pub reply_memory_hours: f64,
    /// Weekly budgets in dollars, by profile id.
    pub budgets: std::collections::BTreeMap<String, f64>,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            enabled: true, bridge_name: crate::NAME.into(), accounts: vec![], supported_peer_protocols: vec![1], trusted_versions: vec![],
            pause_on_unknown_version: true, auto_trust_compatible_versions: true, max_messages_per_minute: 10,
            max_message_bytes: 64_000, reply_memory_hours: 24.0, budgets: Default::default(),
        }
    }
}

impl Config {
    pub fn path() -> PathBuf { platform::app_dir().join("config.json") }
    pub fn load() -> Config { files::read_json(&Self::path()).and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default() }
    pub fn save(&self) -> std::io::Result<()> { files::write_json(&Self::path(), self) }

    pub fn account(&self, id: &std::path::Path) -> Option<&Account> { self.accounts.iter().find(|a| a.sessions_dir == id) }
    pub fn label(&self, id: &std::path::Path) -> &str { self.account(id).map_or("another account", |a| &a.label) }
    pub fn is_allowed(&self, s: &crate::registry::Session) -> bool {
        self.account(&s.account).is_some_and(|a| a.enabled && a.allowed_sessions.contains(&s.name))
    }

    /// Adds accounts found on this computer. Those that disappeared keep their settings.
    pub fn merge(&mut self, found: Vec<(PathBuf, String)>) -> bool {
        let before = self.clone();
        for (dir, label) in found {
            match self.accounts.iter_mut().find(|a| a.sessions_dir == dir) {
                Some(a) => a.label = label,
                None => self.accounts.push(Account { sessions_dir: dir, label, allowed_sessions: vec![], enabled: true }),
            }
        }
        *self != before
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn old_files_keep_working() {
        let c: Config = serde_json::from_str(r#"{"bridgeName":"Hub","unknown":1}"#).unwrap();
        assert_eq!((c.bridge_name.as_str(), c.enabled, c.max_messages_per_minute), ("Hub", true, 10));
    }
}
