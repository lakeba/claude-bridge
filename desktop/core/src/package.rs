//! Packs a session with its project into one archive and unpacks it on another computer, in the
//! Mac app's format (Relay/SessionPackage.swift).
use crate::{files, platform, sessions};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Manifest {
    pub cli_session_id: String, pub title: String, pub cwd: String, pub source_home: String, pub source_name: String, pub is_git: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")] pub branch: Option<String>,
    #[serde(rename = "remoteURL", default, skip_serializing_if = "Option::is_none")] pub remote_url: Option<String>,
    pub has_project: bool, pub has_secrets: bool, pub format: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct ProjectInfo {
    pub is_git: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")] pub branch: Option<String>,
    pub changed_files: usize,
    pub secret_files: Vec<String>,
}

const HEAVY: [&str; 14] = ["node_modules", ".build", "build", "dist", ".next", ".venv", "venv", "__pycache__", "DerivedData", ".gradle", "target", ".turbo", ".cache", "Pods"];
type Done<T = ()> = Result<T, String>;
fn io(what: &'static str) -> impl Fn(std::io::Error) -> String { move |e| format!("{what}: {e}") }

/// Files that look like secrets travel only when the person says so.
pub fn is_secret(path: &str) -> bool {
    let n = path.rsplit(['/', '\\']).next().unwrap_or_default().to_lowercase();
    n.starts_with(".env") || [".pem", ".key", ".p12", ".pfx"].iter().any(|e| n.ends_with(e)) || n.starts_with("id_rsa") || n.starts_with("id_ed25519")
}

struct Git { ok: bool, out: Vec<u8>, err: String }
impl Git { fn text(&self) -> String { String::from_utf8_lossy(&self.out).trim().to_owned() } }
fn git(args: &[&str], dir: &Path) -> Git {
    match platform::command("git").args(args).current_dir(dir).env("GIT_TERMINAL_PROMPT", "0").stdin(std::process::Stdio::null()).output() {
        Ok(o) => Git { ok: o.status.success(), out: o.stdout, err: String::from_utf8_lossy(&o.stderr).trim().chars().take(200).collect() },
        Err(_) => Git { ok: false, out: vec![], err: "git isn't installed here".into() },
    }
}

pub fn project_info(cwd: &Path) -> ProjectInfo {
    let is_git = cwd.is_dir() && git(&["rev-parse", "--is-inside-work-tree"], cwd).text() == "true";
    let mut secret_files: Vec<String> = std::fs::read_dir(cwd).into_iter().flatten().flatten().filter(|e| e.path().is_file()).map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| is_secret(n)).collect();
    secret_files.sort();
    ProjectInfo { is_git, branch: is_git.then(|| git(&["rev-parse", "--abbrev-ref", "HEAD"], cwd).text()), secret_files,
                  changed_files: if is_git { git(&["status", "--porcelain"], cwd).text().lines().count() } else { 0 } }
}

fn tar_files(to: &Path, root: &Path, list: impl Iterator<Item = PathBuf>) -> std::io::Result<()> {
    let mut b = tar::Builder::new(std::fs::File::create(to)?);
    b.follow_symlinks(false);
    for rel in list { if root.join(&rel).symlink_metadata().is_ok_and(|m| !m.is_dir()) { b.append_path_with_name(root.join(&rel), &rel)?; } }
    b.finish()
}

pub struct Source<'a> { pub id: &'a str, pub title: &'a str, pub history: &'a Path, pub cwd: &'a Path, pub name: &'a str }

