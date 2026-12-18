//! Decides where a message goes (Mac: Router.swift). Pure apart from the reply memory.
use crate::config::Config;
use crate::message::Inbound;
use crate::registry::Session;
use regex::Regex;
use std::collections::HashMap;
use std::sync::LazyLock;
use std::time::{Duration, Instant};

#[derive(Debug, PartialEq)]
#[allow(clippy::large_enum_variant)]
pub enum Outcome {
    Deliver { to: Session, from: Session, text: String },
    /// Not forwarded; the sender is told why.
    Reject { from: Session, reason: String },
    /// Not forwarded and not answered.
    Drop(String),
    /// The answer to a message the person wrote in the app.
    ToUser { from: Session, text: String },
}

#[derive(Debug, Clone, PartialEq)]
enum Partner { User, Address(String) }

#[derive(Default)]
pub struct Router { partners: HashMap<String, (Partner, Instant)> }

static ADDRESS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)^\s*@([^:\n]+):[ \t]*\n?(.*)$").unwrap());

#[derive(Debug, PartialEq)]
pub struct Target { pub account: Option<String>, pub name: String }
impl Target {
    fn display(&self) -> String { self.account.as_ref().map_or(self.name.clone(), |a| format!("{a}/{}", self.name)) }
}

/// Reads a leading `@Name:` or `@account/Name:`.
pub fn parse_address(text: &str) -> Option<(Target, String)> {
    let c = ADDRESS.captures(text)?;
    let (target, rest) = (c[1].trim(), c[2].to_owned());
    if let Some((a, n)) = target.split_once('/') {
        if !a.trim().is_empty() && !n.trim().is_empty() {
            return Some((Target { account: Some(a.trim().into()), name: n.trim().into() }, rest));
        }
    }
    Some((Target { account: None, name: target.into() }, rest))
}

impl Router {
    fn memory(config: &Config) -> Duration { Duration::from_secs_f64((config.reply_memory_hours * 3600.0).clamp(0.0, 1e7)) }

    /// The person wrote to this session, so its answer comes back to the app.
    pub fn note_user_message(&mut self, address: &str, config: &Config) {
        self.partners.insert(address.into(), (Partner::User, Instant::now() + Self::memory(config)));
    }

    /// `sessions`: every live session in every enabled account, the bridge excluded.
    pub fn route(&mut self, msg: &Inbound, sessions: &[Session], config: &Config, own: &str, now: Instant) -> Outcome {
        let Some(src) = msg.from.as_deref() else { return Outcome::Drop("a message without a sender".into()) };
        if src == own { return Outcome::Drop("a message from the bridge itself".into()); }
        let Some(from) = sessions.iter().find(|s| s.address.as_deref() == Some(src)).cloned() else {
            return Outcome::Drop("a message from an unknown session".into());
        };
        let reject = |from: Session, reason: String| Outcome::Reject { from, reason };
        let partner = self.partners.get(src).filter(|p| p.1 > now).map(|p| p.0.clone());
        let addressed = parse_address(&msg.text);
        let to_user = addressed.is_none() && partner == Some(Partner::User);
        if !to_user && !config.is_allowed(&from) {
            let reason = format!("\"{}\" may not use the bridge. Allow it in {}.", from.name, crate::NAME);
            return reject(from, reason);
        }
        if msg.text.len() > config.max_message_bytes {
            return reject(from, format!("the message is larger than {} bytes.", config.max_message_bytes));
        }
        if to_user { return Outcome::ToUser { from, text: msg.text.clone() }; }

        let others = || sessions.iter().filter(|s| s.account != from.account && s.address.is_some());
        let (to, text) = if let Some((target, rest)) = addressed {
            let found: Vec<&Session> = others().filter(|s| s.name == target.name
                && target.account.as_ref().is_none_or(|a| config.label(&s.account).eq_ignore_ascii_case(a))).collect();
            if found.is_empty() { return reject(from.clone(), format!("no live session named \"{}\" in another account.", target.display())); }
            let allowed: Vec<&Session> = found.into_iter().filter(|s| config.is_allowed(s)).collect();
            match allowed[..] {
                [] => return reject(from.clone(), format!("\"{}\" may not use the bridge.", target.display())),
                [one] => (one.clone(), rest),
                _ => {
                    let names: Vec<String> = allowed.iter().map(|s| format!("@{}/{}:", config.label(&s.account), s.name)).collect();
                    return reject(from.clone(), format!("\"{}\" is ambiguous. Use one of: {}.", target.name, names.join(", ")));
                }
            }
        } else {
            let dest = match &partner { Some(Partner::Address(a)) => others().find(|s| s.address.as_ref() == Some(a)).cloned(), _ => None };
            let Some(d) = dest else { return reject(from.clone(), "start the message with \"@Session name:\" to say who it is for.".into()) };
            if !config.is_allowed(&d) { return reject(from.clone(), format!("\"{}\" may no longer use the bridge.", d.name)); }
            (d, msg.text.clone())
        };
        let (until, dest) = (now + Self::memory(config), to.address.clone().unwrap_or_default());
        self.partners.insert(src.into(), (Partner::Address(dest.clone()), until));
        self.partners.insert(dest, (Partner::Address(src.into()), until));
        Outcome::Deliver { to, from, text }
    }
}

