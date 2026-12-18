//! The whole bridge between two pretend accounts, over real sockets or pipes.
use bridge_core::{bridge::{Bridge, Status}, config::{Account, Config}, files, message, platform, registry, wire};
use serde_json::json;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::{mpsc, Arc};
use std::time::Duration;

struct Fake { child: Child, address: String, inbox: mpsc::Receiver<message::Inbound>, _l: wire::Listener }
impl Drop for Fake { fn drop(&mut self) { let _ = self.child.kill(); let _ = self.child.wait(); } }

/// A live process with a session record and an inbox of its own.
fn session(dir: &Path, sockets: &Path, name: &str) -> Fake {
    let mut c = if cfg!(windows) { let mut c = Command::new("ping"); c.args(["-n", "60", "127.0.0.1"]); c } else { let mut c = Command::new("sleep"); c.arg("60"); c };
    let child = c.stdout(Stdio::null()).spawn().unwrap();
    let pid = child.id();
    let address = if cfg!(windows) { wire::own_address(sockets) } else { sockets.join(format!("{pid}.sock")).display().to_string() };
    let token = format!("token-{pid}");
    let (tx, inbox) = mpsc::channel();
    let tx = std::sync::Mutex::new(tx);
    let l = wire::Listener::start(&address, cfg!(windows).then(|| token.clone()), 1 << 20, move |line| if let Some(m) = message::parse(&line) { let _ = tx.lock().unwrap().send(m); }).unwrap();
    std::fs::write(registry::key_file(dir, pid, &address), json!({"peerToken": token}).to_string()).unwrap();
    files::write_json(&dir.join(format!("{pid}.json")), &json!({"pid": pid, "sessionId": name, "cwd": "/", "procStart": platform::proc_start(pid), "version": "9.9.9",
        "peerProtocol": 1, "messagingSocketPath": address, "name": name, "status": "idle", "kind": "interactive", "pidDomain": "test", "updatedAt": 1})).unwrap();
    Fake { child, address, inbox, _l: l }
}

#[test]
fn passes_messages_between_accounts() {
    let t = tempfile::tempdir().unwrap();
    // Nothing of the person's own settings is touched.
    for v in ["XDG_CONFIG_HOME", "XDG_CACHE_HOME", "APPDATA", "LOCALAPPDATA"] { std::env::set_var(v, t.path().join("settings")); }
    let (a, b, s) = (t.path().join("a"), t.path().join("b"), t.path().join("s"));
    for d in [&a, &b, &s] { std::fs::create_dir(d).unwrap(); }
    let (alice, bob, carol) = (session(&a, &s, "Alice"), session(&b, &s, "Bob"), session(&b, &s, "Carol"));
    let account = |d: &Path, l: &str, n: &str| Account { sessions_dir: d.into(), label: l.into(), allowed_sessions: vec![n.into()], enabled: true };
    let config = Config { accounts: vec![account(&a, "Work", "Alice"), account(&b, "Personal", "Bob")], ..Default::default() };
    let bridge: Arc<Bridge> = Bridge::start(config, |_| {});
    for _ in 0..100 { if bridge.snapshot().status == Status::Running { break; } std::thread::sleep(Duration::from_millis(50)); }
    let snap = bridge.snapshot();
    assert_eq!(snap.status, Status::Running, "{:?}", snap.events);
    assert_eq!(bridge.config().trusted_versions, ["9.9.9"]);

    // The bridge shows up in both accounts with an address and a key.
    let me = std::process::id();
    let record = files::read_json(&a.join(format!("{me}.json"))).unwrap();
    assert!(b.join(format!("{me}.json")).exists());
    let hub = record["messagingSocketPath"].as_str().unwrap().to_owned();
    let key = files::read_json(&registry::key_file(&a, me, &hub)).unwrap()["peerToken"].as_str().unwrap().to_owned();
    let say = |from: &Fake, name: &str, text: &str| wire::send(&hub, Some(&key), &message::envelope(&from.address, name, text, None)).unwrap();
    let wait = Duration::from_secs(5);

    say(&alice, "Alice", "@Bob: hello");
    assert_eq!(bob.inbox.recv_timeout(wait).unwrap().text, "[from \"Alice\" in Work] hello");
    say(&bob, "Bob", "hi back");
    assert_eq!(alice.inbox.recv_timeout(wait).unwrap().text, "[from \"Bob\" in Personal] hi back");
    say(&alice, "Alice", "@Carol: psst");
    assert!(alice.inbox.recv_timeout(wait).unwrap().text.contains("Not delivered: \"Carol\" may not use the bridge."));
    assert!(carol.inbox.try_recv().is_err());

    // A message from the person, and the answer, need no permission.
    bridge.send_from_user(&b, carol.child.id(), "status?").unwrap();
    assert!(carol.inbox.recv_timeout(wait).unwrap().text.starts_with("[from the user, via Claude Bridge] status?"));
    say(&carol, "Carol", "all good");
    for _ in 0..100 { if !bridge.snapshot().inbox.is_empty() { break; } std::thread::sleep(Duration::from_millis(50)); }
    assert_eq!(bridge.snapshot().inbox[0].text, "all good");

    bridge.stop();
    for d in [&a, &b] { assert!(!std::fs::read_dir(d).unwrap().flatten().any(|f| f.file_name().to_string_lossy().starts_with(&format!("{me}.")))); }
    assert!(!wire::probe(&hub));
}
