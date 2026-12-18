//! Pairing with other computers and bringing sessions between them (Mac: RelayService.swift,
//! Relay/PairedMacs.swift). Speaks the Mac app's messages, so Macs and PCs can pair.
use crate::bridge::Bridge;
use crate::package::{self, ProjectInfo, Source};
use crate::profiles::{self, Profile};
use crate::relay::{self, Client, Key};
use crate::sessions::{self, Candidate};
use crate::{files, platform};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

type Done<T = ()> = Result<T, String>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Paired {
    #[serde(rename = "pairID")] pub pair_id: String,
    #[serde(rename = "peerID")] pub peer_id: String,
    pub peer_name: String,
    /// The other computer may bring sessions from this one without asking here.
    pub allow_peer_to_bring: bool,
}
fn paired_file() -> std::path::PathBuf { platform::app_dir().join("paired-computers.json") }
pub fn load_paired() -> Vec<Paired> { files::read_json(&paired_file()).and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default() }
fn save_paired(p: &[Paired]) -> Done { files::write_json(&paired_file(), &p).map_err(|e| format!("The paired computers couldn't be saved: {e}")) }

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct RemoteSession {
    pub cli_session_id: String, pub title: String, pub cwd: String, pub profile: String, pub state: String,
    /// Seconds since 2001, as Swift writes dates.
    pub last_activity: f64,
    pub remote_control: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct Message {
    kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")] transfer: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")] session: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")] text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")] items: Option<Vec<RemoteSession>>,
    #[serde(default, skip_serializing_if = "Option::is_none")] project: Option<ProjectInfo>,
    #[serde(default, skip_serializing_if = "Option::is_none")] include_project: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")] include_secrets: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")] stop_original: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")] pieces: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")] size: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")] tokens: Option<u64>,
}
fn message(kind: &str) -> Message { Message { kind: kind.into(), ..Default::default() } }

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase", tag = "step")]
pub enum Invite {
    #[default] None,
    Waiting { link: String },
    AskAllow { name: String },
    ShowCode { code: String, name: String },
    Done { name: String },
    Failed { why: String },
}
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase", tag = "step")]
pub enum Join {
    #[default] None,
    #[serde(rename_all = "camelCase")] EnterCode { name: String, tries_left: u32 },
    Pairing { name: String },
    Done { name: String },
    Failed { why: String },
}

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Transfer { pub id: String, pub title: String, pub peer: String, pub steps: Vec<String>, pub current: Option<String>, pub error: Option<String>, pub finished: bool }

#[derive(Debug, Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct View {
    pub available: bool,
    pub name: String,
    pub paired: Vec<Paired>,
    /// Peers seen in the last 90 seconds.
    pub online: Vec<String>,
    pub sessions: HashMap<String, Vec<RemoteSession>>,
    pub projects: HashMap<String, ProjectInfo>,
    pub invite: Invite,
    pub join: Join,
    pub transfers: Vec<Transfer>,
    pub problem: Option<String>,
}

struct Pending { id: String, secret: Vec<u8>, expires: chrono::DateTime<chrono::Utc>, claimer: Option<(String, String, Key)> }
struct Joining { id: String, inviter: String, name: String, key: Key }
struct Job { pair: String, dest: String, profile: String }

#[derive(Default)]
struct State { view: View, pending: Option<Pending>, joining: Option<Joining>, jobs: HashMap<String, Job>, presence: Option<Instant> }

/// Gets a title and text when there is something to tell the person.
type OnChange = Box<dyn Fn(Option<(String, String)>) + Send + Sync>;

pub struct Pairing { client: Option<Client>, page: String, version: String, bridge: Arc<Bridge>, state: Mutex<State>, on_change: OnChange }

pub struct Bring { pub pair: String, pub session: String, pub include_project: bool, pub include_secrets: bool, pub stop_original: bool, pub dest: String, pub profile: String }

pub fn computer_name() -> String {
    let n = std::env::var("COMPUTERNAME").ok().or_else(|| std::fs::read_to_string("/etc/hostname").ok()).unwrap_or_default();
    if n.trim().is_empty() { "This computer".into() } else { n.trim().chars().take(60).collect() }
}

