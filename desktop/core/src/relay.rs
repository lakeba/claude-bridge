//! The relay between paired computers (Mac: Relay/RelayCrypto.swift, RelayClient.swift).
//! Everything is locked here before it is sent: the relay sees public keys, names, sizes and times.
#[cfg(not(windows))]
use crate::{files, platform};
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::Aes256Gcm;
use base64::engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD};
use base64::Engine;
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha2::Sha256;
use std::io::Read;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use x25519_dalek::{PublicKey, StaticSecret};

type Done<T = ()> = Result<T, String>;
pub type Key = [u8; 32];

pub fn random<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    getrandom::getrandom(&mut b).expect("the system has no random numbers");
    b
}

// MARK: Keys kept on this computer

/// Linux: a file only this user can read, as Claude Code keeps its own sign-in there.
#[cfg(not(windows))]
mod store {
    use super::*;
    fn path() -> std::path::PathBuf { platform::app_dir().join("relay-keys.json") }
    static LOCK: Mutex<()> = Mutex::new(());
    pub fn read(name: &str) -> Done<Option<String>> {
        if !path().exists() { return Ok(None); }
        match files::read_json(&path()) { Some(Value::Object(o)) => Ok(o.get(name).and_then(Value::as_str).map(str::to_owned)), _ => Err("The file with this computer's pairing keys can't be read.".into()) }
    }
    pub fn write(name: &str, value: Option<&str>) -> Done {
        let _one = LOCK.lock();
        let mut o = files::read_object(&path());
        match value { Some(v) => { o.insert(name.into(), json!(v)); } None => { o.remove(name); } }
        files::write_atomic(&path(), Value::Object(o).to_string().as_bytes(), true).map_err(|e| format!("The pairing keys couldn't be saved: {e}"))
    }
}
/// Windows: the Credential Manager.
#[cfg(windows)]
mod store {
    use super::*;
    fn entry(name: &str) -> Done<keyring::Entry> { keyring::Entry::new("Claude Bridge relay", name).map_err(|e| e.to_string()) }
    pub fn read(name: &str) -> Done<Option<String>> { match entry(name)?.get_password() { Ok(v) => Ok(Some(v)), Err(keyring::Error::NoEntry) => Ok(None), Err(e) => Err(format!("The pairing keys can't be read: {e}")) } }
    pub fn write(name: &str, value: Option<&str>) -> Done {
        match value { Some(v) => entry(name)?.set_password(v), None => entry(name)?.delete_credential() }
            .or_else(|e| if matches!(e, keyring::Error::NoEntry) { Ok(()) } else { Err(format!("The pairing keys couldn't be saved: {e}")) })
    }
}

fn key(s: &str) -> Option<Key> { B64.decode(s).ok()?.try_into().ok() }
pub fn read_pair_key(pair: &str) -> Option<Key> { store::read(&format!("pair-{pair}")).ok()?.as_deref().and_then(key) }
pub fn write_pair_key(pair: &str, k: Option<&Key>) -> Done { store::write(&format!("pair-{pair}"), k.map(|k| B64.encode(k)).as_deref()) }

/// This computer's long-lived key.
pub fn identity() -> Done<StaticSecret> {
    if let Some(k) = store::read("identity-key")?.as_deref().and_then(key) { return Ok(k.into()); }
    let k = random::<32>();
    store::write("identity-key", Some(&B64.encode(k)))?;
    Ok(k.into())
}

// MARK: Cryptography, byte for byte as on the Mac

pub fn public(k: &StaticSecret) -> String { B64.encode(PublicKey::from(k).as_bytes()) }

fn mac(key: &[u8], data: &[u8]) -> Hmac<Sha256> {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(key).expect("HMAC takes any key");
    m.update(data);
    m
}

/// Proves to the inviter that the claimer holds the link's secret.
pub fn proof(secret: &[u8], claimer_key: &str) -> String { B64.encode(mac(secret, claimer_key.as_bytes()).finalize().into_bytes()) }
pub fn check_proof(p: &str, secret: &[u8], claimer_key: &str) -> bool { B64.decode(p).is_ok_and(|p| mac(secret, claimer_key.as_bytes()).verify_slice(&p).is_ok()) }

