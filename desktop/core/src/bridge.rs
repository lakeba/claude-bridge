//! Runs the bridge (Mac: BridgeService.swift): joins every enabled account as a session, listens
//! on its own inbox, and passes messages between accounts.
use crate::config::{Account, Config};
use crate::registry::{self, Own, Session};
use crate::router::{Outcome, RateLimiter, Router};
use crate::{message, platform, wire};
use serde::Serialize;
use std::collections::{BTreeSet, HashMap};
use std::io::Write;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::{Duration, Instant};

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase", tag = "state", content = "detail")]
pub enum Status { #[default] Starting, Off, Waiting(String), Running, Paused(String), Failed(String) }

#[derive(Debug, Clone, Serialize)]
pub struct Event { pub time: chrono::DateTime<chrono::Utc>, pub kind: &'static str, pub text: String }

#[derive(Debug, Clone, Serialize)]
pub struct Reply { pub time: chrono::DateTime<chrono::Utc>, pub from: String, pub account: String, pub text: String }

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub status: Status,
    pub sessions: Vec<Session>,
    pub events: Vec<Event>,
    pub inbox: Vec<Reply>,
    pub forwarded: usize,
    pub rejected: usize,
    pub joined: Vec<String>,
    pub untrusted: Vec<String>,
}

type OnChange = Box<dyn Fn(&Snapshot) + Send + Sync>;

struct Inner {
    config: Config,
    snap: Snapshot,
    router: Router,
    limiter: RateLimiter,
    listener: Option<wire::Listener>,
    joined: HashMap<PathBuf, String>,
    token: String,
    started_ms: i64,
    cleaned: bool,
    stopped: bool,
}

pub struct Bridge { inner: Mutex<Inner>, on_change: OnChange, me: Weak<Bridge> }

impl Bridge {
    pub fn start(config: Config, on_change: impl Fn(&Snapshot) + Send + Sync + 'static) -> Arc<Bridge> {
        let b = Arc::new_cyclic(|me| Bridge {
            inner: Mutex::new(Inner {
                config, snap: Snapshot::default(), router: Router::default(), limiter: RateLimiter::default(), listener: None,
                joined: HashMap::new(), token: uuid::Uuid::new_v4().simple().to_string(),
                started_ms: chrono::Utc::now().timestamp_millis(), cleaned: false, stopped: false,
            }),
            on_change: Box::new(on_change), me: me.clone(),
        });
        let weak = Arc::downgrade(&b);
        std::thread::spawn(move || {
            while let Some(b) = weak.upgrade() {
                if !b.refresh() { break; }
                drop(b);
                std::thread::sleep(Duration::from_secs(5));
            }
        });
        b
    }

    fn lock(&self) -> MutexGuard<'_, Inner> { self.inner.lock().unwrap_or_else(|e| e.into_inner()) }
    pub fn snapshot(&self) -> Snapshot { self.lock().snap.clone() }
    pub fn config(&self) -> Config { self.lock().config.clone() }

    /// Changes the settings, saves them, and applies them.
    pub fn configure(&self, change: impl FnOnce(&mut Config)) -> Result<(), String> {
        {
            let mut i = self.lock();
            let before = i.config.clone();
            change(&mut i.config);
            if i.config != before { i.config.save().map_err(|e| format!("The settings couldn't be saved: {e}"))?; }
            if i.config.bridge_name != before.bridge_name { i.teardown(); }
        }
        self.refresh();
        Ok(())
    }

    /// Leaves every account. Safe to call more than once.
    pub fn stop(&self) {
        let mut i = self.lock();
        i.stopped = true;
        i.teardown();
    }

    /// Looks at the sessions again and joins or leaves accounts. False once stopped.
    pub fn refresh(&self) -> bool {
        let snap = {
            let mut i = self.lock();
            if i.stopped { return false; }
            i.tick(&self.me);
            i.snap.clone()
        };
        (self.on_change)(&snap);
        true
    }

    fn receive(&self, line: &[u8]) {
        let Some(msg) = message::parse(line) else { return };
        let snap = {
            let mut i = self.lock();
            if i.stopped { return; }
            i.handle(&msg);
            i.snap.clone()
        };
        (self.on_change)(&snap);
    }