fn megabytes(n: usize) -> String { if n < 1_000_000 { format!("{} KB", n.div_ceil(1000)) } else { format!("{:.1} MB", n as f64 / 1e6) } }
const PIECE: usize = 4 * 1024 * 1024;

impl Pairing {
    /// `on_change` gets a title and text when there is something to tell the person.
    pub fn start(url: &str, anon_key: &str, page: &str, version: &str, bridge: Arc<Bridge>, on_change: impl Fn(Option<(String, String)>) + Send + Sync + 'static) -> Arc<Pairing> {
        let client = if url.is_empty() || anon_key.is_empty() { None } else { Client::new(url, anon_key).ok() };
        let view = View { available: client.is_some(), name: computer_name(), paired: load_paired(), ..Default::default() };
        let p = Arc::new(Pairing { client, page: page.into(), version: version.into(), bridge, state: Mutex::new(State { view, ..Default::default() }), on_change: Box::new(on_change) });
        let weak = Arc::downgrade(&p);
        std::thread::spawn(move || while let Some(p) = weak.upgrade() {
            let quick = p.tick();
            drop(p);
            std::thread::sleep(Duration::from_secs(if quick { 2 } else { 5 }));
        });
        p
    }

    fn lock(&self) -> MutexGuard<'_, State> { self.state.lock().unwrap_or_else(|e| e.into_inner()) }
    pub fn view(&self) -> View { self.lock().view.clone() }
    fn edit(&self, f: impl FnOnce(&mut State)) { f(&mut self.lock()); (self.on_change)(None); }
    fn tell(&self, title: String, text: String) { (self.on_change)(Some((title, text))); }
    fn client(&self) -> Done<&Client> { self.client.as_ref().ok_or_else(|| "Pairing isn't set up in this build.".into()) }
    fn register(&self) -> Done { self.client()?.register(&computer_name(), &relay::public(&relay::identity()?), &self.version) }

    /// Nothing goes to the relay until the person pairs: no pairs and no invite, no calls.
    fn tick(self: &Arc<Self>) -> bool {
        let (active, busy, due) = {
            let s = self.lock();
            let busy = s.pending.is_some() || s.joining.is_some() || s.view.transfers.iter().any(|t| !t.finished);
            (self.client.is_some() && (busy || !s.view.paired.is_empty()), busy, s.presence.is_none_or(|p| p.elapsed().as_secs() > 30))
        };
        if !active { return false; }
        let problem = self.work(due).err();
        if self.lock().view.problem != problem { self.edit(|s| s.view.problem = problem); }
        busy
    }

    fn work(self: &Arc<Self>, due: bool) -> Done {
        let c = self.client()?;
        if due {
            self.lock().presence = Some(Instant::now());
            self.register()?;
            self.sync(c)?;
        }
        self.check_invite(c)?;
        if self.lock().view.paired.is_empty() { return Ok(()); }
        for m in c.receive()? {
            let Some(p) = self.lock().view.paired.iter().find(|p| p.pair_id == m.pair && p.peer_id == m.sender).cloned() else { continue };
            let opened = relay::read_pair_key(&p.pair_id).zip(relay::unb64(&m.body)).and_then(|(k, b)| relay::open(&b, &k, &format!("message|{}", m.sender)).ok());
            if let Some(msg) = opened.and_then(|b| serde_json::from_slice::<Message>(&b).ok()) { self.handle(&p, msg); }
        }
        Ok(())
    }

    /// Drops pairs the other computer ended, and sees who is online.
    fn sync(&self, c: &Client) -> Done {
        if self.lock().view.paired.is_empty() { return Ok(()); }
        let live = c.pairs()?;
        let peers = c.peers()?;
        let online = peers.iter().filter(|p| p["last_seen"].as_str().and_then(|t| t.parse::<chrono::DateTime<chrono::Utc>>().ok()).is_some_and(|t| (chrono::Utc::now() - t).num_seconds() < 90))
            .filter_map(|p| p["id"].as_str().map(str::to_owned)).collect();
        let ended: Vec<String> = self.lock().view.paired.iter().map(|p| p.pair_id.clone()).filter(|p| !live.contains(p)).collect();
        for p in &ended { self.forget(p)?; }
        self.edit(|s| s.view.online = online);
        Ok(())
    }