/// The key both derive: their X25519 agreement, salted with the link's secret, which the relay
/// never sees, and bound to both public keys.
pub fn pair_key(mine: &StaticSecret, theirs: &str, secret: &[u8]) -> Done<Key> {
    let t = key(theirs).ok_or("A key from the other computer couldn't be read.")?;
    let shared = mine.diffie_hellman(&PublicKey::from(t));
    if !shared.was_contributory() { return Err("A key from the other computer isn't valid.".into()); }
    let mut keys = [public(mine), theirs.to_owned()];
    keys.sort();
    let mut out = [0u8; 32];
    hkdf::Hkdf::<Sha256>::new(Some(secret), shared.as_bytes()).expand(format!("claude-bridge pair v1|{}", keys.join("|")).as_bytes(), &mut out).map_err(|e| e.to_string())?;
    Ok(out)
}

/// The six digits both see the same only if both derived the same key.
pub fn pairing_code(k: &Key) -> String {
    let m = mac(k, b"pairing code").finalize().into_bytes();
    format!("{:06}", u32::from_be_bytes([m[0], m[1], m[2], m[3]]) % 1_000_000)
}

pub fn seal(data: &[u8], k: &Key, context: &str) -> Done<Vec<u8>> {
    let nonce = random::<12>();
    let mut out = nonce.to_vec();
    out.extend(Aes256Gcm::new(k.into()).encrypt(&nonce.into(), Payload { msg: data, aad: context.as_bytes() }).map_err(|_| "Encryption failed.")?);
    Ok(out)
}
pub fn open(data: &[u8], k: &Key, context: &str) -> Done<Vec<u8>> {
    if data.len() < 28 { return Err("The relay sent something unexpected.".into()); }
    let nonce: [u8; 12] = data[..12].try_into().map_err(|_| "bad length")?;
    Aes256Gcm::new(k.into()).decrypt(&nonce.into(), Payload { msg: &data[12..], aad: context.as_bytes() }).map_err(|_| "It couldn't be unlocked with this pair's key.".into())
}

pub fn b64(data: &[u8]) -> String { B64.encode(data) }
pub fn unb64(s: &str) -> Option<Vec<u8>> { B64.decode(s).ok() }

/// `<page>#<id>.<secret>`
pub fn link(page: &str, id: &str, secret: &[u8]) -> String { format!("{page}#{id}.{}", URL_SAFE_NO_PAD.encode(secret)) }
/// Reads such a link, or `claudebridge://pair/<id>#<secret>`.
pub fn read_link(s: &str) -> Option<(String, Vec<u8>)> {
    let (before, frag) = s.trim().split_once('#')?;
    let (id, secret) = match before.strip_prefix("claudebridge://pair/") { Some(id) => (id, frag), None => frag.split_once('.')? };
    let ok = !id.is_empty() && id.len() < 64 && id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b));
    let secret = URL_SAFE_NO_PAD.decode(secret.trim_end_matches('=')).ok()?;
    (ok && secret.len() == 32).then(|| (id.to_owned(), secret))
}
pub fn new_invite_id() -> String { URL_SAFE_NO_PAD.encode(random::<9>()) }

// MARK: The service

pub struct Client { base: String, anon: String, http: ureq::Agent, login: Mutex<Option<Login>> }
#[derive(Clone)]
struct Login { token: String, until: Instant, id: String }

pub struct Incoming { pub pair: String, pub sender: String, pub body: String }

fn failed(e: ureq::Error) -> String {
    match e {
        ureq::Error::Status(404, _) => "Not found on the relay.".into(),
        ureq::Error::Status(c, r) => format!("The relay answered {c}: {}", r.into_string().unwrap_or_default().chars().take(200).collect::<String>()),
        ureq::Error::Transport(_) => "The relay can't be reached. Check your internet connection.".into(),
    }
}

