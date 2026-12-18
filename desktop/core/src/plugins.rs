//! Plugins of each profile (Mac: Plugins.swift). Reading looks at Claude Code's files; changes
//! only ever go through its own `claude plugin` commands.
use crate::profiles::Profile;
use crate::{files, platform};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Contents {
    pub skills: usize, pub commands: usize, pub agents: usize, pub hooks: usize, pub connectors: usize,
    /// Starts programs by itself: hooks, local connectors, or anything this app doesn't recognise.
    pub runs_code: bool,
    /// May ask for a sign-in or settings.
    pub needs_setup: bool,
    pub dependencies: usize,
}
impl Contents { pub fn asks_first(&self) -> bool { self.runs_code || self.needs_setup || self.dependencies > 0 } }

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Plugin {
    /// `name@marketplace`.
    pub id: String, pub name: String, pub marketplace: String, pub version: String, pub enabled: bool,
    pub last_updated: Option<chrono::DateTime<chrono::Utc>>,
    pub contents: Contents,
    /// What `claude plugin marketplace add` takes; None when another profile can't add it.
    pub source: Option<String>,
    /// Comes with the profile's claude.ai account: it can't be copied or removed here.
    pub from_account: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase", tag = "kind", content = "reason")]
pub enum Move { Copy, Update, Same, Blocked(String) }

pub type Markets = HashMap<String, Option<String>>;

/// None for sources that can't be added by hand with the same meaning.
fn source(raw: &Value) -> Option<String> {
    let d = raw.as_object()?;
    if d.keys().any(|k| !["source", "repo", "url", "path", "ref"].contains(&k.as_str())) { return None; }
    let s = |k: &str| d.get(k).and_then(Value::as_str);
    let reference = |sep: &str| s("ref").map(|r| format!("{sep}{r}")).unwrap_or_default();
    let arg = match s("source")? {
        "github" if !d.contains_key("path") => s("repo")?.to_owned() + &reference("@"),
        "git" if !d.contains_key("path") => s("url")?.to_owned() + &reference("#"),
        "url" if !d.contains_key("ref") => s("url")?.to_owned(),
        "directory" | "file" => s("path").filter(|p| Path::new(p).is_absolute())?.to_owned(),
        _ => return None,
    };
    (!arg.starts_with('-')).then_some(arg)
}

pub fn marketplaces(config_dir: &Path) -> Markets {
    files::read_object(&config_dir.join("plugins/known_marketplaces.json")).iter().map(|(k, v)| (k.clone(), source(&v["source"]))).collect()
}

/// Plugins installed for the whole profile, then those of its claude.ai account.
pub fn list(config_dir: &Path, account_file: Option<&Path>) -> Vec<Plugin> {
    let installed = files::read_object(&config_dir.join("plugins/installed_plugins.json"));
    let settings = files::read_object(&config_dir.join("settings.json"));
    let markets = files::read_object(&config_dir.join("plugins/known_marketplaces.json"));
    let mut out: Vec<Plugin> = installed.get("plugins").and_then(Value::as_object).into_iter().flatten().filter_map(|(id, v)| {
        let entry = v.as_array()?.iter().find(|e| e["scope"] == "user")?;
        let (name, market) = id.rsplit_once('@')?;
        let m = markets.get(market).unwrap_or(&Value::Null);
        Some(Plugin {
            id: id.clone(), name: name.into(), marketplace: market.into(), version: entry["version"].as_str().unwrap_or("unknown").into(),
            enabled: settings.get("enabledPlugins").is_some_and(|e| e[id] == true), last_updated: entry["lastUpdated"].as_str().and_then(|t| t.parse().ok()),
            contents: contents(Path::new(entry["installPath"].as_str().unwrap_or_default()), &market_entry(name, m["installLocation"].as_str())),
            source: source(&m["source"]), from_account: false,
        })
    }).collect();
    out.extend(account_plugins(config_dir, account_file));
    out.sort_by_key(|p| (p.from_account, p.name.to_lowercase(), p.id.clone()));
    out
}

pub fn of(p: &Profile) -> Vec<Plugin> { p.config_dir.as_ref().map(|d| list(d, p.account_file().as_deref())).unwrap_or_default() }

fn account_plugins(config_dir: &Path, account_file: Option<&Path>) -> Vec<Plugin> {
    let Some(file) = account_file.map(files::read_object) else { return vec![] };
    let account = file.get("oauthAccount").unwrap_or(&Value::Null);
    let (Some(org), Some(user)) = (account["organizationUuid"].as_str(), account["accountUuid"].as_str()) else { return vec![] };
    let dir = config_dir.join("plugins/synced").join(format!("{org}_{user}"));
    let mut by_name = BTreeMap::new();
    for item in names(&dir).into_iter().filter(|n| !n.starts_with('.')) {
        let meta = dir.join(format!("{item}.meta.json"));
        if !meta.is_file() { continue; }
        let manifest = files::read_object(&dir.join(&item).join(".claude-plugin/plugin.json"));
        let s = |k: &str| manifest.get(k).and_then(Value::as_str).map(str::to_owned);
        let Some(name) = s("name") else { continue };
        by_name.insert(name.clone(), Plugin {
            id: format!("{name}@claude.ai"), name, version: s("version").unwrap_or_default(), enabled: true, from_account: true,
            marketplace: files::read_object(&meta).get("marketplace_name").and_then(Value::as_str).unwrap_or("claude.ai").into(),
            contents: contents(&dir.join(&item), &Map::new()), ..Default::default()
        });
    }
    by_name.into_values().collect()
}

fn names(dir: &Path) -> Vec<String> { std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect() }

fn market_entry(name: &str, location: Option<&str>) -> Map<String, Value> {
    let Some(l) = location else { return Map::new() };
    let file = if l.ends_with(".json") { PathBuf::from(l) } else { Path::new(l).join(".claude-plugin/marketplace.json") };
    files::read_object(&file).get("plugins").and_then(Value::as_array).into_iter().flatten().find(|p| p["name"] == name).and_then(Value::as_object).cloned().unwrap_or_default()
}

/// Keys that only describe a plugin, or are counted below.
const DESCRIBING: [&str; 24] = ["$schema", "name", "version", "description", "author", "homepage", "repository", "license", "keywords", "displayName",
    "category", "tags", "source", "strict", "skills", "commands", "agents", "outputStyles", "hooks", "mcpServers", "userConfig", "dependencies", "icon", "relevance"];
const PLAIN_FOLDERS: [&str; 16] = ["skills", "commands", "agents", "hooks", "output-styles", "docs", "assets", "references", "images", "examples", "tests",
    "evals", "scripts", "themes", "src", "node_modules"];

fn contents(path: &Path, entry: &Map<String, Value>) -> Contents {
    let mut c = Contents::default();
    let items = names(path);
    if path.as_os_str().is_empty() || items.is_empty() { c.runs_code = true; return c; } // can't look inside: treat as if it did
    let manifests = [files::read_object(&path.join(".claude-plugin/plugin.json")), entry.clone()];
    let values = |key: &str| manifests.iter().filter_map(|m| m.get(key)).cloned().collect::<Vec<Value>>();
    let paths = |key: &str, standard: &str| -> BTreeSet<PathBuf> {
        let extra = values(key).into_iter().flat_map(|v| match v { Value::String(s) => vec![s], Value::Array(a) => a.iter().filter_map(|x| x.as_str().map(str::to_owned)).collect(), _ => vec![] });
        // components() drops "./", so "./skills" and "skills" count once.
        std::iter::once(standard.to_owned()).chain(extra).map(|p| path.join(p).components().filter(|c| *c != std::path::Component::CurDir).collect()).collect()
    };
    let markdown = |p: &PathBuf| walkdir::WalkDir::new(p).into_iter().flatten().filter(|e| e.file_type().is_file() && e.path().extension().is_some_and(|x| x == "md")).count();
    c.commands = paths("commands", "commands").iter().map(markdown).sum();
    c.agents = paths("agents", "agents").iter().map(markdown).sum();
    c.skills = paths("skills", "skills").iter().map(|p| usize::from(p.join("SKILL.md").is_file()) + names(p).iter().filter(|n| p.join(n).join("SKILL.md").is_file()).count()).sum();

    fn hook_count(v: &Value) -> usize {
        v.get("hooks").filter(|h| h.is_object()).unwrap_or(v).as_object().into_iter().flat_map(|o| o.values()).filter_map(Value::as_array).flatten()
            .map(|g| g["hooks"].as_array().map_or(1, Vec::len)).sum()
    }
    c.hooks = paths("hooks", "hooks/hooks.json").iter().filter_map(|p| files::read_json(p)).map(|v| hook_count(&v)).sum::<usize>()
        + values("hooks").iter().filter(|v| v.is_object()).map(hook_count).sum::<usize>();

    let mut servers = Map::new();
    for p in paths("mcpServers", ".mcp.json") {
        let d = files::read_object(&p);
        servers.extend(match d.get("mcpServers") { Some(Value::Object(s)) => s.clone(), _ => d });
    }
    for v in values("mcpServers") { if let Value::Object(s) = v { servers.extend(s); } }
    c.connectors = servers.len();
    let local = servers.values().any(|s| s.get("url").is_none());
    c.dependencies = values("dependencies").iter().map(|v| v.as_array().map(Vec::len).or_else(|| v.as_object().map(Map::len)).unwrap_or(0)).max().unwrap_or(0);
    c.needs_setup = servers.values().any(|s| s.get("url").is_some()) || values("userConfig").iter().any(|v| v.as_object().is_some_and(|o| !o.is_empty()));
    let unknown_folder = items.iter().any(|i| !i.starts_with('.') && !PLAIN_FOLDERS.contains(&i.as_str()) && path.join(i).is_dir());
    c.runs_code = c.hooks > 0 || !values("hooks").is_empty() || path.join("hooks/hooks.json").exists() || local || path.join(".lsp.json").exists() || unknown_folder
        || manifests.iter().any(|m| m.keys().any(|k| k != "defaultEnabled" && !DESCRIBING.contains(&k.as_str())))
        || values("mcpServers").iter().any(|v| v.as_str().is_some_and(|s| s.ends_with(".mcpb")));
    c
}

// MARK: Comparing

pub fn is_newer(a: &Plugin, b: &Plugin) -> bool {
    if a.version == b.version { return false; }
    fn numbers(v: &str) -> Option<Vec<u64>> {
        let parts: Option<Vec<u64>> = v.trim_start_matches('v').split('-').next()?.split('.').map(|p| p.parse().ok()).collect();
        parts.filter(|p| p.len() > 1)
    }
    match (numbers(&a.version), numbers(&b.version)) {
        (Some(mut x), Some(mut y)) => { let n = x.len().max(y.len()); x.resize(n, 0); y.resize(n, 0); x > y }
        _ => a.last_updated > b.last_updated, // commit ids
    }
}

/// What copying `p` to a profile with these plugins would do.
pub fn plan_move(p: &Plugin, there: &[Plugin], markets: &Markets) -> Move {
    if p.from_account { return Move::Blocked("It stays with its own claude.ai account".into()); }
    if p.source.is_none() { return Move::Blocked("Its marketplace can't be added to another account".into()); }
    if markets.get(&p.marketplace).is_some_and(|known| *known != p.source) { return Move::Blocked(format!("Another marketplace is already called {} there", p.marketplace)); }
    match there.iter().find(|x| x.id == p.id) { None => Move::Copy, Some(x) if is_newer(p, x) => Move::Update, _ => Move::Same }
}

// MARK: Changing

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Receipt {
    pub plugin_id: String,
    pub added_marketplace: Option<String>,
    /// It runs code that wasn't announced, so it was installed switched off.
    pub turned_off: bool,
}

fn dir_of(p: &Profile) -> Result<&Path, String> { p.config_dir.as_deref().ok_or_else(|| format!("{} has no Claude Code.", p.title)) }
fn find(p: &Profile, id: &str) -> Option<Plugin> { list(p.config_dir.as_ref()?, None).into_iter().find(|x| x.id == id) }

/// Installs `p` in the profile. `approved_code`: the person saw that it runs code.
pub fn copy(p: &Plugin, to: &Profile, approved_code: bool) -> Result<Receipt, String> {
    let source = p.source.as_ref().filter(|_| !p.from_account).ok_or_else(|| format!("{} can't be copied to another account.", p.name))?;
    let known = marketplaces(dir_of(to)?);
    match known.get(&p.marketplace) {
        Some(there) if there.as_ref() != Some(source) => return Err(format!("Another marketplace is already called {} there.", p.marketplace)),
        Some(_) => {
            // Best effort: without a refresh the copy could be an older version.
            let _ = run(&["marketplace", "update", &p.marketplace], to);
            run(&["install", &p.id, "--scope", "user"], to)?;
        }
        None => run(&["install", &p.name, "--marketplace", source, "--scope", "user"], to)?,
    }
    let now = find(to, &p.id).ok_or_else(|| format!("Claude reported that {} was installed, but it isn't there.", p.name))?;
    let turned_off = now.contents.runs_code && !approved_code;
    if turned_off { set_enabled(&p.id, false, to)?; }
    Ok(Receipt { plugin_id: p.id.clone(), added_marketplace: (!known.contains_key(&p.marketplace)).then(|| p.marketplace.clone()), turned_off })
}

/// Updates to the marketplace's current version. True when it was switched off, as in `copy`.
pub fn update(id: &str, of: &Profile, approved_code: bool) -> Result<bool, String> {
    let market = id.rsplit_once('@').ok_or("Not a plugin.")?.1;
    let _ = run(&["marketplace", "update", market], of);
    run(&["update", id, "--scope", "user"], of)?;
    let off = find(of, id).is_some_and(|n| n.enabled && n.contents.runs_code) && !approved_code;
    if off { set_enabled(id, false, of)?; }
    Ok(off)
}

pub fn set_enabled(id: &str, on: bool, of: &Profile) -> Result<(), String> { run(&[if on { "enable" } else { "disable" }, id, "--scope", "user"], of) }
/// Keeps the plugin's saved data, so undoing or installing it again finds it.
pub fn remove(id: &str, from: &Profile) -> Result<(), String> { run(&["uninstall", id, "--scope", "user", "--keep-data"], from) }

/// Removes what a copy added, its marketplace too if nothing else there uses it.
pub fn undo(r: &Receipt, of: &Profile) -> Result<(), String> {
    remove(&r.plugin_id, of)?;
    if let Some(m) = &r.added_marketplace {
        let left = files::read_object(&dir_of(of)?.join("plugins/installed_plugins.json"));
        let used = left.get("plugins").and_then(Value::as_object).is_some_and(|o| o.keys().any(|k| k.ends_with(&format!("@{m}"))));
        if !used { let _ = run(&["marketplace", "remove", m], of); }
    }
    Ok(())
}

fn run(args: &[&str], p: &Profile) -> Result<(), String> {
    if args.iter().skip(1).any(|a| a.starts_with('-') && !["--scope", "--marketplace", "--keep-data"].contains(a)) { return Err("That plugin's name isn't valid.".into()); }
    let dir = dir_of(p)?;
    let mut c = platform::command(platform::claude_cli().ok_or("Claude Code isn't installed.")?);
    // A fixed folder: Claude reads project settings from where it is started.
    c.arg("plugin").args(args).current_dir(dir).env("GIT_TERMINAL_PROMPT", "0").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    // The stock install is left without the variable, which would move its .claude.json.
    if !p.is_default { c.env("CLAUDE_CONFIG_DIR", dir); }
    if let Some(d) = &p.gh_config_dir { c.env("GH_CONFIG_DIR", d); }
    let mut child = c.spawn().map_err(|_| "Claude Code couldn't be started.".to_string())?;
    fn drain(mut r: impl std::io::Read + Send + 'static) -> std::sync::mpsc::Receiver<Vec<u8>> {
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || { let mut v = vec![]; let _ = r.read_to_end(&mut v); let _ = tx.send(v); });
        rx
    }
    let (out, err) = (child.stdout.take().map(drain), child.stderr.take().map(drain));
    let end = Instant::now() + Duration::from_secs(180);
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if Instant::now() < end => std::thread::sleep(Duration::from_millis(50)),
            _ => { let _ = child.kill(); let _ = child.wait(); return Err("Claude Code took too long. Check your internet connection and try again.".into()); }
        }
    };
    if status.success() { return Ok(()); }
    let text: Vec<u8> = [out, err].into_iter().flatten().filter_map(|r| r.recv_timeout(Duration::from_secs(2)).ok()).flatten().collect();
    Err(reason(&String::from_utf8_lossy(&text)))
}