    fn forget(&self, pair: &str) -> Done {
        relay::write_pair_key(pair, None)?;
        let left: Vec<Paired> = self.lock().view.paired.iter().filter(|p| p.pair_id != pair).cloned().collect();
        save_paired(&left)?;
        self.edit(|s| { s.view.paired = left; s.view.sessions.remove(pair); });
        Ok(())
    }

    fn add(&self, p: Paired, k: &Key) -> Done {
        relay::write_pair_key(&p.pair_id, Some(k))?;
        let mut all = self.lock().view.paired.clone();
        all.retain(|x| x.pair_id != p.pair_id);
        all.push(p);
        save_paired(&all)?;
        self.edit(|s| { s.view.paired = all; s.presence = None; });
        let _ = self.ask_sessions();
        Ok(())
    }

    // MARK: Inviting (the computer that has the sessions)

    pub fn create_invite(&self) -> Done {
        let c = self.client()?;
        self.register()?;
        let (id, secret, expires) = (relay::new_invite_id(), relay::random::<32>().to_vec(), chrono::Utc::now() + chrono::Duration::minutes(15));
        c.create_invite(&id, &computer_name(), &relay::public(&relay::identity()?), expires)?;
        let link = relay::link(&self.page, &id, &secret);
        self.edit(|s| { s.pending = Some(Pending { id, secret, expires, claimer: None }); s.view.invite = Invite::Waiting { link }; });
        Ok(())
    }

    fn check_invite(&self, c: &Client) -> Done {
        let (id, secret, expires, claimer) = match &self.lock().pending { Some(p) => (p.id.clone(), p.secret.clone(), p.expires, p.claimer.clone()), None => return Ok(()) };
        let end = |i: Invite| self.edit(|s| { s.pending = None; s.view.invite = i; });
        if expires < chrono::Utc::now() { end(Invite::Failed { why: "The invite expired. Make a new one.".into() }); return Ok(()); }
        let row = c.invite(&id)?;
        let s = |k: &str| row[k].as_str().map(str::to_owned);
        match (s("status").as_deref(), claimer) {
            (Some("claimed"), None) => {
                let (Some(key), Some(proof), Some(who)) = (s("claimer_key"), s("proof"), s("claimer")) else { return Ok(()) };
                if !relay::check_proof(&proof, &secret, &key) {
                    end(Invite::Failed { why: "A computer without the link tried to use this invite, so it was cancelled. Make a new one.".into() });
                    return c.set_invite(&id, "burned");
                }
                let k = relay::pair_key(&relay::identity()?, &key, &secret)?;
                let name = s("claimer_name").unwrap_or_else(|| "Another computer".into());
                self.edit(|s| { if let Some(p) = &mut s.pending { p.claimer = Some((who, name.clone(), k)); } s.view.invite = Invite::AskAllow { name: name.clone() }; });
                self.tell(format!("{name} wants to pair"), "Open Claude Bridge to allow it or not.".into());
            }
            (Some("paired"), Some((who, name, k))) => if let Some(pair_id) = s("pair_id") {
                self.add(Paired { pair_id, peer_id: who, peer_name: name.clone(), allow_peer_to_bring: true }, &k)?;
                end(Invite::Done { name });
                let _ = c.delete_invite(&id);
            },
            _ => {}
        }
        Ok(())
    }

    pub fn allow(&self, yes: bool) -> Done {
        let (id, claimer) = match &self.lock().pending { Some(p) => (p.id.clone(), p.claimer.clone()), None => return Ok(()) };
        let Some((_, name, k)) = claimer else { return Ok(()) };
        self.client()?.set_invite(&id, if yes { "allowed" } else { "burned" })?;
        self.edit(|s| if yes { s.view.invite = Invite::ShowCode { code: relay::pairing_code(&k), name }; } else { s.pending = None; s.view.invite = Invite::None; });
        Ok(())
    }