/// Builds the archive (.tar.gz) for a session.
pub fn pack(s: &Source, include_project: bool, include_secrets: bool) -> Done<Vec<u8>> {
    let work = tempdir()?;
    let (h, p) = (work.0.join("history"), work.0.join("project"));
    for d in [&h, &p] { std::fs::create_dir_all(d).map_err(io("No space to pack"))?; }
    std::fs::copy(s.history, h.join(format!("{}.jsonl", s.id))).map_err(io("The conversation couldn't be read"))?;
    sessions::copy_folder(&s.history.with_extension(""), &h.join(s.id)).map_err(io("The conversation couldn't be read"))?;
    let info = project_info(s.cwd);
    let mut m = Manifest { cli_session_id: s.id.into(), title: s.title.into(), cwd: s.cwd.display().to_string(), source_home: platform::home().display().to_string(),
                           source_name: s.name.into(), is_git: info.is_git, branch: info.branch.clone(), remote_url: None, has_project: false, has_secrets: false, format: 1 };
    if include_project && s.cwd.is_dir() {
        if info.is_git {
            let bundle = p.join("repo.bundle").display().to_string();
            let b = git(&["bundle", "create", &bundle, info.branch.as_deref().unwrap_or("HEAD")], s.cwd);
            if !b.ok { return Err(format!("git bundle failed: {}", b.err)); }
            let diff = git(&["diff", "--binary", "--no-color", "--no-ext-diff", "HEAD"], s.cwd);
            std::fs::write(p.join("changes.patch"), diff.out).map_err(io("No space to pack"))?;
            let new = git(&["ls-files", "-z", "--others", "--exclude-standard"], s.cwd);
            let new: Vec<PathBuf> = new.out.split(|b| *b == 0).filter(|n| !n.is_empty()).map(|n| String::from_utf8_lossy(n).into_owned()).filter(|n| !is_secret(n)).map(PathBuf::from).collect();
            if !new.is_empty() { tar_files(&p.join("untracked.tar"), s.cwd, new.into_iter()).map_err(io("New files couldn't be packed"))?; }
            let r = git(&["remote", "get-url", "origin"], s.cwd);
            m.remote_url = r.ok.then(|| r.text());
        } else {
            let all = walkdir::WalkDir::new(s.cwd).into_iter().filter_entry(|e| e.depth() == 0 || !HEAVY.contains(&e.file_name().to_string_lossy().as_ref())).flatten()
                .filter_map(|e| e.path().strip_prefix(s.cwd).ok().map(Path::to_path_buf)).filter(|r| !is_secret(&r.to_string_lossy()));
            tar_files(&p.join("files.tar"), s.cwd, all).map_err(io("The folder couldn't be packed"))?;
        }
        m.has_project = true;
    }
    if include_secrets && !info.secret_files.is_empty() {
        tar_files(&work.0.join("secrets.tar"), s.cwd, info.secret_files.iter().map(PathBuf::from)).map_err(io("The .env files couldn't be packed"))?;
        m.has_secrets = true;
    }
    files::write_json(&work.0.join("manifest.json"), &m).map_err(io("No space to pack"))?;
    let mut b = tar::Builder::new(flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default()));
    b.follow_symlinks(false);
    b.append_dir_all(".", &work.0).and_then(|_| b.into_inner()).and_then(|g| g.finish()).map_err(io("It couldn't be packed"))
}

/// Extracts below `to`, never outside it, and never over a file that is there.
fn untar(r: impl std::io::Read, to: &Path) -> std::io::Result<()> {
    let mut a = tar::Archive::new(r);
    a.set_overwrite(false);
    for e in a.entries()? {
        let mut e = e?;
        let path = e.path()?.into_owned();
        if path.components().any(|c| !matches!(c, Component::Normal(_) | Component::CurDir)) { continue; }
        // Links come only as links inside the project; hard links are never packed.
        if e.header().entry_type().is_hard_link() || (!e.header().entry_type().is_dir() && to.join(&path).symlink_metadata().is_ok()) { continue; }
        e.unpack_in(to)?;
    }
    Ok(())
}
fn untar_file(f: &Path, to: &Path) -> std::io::Result<()> { if f.exists() { untar(std::fs::File::open(f)?, to) } else { Ok(()) } }