    /// Sends what the person wrote to any live session; its answer comes back to the inbox.
    pub fn send_from_user(&self, account: &std::path::Path, pid: u32, text: &str) -> Result<(), String> {
        let mut i = self.lock();
        let Some(own) = i.listener.as_ref().map(|l| l.address.clone()) else { return Err("The bridge isn't running.".into()) };
        let Some(s) = i.snap.sessions.iter().find(|s| s.pid == pid && s.account == account).cloned() else { return Err("That session has ended.".into()) };
        let name = i.config.bridge_name.clone();
        let body = format!("[from the user, via {}] {text}\n\n(To answer, send your reply to \"{name}\".)", crate::NAME);
        deliver(&s, &message::envelope(&own, &name, &body, Some(message::HOP_ID)))?;
        let config = i.config.clone();
        i.router.note_user_message(s.address.as_deref().unwrap_or_default(), &config);
        let label = i.config.label(&s.account).to_owned();
        i.note("sent", format!("You → {} ({label}), {} bytes", s.name, text.len()));
        Ok(())
    }
}

impl Drop for Bridge { fn drop(&mut self) { self.stop(); } }

fn deliver(to: &Session, line: &str) -> Result<(), String> {
    let address = to.address.as_deref().ok_or_else(|| format!("\"{}\" has no inbox", to.name))?;
    wire::send(address, registry::peer_token(to).as_deref(), line).map_err(|e| format!("could not reach \"{}\": {e}", to.name))
}

impl Inner {
    fn accounts(&self) -> Vec<Account> { self.config.accounts.iter().filter(|a| a.enabled && a.sessions_dir.is_dir()).cloned().collect() }

    fn live(&self) -> Vec<Session> {
        self.accounts().iter().flat_map(|a| registry::scan(a, std::process::id())).filter(|s| s.name != self.config.bridge_name).collect()
    }

    fn tick(&mut self, me: &Weak<Bridge>) {
        if !self.cleaned { registry::remove_stale(&self.config); self.cleaned = true; }
        let accounts = self.accounts();
        self.snap.sessions = self.live();
        self.trust_compatible();
        let c = &self.config;
        let unknown: BTreeSet<String> = self.snap.sessions.iter().filter(|s| s.address.is_some()).filter_map(|s| {
            if let Some(v) = s.version.as_ref().filter(|v| !c.trusted_versions.contains(v)) { return Some(v.clone()); }
            s.protocol.filter(|p| !c.supported_peer_protocols.contains(p)).map(|p| format!("message format {p}"))
        }).collect();
        self.snap.untrusted = unknown.into_iter().collect();
        self.snap.status = if !self.config.enabled {
            self.teardown();
            Status::Off
        } else if accounts.len() < 2 {
            self.teardown();
            Status::Waiting(if self.config.accounts.iter().filter(|a| a.enabled).count() < 2 { "Waiting for a second account." } else { "Open Claude Code once in each account." }.into())
        } else if self.config.pause_on_unknown_version && !self.snap.untrusted.is_empty() {
            let v = self.snap.untrusted.join(", ");
            if !matches!(self.snap.status, Status::Paused(_)) { self.note("warning", format!("Paused: Claude Code {v} hasn't been tested with the bridge.")); }
            self.teardown();
            Status::Paused(format!("Claude Code {v} hasn't been tested with the bridge."))
        } else {
            match self.run(&accounts, me) {
                Ok(()) => Status::Running,
                Err(e) => { self.note("error", e.clone()); self.teardown(); Status::Failed(e) }
            }
        };
    }

    /// A new Claude Code version is trusted when each of its sessions keeps the message format,
    /// has every field the bridge uses, and answers at its inbox.
    fn trust_compatible(&mut self) {
        if !self.config.auto_trust_compatible_versions { return; }
        let new: BTreeSet<String> = self.snap.sessions.iter().filter_map(|s| s.version.clone()).filter(|v| !self.config.trusted_versions.contains(v)).collect();
        for v in new {
            // Sessions that are only starting have no inbox yet: wait for one that does.
            let group: Vec<&Session> = self.snap.sessions.iter().filter(|s| s.version.as_ref() == Some(&v) && s.address.is_some()).collect();
            let good = !group.is_empty() && group.iter().all(|s| s.complete && s.protocol.is_some_and(|p| self.config.supported_peer_protocols.contains(&p))
                && s.address.as_deref().is_some_and(wire::probe));
            if good {
                self.config.trusted_versions.push(v.clone());
                let _ = self.config.save();
                self.note("info", format!("Claude Code {v} passed the compatibility check and is now trusted."));
            }
        }
    }