impl Client {
    pub fn new(base: &str, anon: &str) -> Done<Client> {
        let b = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(15)).timeout(Duration::from_secs(120)).https_only(base.starts_with("https://"));
        #[cfg(windows)]
        let b = b.tls_connector(std::sync::Arc::new(native_tls::TlsConnector::new().map_err(|e| e.to_string())?));
        Ok(Client { base: base.trim_end_matches('/').into(), anon: anon.into(), http: b.build(), login: Mutex::new(None) })
    }

    /// One sign-in at a time: two first ones would make this computer two devices.
    fn login(&self) -> Done<Login> {
        let mut l = self.login.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(l) = l.as_ref().filter(|l| l.until > Instant::now() + Duration::from_secs(60)) { return Ok(l.clone()); }
        #[allow(clippy::result_large_err)]
        let auth = |path: &str, body: Value| self.http.post(&format!("{}/auth/v1/{path}", self.base)).set("apikey", &self.anon).send_json(body);
        let answer = match store::read("refresh-token")? {
            Some(t) => match auth("token?grant_type=refresh_token", json!({"refresh_token": t})) {
                // Only when the relay says this sign-in is no good: offline must not make a new device.
                Err(ureq::Error::Status(400..=403, _)) => auth("signup", json!({})),
                other => other,
            },
            None => auth("signup", json!({})),
        };
        let o: Value = answer.map_err(failed)?.into_json().map_err(|_| "The relay sent something unexpected.")?;
        let (Some(token), Some(refresh), Some(id)) = (o["access_token"].as_str(), o["refresh_token"].as_str(), o["user"]["id"].as_str()) else { return Err("The relay sent something unexpected.".into()) };
        store::write("refresh-token", Some(refresh))?;
        let new = Login { token: token.into(), until: Instant::now() + Duration::from_secs(o["expires_in"].as_u64().unwrap_or(3600)), id: id.into() };
        *l = Some(new.clone());
        Ok(new)
    }
    pub fn device_id(&self) -> Done<String> { Ok(self.login()?.id) }

    fn request(&self, method: &str, path: &str, query: &[(&str, &str)]) -> Done<ureq::Request> {
        let l = self.login()?;
        Ok(query.iter().fold(self.http.request(method, &format!("{}/{path}", self.base)), |r, (k, v)| r.query(k, v)).set("apikey", &self.anon).set("Authorization", &format!("Bearer {}", l.token)))
    }
    fn rest(&self, method: &str, path: &str, query: &[(&str, &str)], body: Option<Value>, prefer: Option<&str>) -> Done<Value> {
        let mut r = self.request(method, &format!("rest/v1/{path}"), query)?;
        if let Some(p) = prefer { r = r.set("Prefer", p); }
        let text = match body { Some(b) => r.send_json(b), None => r.call() }.map_err(failed)?.into_string().map_err(|e| e.to_string())?;
        if text.trim().is_empty() { Ok(Value::Null) } else { serde_json::from_str(&text).map_err(|_| "The relay sent something unexpected.".into()) }
    }
    pub fn rpc(&self, name: &str, args: Value) -> Done<Value> { self.rest("POST", &format!("rpc/{name}"), &[], Some(args), None) }

    pub fn register(&self, name: &str, public_key: &str, version: &str) -> Done {
        let now = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
        self.rest("POST", "relay_devices", &[("on_conflict", "id")], Some(json!({"id": self.device_id()?, "name": name, "public_key": public_key, "app_version": version, "last_seen": now})),
                  Some("resolution=merge-duplicates")).map(drop)
    }
    pub fn peers(&self) -> Done<Vec<Value>> { Ok(self.rest("GET", "relay_devices", &[("select", "id,name,last_seen")], None, None)?.as_array().cloned().unwrap_or_default()) }

    pub fn create_invite(&self, id: &str, name: &str, public_key: &str, expires: chrono::DateTime<chrono::Utc>) -> Done {
        self.rest("POST", "invites", &[], Some(json!({"id": id, "inviter_name": name, "inviter_key": public_key, "expires_at": expires.to_rfc3339()})), None).map(drop)
    }
    pub fn invite(&self, id: &str) -> Done<Value> { Ok(self.rest("GET", "invites", &[("id", &format!("eq.{id}"))], None, None)?[0].clone()) }
    pub fn set_invite(&self, id: &str, status: &str) -> Done { self.rest("PATCH", "invites", &[("id", &format!("eq.{id}"))], Some(json!({"status": status})), None).map(drop) }
    pub fn delete_invite(&self, id: &str) -> Done { self.rest("DELETE", "invites", &[("id", &format!("eq.{id}"))], None, None).map(drop) }

    pub fn pairs(&self) -> Done<Vec<String>> {
        Ok(self.rest("GET", "pairs", &[("revoked_at", "is.null")], None, None)?.as_array().ok_or("The relay sent something unexpected.")?.iter().filter_map(|p| p["id"].as_str().map(str::to_owned)).collect())
    }
    pub fn revoke(&self, pair: &str) -> Done { self.rest("PATCH", "pairs", &[("id", &format!("eq.{pair}"))], Some(json!({"revoked_at": chrono::Utc::now().to_rfc3339()})), None).map(drop) }

    pub fn send(&self, pair: &str, to: &str, body: &str) -> Done { self.rest("POST", "messages", &[], Some(json!({"pair_id": pair, "recipient": to, "body": body})), None).map(drop) }
    /// New messages for this device, oldest first; they are deleted once read.
    pub fn receive(&self) -> Done<Vec<Incoming>> {
        let me = format!("eq.{}", self.device_id()?);
        let rows = self.rest("GET", "messages", &[("recipient", &me), ("order", "id")], None, None)?;
        let rows = rows.as_array().cloned().unwrap_or_default();
        if let Some(last) = rows.last().and_then(|r| r["id"].as_i64()) { let _ = self.rest("DELETE", "messages", &[("recipient", &me), ("id", &format!("lte.{last}"))], None, None); }
        Ok(rows.iter().filter_map(|r| Some(Incoming { pair: r["pair_id"].as_str()?.into(), sender: r["sender"].as_str()?.into(), body: r["body"].as_str()?.into() })).collect())
    }

    pub fn upload(&self, path: &str, data: &[u8]) -> Done {
        self.request("POST", &format!("storage/v1/object/transfers/{path}"), &[])?.set("Content-Type", "application/octet-stream").send_bytes(data).map(drop).map_err(failed)
    }
    pub fn download(&self, path: &str) -> Done<Vec<u8>> {
        let mut out = vec![];
        self.request("GET", &format!("storage/v1/object/transfers/{path}"), &[])?.call().map_err(failed)?.into_reader().take(16 << 20).read_to_end(&mut out).map_err(|e| format!("The download stopped: {e}"))?;
        Ok(out)
    }
    pub fn remove_files(&self, paths: &[String]) -> Done { self.request("DELETE", "storage/v1/object/transfers", &[])?.send_json(json!({"prefixes": paths})).map(drop).map_err(failed) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Made with the Mac app's code (CryptoKit), so both ends keep speaking the same language.
    #[test]
    fn matches_the_mac() {
        let (a, b) = (StaticSecret::from([1u8; 32]), StaticSecret::from([2u8; 32]));
        let secret = [3u8; 32];
        let k = pair_key(&a, &public(&b), &secret).unwrap();
        assert_eq!(k, pair_key(&b, &public(&a), &secret).unwrap());
        assert_eq!(B64.encode(k), "cNU3rKa9jnTfkMgtpv/3zqquIIZBr1zxKQp5KXBUWZw=");
        assert_eq!(pairing_code(&k), "233802");
        assert_eq!(proof(&secret, "KEY"), "+ZE8POm4Aut+107HCWrSwGuJurk/05z3i2NT12xHquc=");
        assert!(check_proof(&proof(&secret, "KEY"), &secret, "KEY") && !check_proof(&proof(&secret, "KEY"), &secret, "OTHER"));
        assert_eq!(open(&B64.decode("U0dqBsHuum8VQUBie5LeEeH26heu3Wie0Q4hLlHgrAE6").unwrap(), &k, "t1/0").unwrap(), b"hello");
        assert!(open(&seal(b"x", &k, "t1/0").unwrap(), &k, "t1/1").is_err());
    }

    #[test]
    fn links() {
        let s = random::<32>();
        let id = new_invite_id();
        assert_eq!(read_link(&link("https://x.example/pair/", &id, &s)), Some((id.clone(), s.to_vec())));
        assert_eq!(read_link(&format!("claudebridge://pair/{id}#{}", URL_SAFE_NO_PAD.encode(s))), Some((id, s.to_vec())));
        for bad in ["", "https://x#a", "https://x#a/b.AAAA", "claudebridge://pair/#x"] { assert_eq!(read_link(bad), None); }
    }
}