    /// Ends an invite or a join that is open, and clears what they left on the screen.
    pub fn cancel(&self) {
        let (p, j) = { let mut s = self.lock(); (s.pending.take(), s.joining.take()) };
        self.edit(|s| { s.view.invite = Invite::None; s.view.join = Join::None; });
        if let (Some(c), Some(p)) = (&self.client, p) { let _ = c.set_invite(&p.id, "burned"); }
        if let (Some(c), Some(j)) = (&self.client, j) { let _ = c.rpc("burn_invite", serde_json::json!({"invite_id": j.id})); }
    }

    // MARK: Joining (the computer that opens the link)

    pub fn join(&self, link: &str) -> Done {
        let (id, secret) = relay::read_link(link).ok_or("That isn't a pairing link.")?;
        let c = self.client()?;
        self.register()?;
        let expired = "This invite has expired or was already used.";
        let rows = c.rpc("get_invite", serde_json::json!({"invite_id": id}))?;
        let (Some(inviter), Some(their), Some(name)) = (rows[0]["inviter"].as_str(), rows[0]["inviter_key"].as_str(), rows[0]["inviter_name"].as_str()) else { return Err(expired.into()) };
        let me = relay::identity()?;
        let mine = relay::public(&me);
        let key = relay::pair_key(&me, their, &secret)?;
        let claimed = c.rpc("claim_invite", serde_json::json!({"invite_id": id, "key": mine, "name": computer_name(), "proof": relay::proof(&secret, &mine)}))?;
        if claimed != true { return Err(expired.into()); }
        self.edit(|s| { s.joining = Some(Joining { id, inviter: inviter.into(), name: name.into(), key }); s.view.join = Join::EnterCode { name: name.into(), tries_left: 3 }; });
        Ok(())
    }

    /// The six digits the inviter shows.
    pub fn enter_code(&self, code: &str) -> Done {
        let (id, inviter, name, key) = match &self.lock().joining { Some(j) => (j.id.clone(), j.inviter.clone(), j.name.clone(), j.key), None => return Ok(()) };
        let c = self.client()?;
        let args = || serde_json::json!({"invite_id": id});
        if code.trim() != relay::pairing_code(&key) {
            let left = match self.lock().view.join { Join::EnterCode { tries_left, .. } => tries_left - 1, _ => return Ok(()) };
            if left > 0 { self.edit(|s| s.view.join = Join::EnterCode { name: name.clone(), tries_left: left }); return Err(format!("That's not the code on {name}.")); }
            let _ = c.rpc("burn_invite", args());
            self.edit(|s| { s.joining = None; s.view.join = Join::Failed { why: format!("Wrong code three times, so the invite stopped working. Make a new one on {name}.") }; });
            return Ok(());
        }
        self.edit(|s| s.view.join = Join::Pairing { name: name.clone() });
        for _ in 0..60 {
            if let Ok(serde_json::Value::String(pair_id)) = c.rpc("complete_pairing", args()) {
                self.add(Paired { pair_id, peer_id: inviter, peer_name: name.clone(), allow_peer_to_bring: false }, &key)?;
                self.edit(|s| { s.joining = None; s.view.join = Join::Done { name }; });
                return Ok(());
            }
            std::thread::sleep(Duration::from_secs(2));
            if self.lock().joining.is_none() { return Ok(()); } // cancelled
        }
        self.edit(|s| { s.joining = None; s.view.join = Join::Failed { why: format!("{name} didn't finish the pairing. Click Allow there, then try again with a new invite.") }; });
        Ok(())
    }

    pub fn unpair(&self, pair: &str) -> Done { self.client()?.revoke(pair)?; self.forget(pair) }
    pub fn set_allow(&self, pair: &str, on: bool) -> Done {
        let mut all = self.lock().view.paired.clone();
        all.iter_mut().filter(|p| p.pair_id == pair).for_each(|p| p.allow_peer_to_bring = on);
        save_paired(&all)?;
        self.edit(|s| s.view.paired = all);
        Ok(())
    }