/// The readable part of Claude's answer: its last "✘" line, or its last line.
fn reason(output: &str) -> String {
    let lines: Vec<&str> = output.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    let line = lines.iter().rev().find(|l| l.starts_with('✘')).or(lines.last()).copied().unwrap_or("Claude Code couldn't make the change.");
    line.trim_start_matches(['✘', ' ']).chars().take(400).collect()
}

// MARK: Follow

/// "Personal follows Work": Personal gets Work's plugins, and keeps getting them.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Follow {
    pub leader: String,
    /// Installed by this rule: only these are ever removed by it.
    #[serde(default)] pub managed: BTreeSet<String>,
    /// Removed from the follower by the person: not brought back.
    #[serde(default)] pub skipped: BTreeSet<String>,
    /// Agreed to although they run code or need a sign-in.
    #[serde(default)] pub approved: BTreeSet<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase", tag = "kind", content = "id")]
pub enum Step { Copy(String), Update(String), Remove(String), Enable(String), Disable(String), /** Waits for the person. */ Ask(String), Skip(String) }

impl Follow {
    pub fn plan(&self, leader: &[Plugin], follower: &[Plugin], markets: &Markets) -> Vec<Step> {
        let there: HashMap<&str, &Plugin> = follower.iter().map(|p| (p.id.as_str(), p)).collect();
        let mut steps = vec![];
        for p in leader.iter().filter(|p| !p.from_account) {
            let (id, here) = (p.id.clone(), there.get(p.id.as_str()));
            if here.is_none() && self.managed.contains(&id) { steps.push(Step::Skip(id)); continue; }
            if here.is_none() && self.skipped.contains(&id) { continue; }
            let ask = |c: &Contents| c.asks_first() && !self.approved.contains(&id);
            match plan_move(p, follower, markets) {
                Move::Copy => steps.push(if ask(&p.contents) { Step::Ask(id) } else { Step::Copy(id) }),
                Move::Update => steps.push(if ask(&p.contents) { Step::Ask(id) } else { Step::Update(id) }),
                Move::Same => if let Some(f) = here.filter(|f| f.enabled != p.enabled) {
                    // Switching one on that runs code is as good as installing it.
                    steps.push(if !p.enabled { Step::Disable(id) } else if ask(&f.contents) { Step::Ask(id) } else { Step::Enable(id) });
                },
                Move::Blocked(_) => {}
            }
        }
        let theirs: HashSet<&str> = leader.iter().map(|p| p.id.as_str()).collect();
        steps.extend(self.managed.iter().filter(|id| !theirs.contains(id.as_str()) && there.contains_key(id.as_str())).cloned().map(Step::Remove));
        steps
    }