/// So many messages a minute from each sender.
#[derive(Default)]
pub struct RateLimiter { hits: HashMap<String, Vec<Instant>> }
impl RateLimiter {
    pub fn allow(&mut self, key: &str, per_minute: usize, now: Instant) -> bool {
        self.hits.retain(|_, v| { v.retain(|t| now.duration_since(*t).as_secs() < 60); !v.is_empty() });
        let v = self.hits.entry(key.into()).or_default();
        if v.len() >= per_minute { return false; }
        v.push(now);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Account;

    fn s(acc: &str, pid: u32, name: &str) -> Session {
        Session { account: acc.into(), pid, name: name.into(), address: Some(format!("/s/{pid}.sock")), ..Default::default() }
    }
    fn config(list: &[(&str, &str, &[&str])]) -> Config {
        Config { accounts: list.iter().map(|(d, l, a)| Account { sessions_dir: d.into(), label: (*l).into(),
            allowed_sessions: a.iter().map(|x| (*x).to_string()).collect(), enabled: true }).collect(), ..Default::default() }
    }
    fn msg(pid: u32, text: &str) -> Inbound { Inbound { from: Some(format!("/s/{pid}.sock")), text: text.into(), hop_chain: None } }
    fn route(r: &mut Router, m: Inbound, c: &Config, all: &[Session]) -> Outcome { r.route(&m, all, c, "/s/99.sock", Instant::now()) }

    #[test]
    fn delivers_and_remembers_the_partner() {
        let (a, b) = (s("A", 10, "Alice"), s("B", 20, "Bob"));
        let c = config(&[("A", "work", &["Alice"]), ("B", "personal", &["Bob"])]);
        let all = [a.clone(), b.clone()];
        let mut r = Router::default();
        assert_eq!(route(&mut r, msg(10, "@Bob: hello"), &c, &all), Outcome::Deliver { to: b.clone(), from: a.clone(), text: "hello".into() });
        assert_eq!(route(&mut r, msg(20, "hi back"), &c, &all), Outcome::Deliver { to: a.clone(), from: b.clone(), text: "hi back".into() });
        // The memory runs out.
        let late = r.route(&msg(20, "late"), &all, &c, "/s/99.sock", Instant::now() + Duration::from_secs(25 * 3600));
        assert!(matches!(late, Outcome::Reject { .. }));
        assert!(matches!(route(&mut r, msg(77, "@Bob: x"), &c, &all), Outcome::Drop(_)));
        assert!(matches!(route(&mut r, msg(99, "@Bob: x"), &c, &all), Outcome::Drop(_)));
    }

    #[test]
    fn both_sides_must_be_allowed_and_in_different_accounts() {
        let all = [s("A", 10, "Alice"), s("A", 11, "Carol"), s("B", 20, "Bob")];
        for c in [config(&[("A", "w", &["Alice"]), ("B", "p", &[])]), config(&[("A", "w", &[]), ("B", "p", &["Bob"])])] {
            assert!(matches!(route(&mut Router::default(), msg(10, "@Bob: hi"), &c, &all), Outcome::Reject { .. }));
        }
        let c = config(&[("A", "w", &["Alice", "Carol"]), ("B", "p", &["Bob"])]);
        assert!(matches!(route(&mut Router::default(), msg(10, "@Carol: hi"), &c, &all), Outcome::Reject { .. }));
    }

    #[test]
    fn same_names_need_the_account() {
        let all = [s("A", 10, "Alice"), s("B", 20, "Bob"), s("C", 30, "Bob")];
        let c = config(&[("A", "work", &["Alice"]), ("B", "personal", &["Bob"]), ("C", "client", &["Bob"])]);
        let mut r = Router::default();
        assert!(matches!(route(&mut r, msg(10, "@Bob: x"), &c, &all), Outcome::Reject { reason, .. } if reason.contains("ambiguous")));
        assert!(matches!(route(&mut r, msg(10, "@Client/Bob: x"), &c, &all), Outcome::Deliver { to, .. } if to.pid == 30));
    }

    #[test]
    fn answers_to_the_person_need_no_permission() {
        let all = [s("A", 10, "Alice"), s("B", 20, "Bob")];
        let c = config(&[("A", "w", &[]), ("B", "p", &[])]);
        let mut r = Router::default();
        r.note_user_message("/s/10.sock", &c);
        assert!(matches!(route(&mut r, msg(10, "done"), &c, &all), Outcome::ToUser { .. }));
        assert!(matches!(route(&mut r, msg(10, "@Bob: psst"), &c, &all), Outcome::Reject { .. }));
    }

    #[test]
    fn addresses_and_limits() {
        assert_eq!(parse_address("@Test ponte: ciao").unwrap().0, Target { account: None, name: "Test ponte".into() });
        assert_eq!(parse_address("@personal/Test ponte:\nciao").unwrap().1, "ciao");
        assert!(parse_address("no address").is_none());
        let (mut l, t) = (RateLimiter::default(), Instant::now());
        assert!(l.allow("a", 2, t) && l.allow("a", 2, t) && !l.allow("a", 2, t) && l.allow("a", 2, t + Duration::from_secs(61)));
    }
}