pub struct Folder(pub PathBuf);
impl Drop for Folder { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
fn tempdir() -> Done<Folder> {
    let d = platform::cache_dir().join("transfers").join(uuid::Uuid::new_v4().to_string());
    std::fs::create_dir_all(&d).map_err(io("No space to work in"))?;
    #[cfg(unix)]
    { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(&d, std::fs::Permissions::from_mode(0o700)); }
    Ok(Folder(d))
}

pub struct Unpacked { pub manifest: Manifest, pub project: PathBuf, pub note: String }

/// Unpacks the project into `dest` and the conversation into a Claude Code folder. Never overwrites:
/// a git project already here gets the work as a new branch (in a worktree if its folder has
/// changes), another folder that exists gets a sibling.
pub fn unpack(archive: &[u8], dest: &Path, config_dir: &Path, peer: &str) -> Done<Unpacked> {
    let work = tempdir()?;
    untar(flate2::read::GzDecoder::new(archive), &work.0).map_err(io("The package couldn't be opened"))?;
    let m: Manifest = files::read_json(&work.0.join("manifest.json")).and_then(|v| serde_json::from_value(v).ok()).ok_or("The package has no valid description.")?;
    if !sessions::valid_id(&m.cli_session_id) { return Err("The package's session id isn't valid.".into()); }
    let branch = m.branch.clone().unwrap_or_else(|| "HEAD".into());
    if branch.starts_with('-') || branch.contains(':') { return Err("The package's branch name isn't valid.".into()); }
    if sessions::history_file(&m.cli_session_id, config_dir).is_some() { return Err("This session is already on this computer.".into()); }
    let slug: String = peer.to_lowercase().replace(' ', "-").chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
    let sibling = |d: &Path| unique(&format!("{}-from-{slug}", d.display()));
    let (p, mut dest, mut note) = (work.0.join("project"), dest.to_path_buf(), String::new());
    if m.has_project && m.is_git {
        let bundle = p.join("repo.bundle").display().to_string();
        if dest.is_dir() && git(&["rev-parse", "--is-inside-work-tree"], &dest).text() == "true" {
            let (base, mut new, mut n) = (format!("from-{slug}/{branch}"), format!("from-{slug}/{branch}"), 2);
            while git(&["rev-parse", "--verify", "--quiet", &new], &dest).ok { new = format!("{base}-{n}"); n += 1; }
            let check = |g: Git, what: &str| if g.ok { Ok(()) } else { Err(format!("{what} failed: {}", g.err)) };
            check(git(&["fetch", &bundle, &format!("{branch}:{new}")], &dest), "git fetch")?;
            if git(&["status", "--porcelain"], &dest).text().is_empty() {
                check(git(&["checkout", &new], &dest), "git checkout")?;
                note = format!("on branch {new}");
            } else {
                let tree = sibling(&dest);
                check(git(&["worktree", "add", &tree.display().to_string(), &new], &dest), "git worktree")?;
                note = format!("in {}, branch {new} (your folder had changes, so it wasn't touched)", platform::tildify(&tree));
                dest = tree;
            }
        } else {
            if dest.exists() { dest = sibling(&dest); }
            let parent = dest.parent().ok_or("Pick a folder for the project.")?;
            std::fs::create_dir_all(parent).map_err(io("The folder couldn't be made"))?;
            let target = dest.display().to_string();
            let mut args = vec!["clone", "--quiet"];
            // Keeps the line endings of the other computer, or its uncommitted changes wouldn't fit.
            if cfg!(windows) { args.extend(["--config", "core.autocrlf=false"]); }
            if branch != "HEAD" { args.extend(["--branch", &branch]); }
            args.extend([bundle.as_str(), &target]);
            let c = git(&args, parent);
            if !c.ok { return Err(format!("git clone failed: {}", c.err)); }
            if let Some(r) = m.remote_url.as_ref().filter(|r| !r.starts_with('-')) { git(&["remote", "set-url", "origin", r], &dest); }
            note = format!("in {}, branch {branch}", platform::tildify(&dest));
        }
        let patch = p.join("changes.patch");
        if patch.metadata().is_ok_and(|m| m.len() > 0) && !git(&["apply", "--whitespace=nowarn", &patch.display().to_string()], &dest).ok {
            let keep = dest.join(format!("from-{slug}.patch"));
            let _ = std::fs::copy(&patch, &keep);
            note += &format!("; uncommitted changes didn't apply cleanly, saved as {}", platform::tildify(&keep));
        }
        untar_file(&p.join("untracked.tar"), &dest).map_err(io("New files couldn't be unpacked"))?;
    } else {
        if m.has_project && std::fs::read_dir(&dest).is_ok_and(|mut d| d.next().is_some()) { dest = sibling(&dest); }
        std::fs::create_dir_all(&dest).map_err(io("The folder couldn't be made"))?;
        if m.has_project { untar_file(&p.join("files.tar"), &dest).map_err(io("The folder couldn't be unpacked"))?; note = format!("in {}", platform::tildify(&dest)); }
    }
    if m.has_secrets { untar_file(&work.0.join("secrets.tar"), &dest).map_err(io("The .env files couldn't be unpacked"))?; }

    let folder = config_dir.join("projects").join(sessions::project_folder(&dest.display().to_string()));
    std::fs::create_dir_all(&folder).map_err(io("The conversation couldn't be saved"))?;
    let history = std::fs::read_to_string(work.0.join("history").join(format!("{}.jsonl", m.cli_session_id))).map_err(io("The conversation couldn't be read"))?;
    let text = rewrite(&history, &[(m.cwd.clone(), dest.display().to_string()), (m.source_home.clone(), platform::home().display().to_string())]);
    sessions::copy_folder(&work.0.join("history").join(&m.cli_session_id), &folder.join(&m.cli_session_id)).map_err(io("The conversation couldn't be saved"))?;
    files::write_atomic(&folder.join(format!("{}.jsonl", m.cli_session_id)), text.as_bytes(), true).map_err(io("The conversation couldn't be saved"))?;
    Ok(Unpacked { manifest: m, project: dest, note })
}

fn unique(base: &str) -> PathBuf { (1..).map(|n| if n == 1 { PathBuf::from(base) } else { PathBuf::from(format!("{base}-{n}")) }).find(|p| !p.exists()).unwrap_or_default() }

/// Replaces the other computer's project path and home folder in a conversation, line by line.
/// What follows a path is turned to this system's separators too.
fn rewrite(text: &str, pairs: &[(String, String)]) -> String {
    let pairs: Vec<&(String, String)> = pairs.iter().filter(|(a, b)| a.len() > 1 && a != b).collect();
    let mut out = String::with_capacity(text.len());
    for line in text.split_inclusive('\n') {
        // "/" may be written "\/" in JSON, and "\" always is "\\": look in the parsed text.
        match serde_json::from_str::<Value>(line) {
            Ok(mut v) if !pairs.is_empty() => {
                let mut changed = false;
                walk(&mut v, &pairs, &mut changed);
                if changed { out += &v.to_string(); if line.ends_with('\n') { out.push('\n'); } } else { out += line; }
            }
            _ => out += line,
        }
    }
    out
}

fn walk(v: &mut Value, pairs: &[&(String, String)], changed: &mut bool) {
    match v {
        Value::String(s) => for (a, b) in pairs { if s.contains(a.as_str()) { let n = replace_path(s, a, b); if n != *s { *s = n; *changed = true; } } },
        Value::Array(l) => l.iter_mut().for_each(|x| walk(x, pairs, changed)),
        Value::Object(o) => o.values_mut().for_each(|x| walk(x, pairs, changed)),
        _ => {}
    }
}

fn replace_path(s: &str, from: &str, to: &str) -> String {
    let (theirs, ours) = (if from.contains('\\') { '\\' } else { '/' }, if to.contains('\\') { '\\' } else { '/' });
    let (mut out, mut rest) = (String::new(), s);
    while let Some(i) = rest.find(from) {
        let after = &rest[i + from.len()..];
        out += &rest[..i];
        // "/Users/me" must not match inside "/Users/megan".
        if after.chars().next().is_some_and(|c| c.is_alphanumeric() || c == '-' || c == '_') { out += from; rest = after; continue; }
        out += to;
        let end = if after.starts_with(theirs) && theirs != ours { after.find(|c: char| c.is_whitespace() || "\"'`<>|*?:;,()".contains(c)).unwrap_or(after.len()) } else { 0 };
        out += &after[..end].replace(theirs, &ours.to_string());
        rest = &after[end..];
    }
    out + rest
}

/// Where a project of another computer would go here: the same place under this home folder.
pub fn suggest_folder(cwd: &str) -> PathBuf {
    let parts: Vec<&str> = cwd.split(['/', '\\']).filter(|p| !p.is_empty()).collect();
    let skip = match parts[..] { [u, _, ..] if u == "Users" || u == "home" => 2, [d, u, _, ..] if d.ends_with(':') && u == "Users" => 3, _ => parts.len().saturating_sub(1) };
    parts[skip..].iter().filter(|p| **p != "..").fold(platform::home(), |p, x| p.join(x))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn git_project_round_trips() {
        let t = tempfile::tempdir().unwrap();
        let src = t.path().join("office").join("shop");
        std::fs::create_dir_all(&src).unwrap();
        let g = |a: &[&str]| assert!(git(a, &src).ok, "{a:?}");
        g(&["init", "-q", "-b", "main"]);
        for (k, v) in [("user.email", "t@example.com"), ("user.name", "T"), ("core.autocrlf", "false")] { g(&["config", k, v]); }
        std::fs::write(src.join("a.txt"), "one\n").unwrap();
        g(&["add", "."]); g(&["commit", "-qm", "first"]);
        for (f, c) in [("a.txt", "one\ntwo\n"), ("b é.txt", "new\n"), (".env", "SECRET=1\n")] { std::fs::write(src.join(f), c).unwrap(); }
        let history = t.path().join("h.jsonl");
        std::fs::write(&history, serde_json::json!({"cwd": src, "n": 1}).to_string() + "\nnot json\n").unwrap();
        let info = project_info(&src);
        assert_eq!((info.is_git, info.branch.as_deref(), info.secret_files), (true, Some("main"), vec![".env".to_string()]));
        let pack = |id: &str, secrets| pack(&Source { id, title: "Shop", history: &history, cwd: &src, name: "Office" }, true, secrets).unwrap();
        let (dest, code) = (t.path().join("home").join("shop"), t.path().join("code"));
        let r = unpack(&pack("abc", false), &dest, &code, "Office Mac").unwrap();
        assert_eq!(std::fs::read_to_string(dest.join("a.txt")).unwrap(), "one\ntwo\n", "{}", r.note);
        assert!(dest.join("b é.txt").exists() && !dest.join(".env").exists());
        let h = std::fs::read_to_string(sessions::history_file("abc", &code).unwrap()).unwrap();
        assert_eq!(h, serde_json::json!({"cwd": dest, "n": 1}).to_string() + "\nnot json\n");
        assert!(unpack(&pack("abc", false), &dest, &code, "Office Mac").is_err());
        // Into the same, now changed, project: a worktree on a new branch.
        let r = unpack(&pack("def", true), &dest, &code, "Office Mac").unwrap();
        assert!(r.project.display().to_string().ends_with("shop-from-office-mac") && r.project.join(".env").exists());
    }

    #[test]
    fn plain_folder_leaves_heavy_and_secret_files() {
        let t = tempfile::tempdir().unwrap();
        let src = t.path().join("notes");
        for f in ["a.md", "node_modules/x.js", "sub/.env.local", "sub/b.md"] { let f = src.join(f); std::fs::create_dir_all(f.parent().unwrap()).unwrap(); std::fs::write(f, "x").unwrap(); }
        let h = t.path().join("h.jsonl");
        std::fs::write(&h, "{}\n").unwrap();
        // The temporary folder may itself be below a git project: this one must not be.
        if project_info(&src).is_git { return; }
        let a = pack(&Source { id: "n1", title: "N", history: &h, cwd: &src, name: "O" }, true, false).unwrap();
        let dest = t.path().join("dest");
        unpack(&a, &dest, &t.path().join("code"), "O").unwrap();
        assert!(dest.join("sub/b.md").exists() && !dest.join("node_modules").exists() && !dest.join("sub/.env.local").exists());
    }

    #[test]
    fn paths_cross_systems() {
        assert_eq!(replace_path("see /Users/me/shop/src/a.ts: ok /Users/me/shopping", "/Users/me/shop", r"C:\Users\x\shop"), r"see C:\Users\x\shop\src\a.ts: ok /Users/me/shopping");
        assert_eq!(replace_path(r"C:\Users\x\shop\src\a.ts", r"C:\Users\x\shop", "/home/me/shop"), "/home/me/shop/src/a.ts");
        assert_eq!(suggest_folder("/Users/a/P/x"), platform::home().join("P").join("x"));
        assert_eq!(suggest_folder(r"C:\Users\a\P\x"), platform::home().join("P").join("x"));
        assert_eq!(suggest_folder("/opt/x"), platform::home().join("x"));
    }

    #[test]
    fn nothing_leaves_the_folder() {
        let t = tempfile::tempdir().unwrap();
        let mut b = tar::Builder::new(Vec::new());
        let mut h = tar::Header::new_gnu();
        h.set_size(1); h.set_mode(0o644);
        h.as_gnu_mut().unwrap().name[..9].copy_from_slice(b"../escape");
        h.set_cksum();
        b.append(&h, &b"x"[..]).unwrap();
        let to = t.path().join("in");
        std::fs::create_dir(&to).unwrap();
        untar(&b.into_inner().unwrap()[..], &to).unwrap();
        assert!(!t.path().join("escape").exists());
    }
}