    fn run(&mut self, accounts: &[Account], me: &Weak<Bridge>) -> Result<(), String> {
        if self.listener.is_none() {
            let dir = self.snap.sessions.iter().find_map(|s| PathBuf::from(s.address.as_ref()?).parent().map(PathBuf::from));
            let address = wire::own_address(&dir.unwrap_or_else(platform::default_socket_dir));
            let me = me.clone();
            // Windows pipes are open to more of the computer than a private socket file: ask for the key.
            let token = cfg!(windows).then(|| self.token.clone());
            let l = wire::Listener::start(&address, token, (self.config.max_message_bytes * 2).max(256_000),
                                          move |line| if let Some(b) = me.upgrade() { b.receive(&line) })
                .map_err(|e| format!("The bridge couldn't open its inbox: {e}"))?;
            self.listener = Some(l);
        }
        let address = self.listener.as_ref().map(|l| l.address.clone()).unwrap_or_default();
        let gone: Vec<PathBuf> = self.joined.keys().filter(|d| !accounts.iter().any(|a| &a.sessions_dir == *d)).cloned().collect();
        for d in gone {
            registry::leave(&d);
            self.joined.remove(&d);
            let label = self.config.label(&d).to_owned();
            self.note("info", format!("Left {label}."));
        }
        let domain = self.snap.sessions.iter().find_map(|s| s.pid_domain.clone()).unwrap_or_else(platform::pid_domain);
        let version = self.config.trusted_versions.last().cloned().unwrap_or_else(|| "2.1.351".into());
        for a in accounts {
            let first = !self.joined.contains_key(&a.sessions_dir);
            let id = self.joined.entry(a.sessions_dir.clone()).or_insert_with(|| uuid::Uuid::new_v4().to_string()).clone();
            registry::join(a, &self.config.bridge_name, &Own { address: &address, token: &self.token, session_id: &id, version: &version,
                                                               pid_domain: &domain, started_ms: self.started_ms })
                .map_err(|e| format!("The bridge couldn't join {}: {e}", a.label))?;
            if first { self.note("info", format!("Joined {} as \"{}\".", a.label, self.config.bridge_name)); }
        }
        self.snap.joined = accounts.iter().map(|a| a.label.clone()).collect();
        Ok(())
    }

    fn teardown(&mut self) {
        for d in self.joined.keys() { registry::leave(d); }
        self.joined.clear();
        self.snap.joined.clear();
        self.listener = None;
    }

    fn handle(&mut self, msg: &message::Inbound) {
        let Some(own) = self.listener.as_ref().map(|l| l.address.clone()) else { return };
        let Some(hop) = message::next_hop_chain(msg.hop_chain.as_deref()) else { return self.note("dropped", "Dropped a message that already went through the bridge.".into()) };
        let key = msg.from.clone().unwrap_or_default();
        if !self.limiter.allow(&key, self.config.max_messages_per_minute, Instant::now()) {
            return self.note("dropped", format!("Dropped a message: too many in a minute from {key}."));
        }
        // Look again, so a session started seconds ago can be reached.
        self.snap.sessions = self.live();
        let (sessions, config) = (self.snap.sessions.clone(), self.config.clone());
        match self.router.route(msg, &sessions, &config, &own, Instant::now()) {
            Outcome::Deliver { to, from, text } => {
                let (a, b) = (config.label(&from.account), config.label(&to.account));
                let body = format!("[from \"{}\" in {a}] {text}", from.name);
                match deliver(&to, &message::envelope(&own, &config.bridge_name, &body, Some(&hop))) {
                    Ok(()) => { self.snap.forwarded += 1; self.note("forwarded", format!("{} ({a}) → {} ({b}), {} bytes", from.name, to.name, text.len())); }
                    Err(e) => self.reject(&from, &e, &own, &hop),
                }
            }
            Outcome::Reject { from, reason } => self.reject(&from, &reason, &own, &hop),
            Outcome::Drop(why) => self.note("dropped", format!("Dropped {why}.")),
            Outcome::ToUser { from, text } => {
                let account = config.label(&from.account).to_owned();
                self.note("received", format!("{} ({account}) → you, {} bytes", from.name, text.len()));
                self.snap.inbox.insert(0, Reply { time: chrono::Utc::now(), from: from.name, account, text });
                self.snap.inbox.truncate(100);
            }
        }
    }

    fn reject(&mut self, from: &Session, reason: &str, own: &str, hop: &str) {
        self.snap.rejected += 1;
        self.note("rejected", format!("From {}: {reason}", from.name));
        let _ = deliver(from, &message::envelope(own, &self.config.bridge_name, &format!("[{}] Not delivered: {reason}", crate::NAME), Some(hop)));
    }

    /// Events say who talked to whom, never what was said.
    fn note(&mut self, kind: &'static str, text: String) {
        let e = Event { time: chrono::Utc::now(), kind, text };
        log(&e);
        self.snap.events.insert(0, e);
        self.snap.events.truncate(200);
    }
}

pub fn log_file() -> PathBuf { platform::cache_dir().join("bridge.log") }

fn log(e: &Event) {
    let path = log_file();
    if std::fs::metadata(&path).is_ok_and(|m| m.len() > 1_000_000) { let _ = std::fs::rename(&path, path.with_extension("log.1")); }
    let _ = std::fs::create_dir_all(platform::cache_dir());
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(f, "{} [{}] {}", e.time.format("%Y-%m-%dT%H:%M:%SZ"), e.kind, e.text.replace('\n', " "));
    }
}