    /// Carries out the plan in `follower`. Returns what was done and what waits for the person.
    pub fn apply(&mut self, leader: &Profile, follower: &Profile) -> Result<(usize, Vec<String>), String> {
        let (ours, theirs) = (of(leader), of(follower));
        let steps = self.plan(&ours, &theirs, &marketplaces(dir_of(follower)?));
        let (mut done, mut waiting) = (0, vec![]);
        for s in steps {
            match s {
                Step::Ask(id) => { waiting.push(id); continue; }
                Step::Skip(id) => { self.managed.remove(&id); self.skipped.insert(id); continue; }
                Step::Copy(id) => {
                    let Some(p) = ours.iter().find(|p| p.id == id) else { continue };
                    let r = copy(p, follower, self.approved.contains(&id))?;
                    if !p.enabled && !r.turned_off { set_enabled(&id, false, follower)?; }
                    self.managed.insert(id);
                }
                Step::Update(id) => { update(&id, follower, self.approved.contains(&id))?; }
                Step::Remove(id) => { remove(&id, follower)?; self.managed.remove(&id); }
                Step::Enable(id) => set_enabled(&id, true, follower)?,
                Step::Disable(id) => set_enabled(&id, false, follower)?,
            }
            done += 1;
        }
        Ok((done, waiting))
    }
}