    // MARK: Messages

    fn send(&self, to: &Paired, msg: &Message) -> Done {
        let c = self.client()?;
        let k = relay::read_pair_key(&to.pair_id).ok_or_else(|| format!("The key of {} is missing. Unpair and pair again.", to.peer_name))?;
        let body = relay::seal(&serde_json::to_vec(msg).map_err(|e| e.to_string())?, &k, &format!("message|{}", c.device_id()?))?;
        c.send(&to.pair_id, &to.peer_id, &relay::b64(&body))
    }

    pub fn ask_sessions(&self) -> Done { for p in self.view().paired { self.send(&p, &message("list"))?; } Ok(()) }
    pub fn ask_project(&self, pair: &str, session: &str) -> Done { self.send(&self.find(pair)?, &Message { session: Some(session.into()), ..message("info") }) }
    fn find(&self, pair: &str) -> Done<Paired> { self.lock().view.paired.iter().find(|p| p.pair_id == pair).cloned().ok_or_else(|| "That computer isn't paired any more.".into()) }

    fn handle(self: &Arc<Self>, p: &Paired, msg: Message) {
        let transfer = msg.transfer.clone().unwrap_or_default();
        let me = self.clone();
        let p = p.clone();
        match msg.kind.as_str() {
            "list" => { let _ = self.send(&p, &Message { items: Some(self.local_sessions()), ..message("sessions") }); }
            "sessions" => self.edit(|s| { s.view.sessions.insert(p.pair_id, msg.items.unwrap_or_default()); }),
            "info" => if let Some((_, c)) = msg.session.as_deref().and_then(|id| self.local(id)) {
                let project = package::project_info(std::path::Path::new(&c.cwd));
                let _ = self.send(&p, &Message { session: msg.session, project: Some(project), ..message("infoReply") });
            },
            "infoReply" => if let Some((id, i)) = msg.session.zip(msg.project) { self.edit(|s| { s.view.projects.insert(id, i); }); },
            // These take a while: the messages of others must not wait for them.
            "bring" => { std::thread::spawn(move || if let Err(why) = me.send_session(&p, &msg) { let _ = me.send(&p, &Message { transfer: msg.transfer, text: Some(why), ..message("failed") }); }); }
            "ready" => { std::thread::spawn(move || me.receive(&p, &transfer, msg.pieces.unwrap_or(0), msg.size.unwrap_or(0))); }
            "progress" => if let Some(t) = msg.text { self.update(&transfer, |x| x.steps.push(t)); },
            "received" => if let Some(c) = self.client.as_ref().filter(|_| uuid::Uuid::parse_str(&transfer).is_ok()) {
                let _ = c.remove_files(&(0..64).map(|i| format!("{}/{transfer}/{i}", p.pair_id)).collect::<Vec<_>>());
            },
            "failed" => self.update(&transfer, |x| { x.error = Some(msg.text.unwrap_or_else(|| format!("It failed on {}.", p.peer_name))); x.finished = true; x.current = None; }),
            _ => {}
        }
    }

    fn update(&self, id: &str, f: impl FnOnce(&mut Transfer)) { self.edit(|s| if let Some(t) = s.view.transfers.iter_mut().find(|t| t.id == id) { f(t); }); }

    // MARK: This computer's sessions, for the other one

    fn local_all(&self) -> Vec<(Profile, Candidate)> {
        let live = self.bridge.snapshot().sessions;
        profiles::all().into_iter().flat_map(|p| sessions::candidates(&p, &live).into_iter().map(move |c| (p.clone(), c)).collect::<Vec<_>>()).collect()
    }
    fn local(&self, id: &str) -> Option<(Profile, Candidate)> { self.local_all().into_iter().find(|(_, c)| c.id == id) }
    fn local_sessions(&self) -> Vec<RemoteSession> {
        let mut all: Vec<(bool, RemoteSession)> = self.local_all().into_iter().map(|(p, c)| (c.state == "inactive", RemoteSession {
            cli_session_id: c.id, title: c.title, cwd: c.cwd, profile: p.title, state: c.state.into(), last_activity: c.last_activity as f64 / 1000.0 - 978_307_200.0, remote_control: false })).collect();
        all.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.last_activity.total_cmp(&a.1.last_activity)));
        all.into_iter().take(80).map(|x| x.1).collect()
    }

    // MARK: Sending (the computer that has the session)

    fn send_session(&self, p: &Paired, req: &Message) -> Done {
        let (Some(t), Some(id)) = (&req.transfer, &req.session) else { return Ok(()) };
        let name = computer_name();
        // The transfer's id becomes part of a path on the relay.
        if uuid::Uuid::parse_str(t).is_err() { return Err("That request isn't valid.".into()); }
        if !self.find(&p.pair_id)?.allow_peer_to_bring { return Err(format!("{name} doesn't let {} bring sessions without asking. Allow it there under Computers.", p.peer_name)); }
        let progress = |text: String| { let _ = self.send(p, &Message { transfer: Some(t.clone()), text: Some(text), ..message("progress") }); };
        let gone = || format!("That session isn't on {name} any more.");
        // Never cut a reply off: wait until it's idle, up to 30 minutes.
        for i in 0..360 {
            if self.local(id).ok_or_else(gone)?.1.state != "busy" { break; }
            if i == 0 { progress(format!("{name}: waiting until it's idle")); }
            std::thread::sleep(Duration::from_secs(5));
        }
        let (profile, c) = self.local(id).ok_or_else(gone)?;
        if c.state == "busy" { return Err(format!("That session is still working on {name}. Try again later.")); }
        let data = package::pack(&Source { id, title: &c.title, history: &c.history, cwd: std::path::Path::new(&c.cwd), name: &name }, req.include_project.unwrap_or(true), req.include_secrets.unwrap_or(false))
            .map_err(|e| format!("Packing failed on {name}: {e}"))?;
        let pieces: Vec<&[u8]> = data.chunks(PIECE).collect();
        if pieces.len() > 64 { return Err(format!("It is {}, more than can be sent. Bring it without the project.", megabytes(data.len()))); }
        progress(format!("Packed and locked: {}", megabytes(data.len())));
        let (cl, k) = (self.client()?, relay::read_pair_key(&p.pair_id).ok_or("The pair's key is missing.")?);
        for (i, piece) in pieces.iter().enumerate() {
            cl.upload(&format!("{}/{t}/{i}", p.pair_id), &relay::seal(piece, &k, &format!("{t}/{i}"))?).map_err(|e| format!("Upload failed on {name}: {e}"))?;
        }
        // Only now that it is safely on its way.
        let stop = req.stop_original.unwrap_or(true);
        if stop {
            if let Some(pid) = c.pid { sessions::stop(pid); }
            if let Some(r) = &c.record { sessions::archive_later(&profile.id, r); }
            progress(format!("{name}: stopped it there"));
        }
        self.send(p, &Message { transfer: Some(t.clone()), pieces: Some(pieces.len()), size: Some(data.len()), ..message("ready") })?;
        self.tell(format!("\"{}\" is going to {}", c.title, p.peer_name), if stop { "It was stopped here." } else { "The copy here was kept." }.into());
        Ok(())
    }

    // MARK: Receiving (the computer you're at)

    pub fn bring(&self, b: Bring) -> Done {
        let p = self.find(&b.pair)?;
        if !std::path::Path::new(&b.dest).is_absolute() { return Err("Write the whole path of the folder.".into()); }
        let title = self.lock().view.sessions.get(&b.pair).and_then(|l| l.iter().find(|s| s.cli_session_id == b.session)).map(|s| s.title.clone()).ok_or("That session isn't there any more.")?;
        let t = uuid::Uuid::new_v4().to_string();
        self.edit(|s| {
            s.jobs.insert(t.clone(), Job { pair: b.pair, dest: b.dest, profile: b.profile });
            s.view.transfers.insert(0, Transfer { id: t.clone(), title, peer: p.peer_name.clone(), current: Some(format!("Asking {}…", p.peer_name)), ..Default::default() });
        });
        let sent = self.send(&p, &Message { transfer: Some(t.clone()), session: Some(b.session), include_project: Some(b.include_project), include_secrets: Some(b.include_secrets), stop_original: Some(b.stop_original), ..message("bring") });
        if let Err(e) = &sent { self.update(&t, |x| { x.error = Some(e.clone()); x.finished = true; x.current = None; }); }
        sent
    }

    pub fn clear_transfers(&self) { self.edit(|s| s.view.transfers.retain(|t| !t.finished)); }

    fn receive(&self, p: &Paired, t: &str, pieces: usize, size: usize) {
        // Only what was asked for here, and only from the computer it was asked of.
        let job = { let mut s = self.lock(); if s.jobs.get(t).is_some_and(|j| j.pair == p.pair_id) { s.jobs.remove(t) } else { None } };
        let Some(job) = job else { return };
        match self.take(p, t, &job, pieces, size) {
            Ok((title, note)) => {
                let _ = self.send(p, &Message { transfer: Some(t.into()), ..message("received") });
                self.update(t, |x| { x.finished = true; x.current = None; });
                self.tell(format!("\"{title}\" is here"), format!("From {}, {note}.", p.peer_name));
            }
            Err(e) => {
                let _ = self.send(p, &Message { transfer: Some(t.into()), text: Some(format!("It failed on {}: {e}", computer_name())), ..message("failed") });
                self.update(t, |x| { x.error = Some(e); x.finished = true; x.current = None; });
            }
        }
    }

    fn take(&self, p: &Paired, t: &str, job: &Job, pieces: usize, size: usize) -> Done<(String, String)> {
        let c = self.client()?;
        let k = relay::read_pair_key(&p.pair_id).ok_or("The pair's key is missing.")?;
        let profile = profiles::all().into_iter().find(|x| x.id == job.profile).ok_or("That account doesn't exist any more.")?;
        let code = profile.config_dir.clone().ok_or("That account has no Claude Code.")?;
        let mut data = vec![];
        for i in 0..pieces.min(64) {
            self.update(t, |x| x.current = Some(format!("Receiving {} of {}", megabytes(data.len()), megabytes(size))));
            data.extend(relay::open(&c.download(&format!("{}/{t}/{i}", p.pair_id))?, &k, &format!("{t}/{i}"))?);
        }
        if data.len() != size { return Err("Part of it is missing.".into()); }
        self.update(t, |x| { x.steps.push(format!("Received {}, unlocked", megabytes(size))); x.current = Some("Unpacking".into()); });
        let u = package::unpack(&data, std::path::Path::new(&job.dest), &code, &p.peer_name)?;
        let note = if u.note.is_empty() { "without its project".to_owned() } else { u.note };
        self.update(t, |x| x.steps.push(format!("Project {note}")));
        // It is here now: not being able to open it is no failure.
        let shown = sessions::show(&u.manifest.cli_session_id, &u.manifest.title, &u.project.display().to_string(), None, &profile)
            .unwrap_or_else(|e| format!("{e} Continue it with: {} --resume {}", profile.command.as_deref().unwrap_or("claude"), u.manifest.cli_session_id));
        self.update(t, |x| x.steps.push(shown));
        Ok((u.manifest.title, note))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reads_the_macs_messages() {
        let m: Message = serde_json::from_str(r#"{"kind":"sessions","items":[{"cliSessionId":"a","title":"T","cwd":"/x","profile":"Work","state":"running","lastActivity":803000000.5,"remoteControl":false}]}"#).unwrap();
        assert_eq!(m.items.unwrap()[0].title, "T");
        let m: Message = serde_json::from_str(r#"{"kind":"infoReply","session":"a","project":{"isGit":true,"branch":"main","changedFiles":2,"secretFiles":[".env"]},"tokens":5}"#).unwrap();
        assert_eq!(m.project.unwrap().changed_files, 2);
        // Swift leaves out what is nil, and so does this.
        assert_eq!(serde_json::to_string(&message("list")).unwrap(), r#"{"kind":"list"}"#);
    }
}