pub type Follows = BTreeMap<String, Follow>;
fn follows_file() -> PathBuf { platform::app_dir().join("plugin-follows.json") }
pub fn load_follows() -> Follows { files::read_json(&follows_file()).and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default() }
pub fn save_follows(f: &Follows) -> Result<(), String> { files::write_json(&follows_file(), f).map_err(|e| format!("The follow rules couldn't be saved: {e}")) }

/// Whether `follower` can follow `leader` without a circle.
pub fn may_follow(follower: &str, leader: &str, rules: &Follows) -> bool {
    let (mut next, mut seen) = (Some(leader), HashSet::new());
    while let Some(n) = next.filter(|n| seen.insert(*n)) {
        if n == follower { return false; }
        next = rules.get(n).map(|r| r.leader.as_str());
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn p(id: &str, version: &str) -> Plugin {
        Plugin { id: format!("{id}@m"), name: id.into(), marketplace: "m".into(), version: version.into(), enabled: true, source: Some("o/r".into()), ..Default::default() }
    }

    #[test]
    fn sources() {
        assert_eq!(source(&json!({"source": "github", "repo": "a/b", "ref": "v1"})).as_deref(), Some("a/b@v1"));
        assert_eq!(source(&json!({"source": "git", "url": "https://x/y.git"})).as_deref(), Some("https://x/y.git"));
        for bad in [json!({"source": "github", "repo": "a/b", "sparsePaths": []}), json!({"source": "github", "repo": "--evil"}), json!({"source": "directory", "path": "rel"}), json!(null)] { assert_eq!(source(&bad), None); }
    }

    #[test]
    fn moves() {
        let m = Markets::from([("m".into(), Some("o/r".into()))]);
        assert_eq!(plan_move(&p("a", "1.10.0"), &[p("a", "1.9.0")], &m), Move::Update);
        assert_eq!(plan_move(&p("a", "1.0"), &[p("a", "1.0.0")], &m), Move::Same);
        assert_eq!(plan_move(&p("a", "1.0"), &[], &m), Move::Copy);
        assert!(matches!(plan_move(&p("a", "1.0"), &[], &Markets::from([("m".into(), Some("other/r".into()))])), Move::Blocked(_)));
        assert!(matches!(plan_move(&Plugin { from_account: true, ..p("a", "1") }, &[], &m), Move::Blocked(_)));
    }

    #[test]
    fn looks_inside() {
        let t = tempfile::tempdir().unwrap();
        let w = |f: &str, c: &str| { let f = t.path().join(f); std::fs::create_dir_all(f.parent().unwrap()).unwrap(); std::fs::write(f, c).unwrap(); };
        w(".claude-plugin/plugin.json", r#"{"name":"x","skills":"./skills"}"#);
        w("skills/a/SKILL.md", "x");
        w("commands/go.md", "x");
        let c = contents(t.path(), &Map::new());
        assert_eq!((c.skills, c.commands, c.asks_first()), (1, 1, false));
        w(".mcp.json", r#"{"mcpServers":{"r":{"url":"https://x"}}}"#);
        let c = contents(t.path(), &Map::new());
        assert_eq!((c.connectors, c.needs_setup, c.runs_code), (1, true, false));
        w("hooks/hooks.json", r#"{"hooks":{"Stop":[{"hooks":[{},{}]}]}}"#);
        let c = contents(t.path(), &Map::new());
        assert_eq!((c.hooks, c.runs_code), (2, true));
        assert!(contents(Path::new("/nowhere"), &Map::new()).runs_code);
    }

    #[test]
    fn follow_asks_before_code_and_removes_only_its_own() {
        let m = Markets::from([("m".into(), Some("o/r".into()))]);
        let code = Plugin { contents: Contents { runs_code: true, ..Default::default() }, ..p("code", "1.0") };
        let mut f = Follow { leader: "w".into(), ..Default::default() };
        assert_eq!(f.plan(&[p("a", "1.0"), code.clone()], &[p("own", "1.0")], &m), [Step::Copy("a@m".into()), Step::Ask("code@m".into())]);
        f.approved.insert("code@m".into());
        assert_eq!(f.plan(&[code], &[], &m), [Step::Copy("code@m".into())]);
        f.managed = ["a@m".to_string(), "gone@m".to_string()].into();
        assert_eq!(f.plan(&[p("a", "1.0")], &[p("gone", "1.0"), p("own", "1.0")], &m), [Step::Skip("a@m".into()), Step::Remove("gone@m".into())]);
    }

    #[test]
    fn no_circles() {
        let r = Follows::from([("b".into(), Follow { leader: "a".into(), ..Default::default() })]);
        assert!(!may_follow("a", "b", &r) && may_follow("c", "b", &r) && !may_follow("a", "a", &r));
    }

    #[test]
    fn reasons() { assert_eq!(reason("Installing…\n✘ Plugin not found\n"), "Plugin not found"); }
}
