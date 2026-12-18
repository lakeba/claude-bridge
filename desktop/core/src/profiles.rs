//! Claude accounts side by side. Profiles are kept in claude-multiprofile's registry, like on the
//! Mac (Profiles/*.swift), keeping every key this app doesn't know.
use crate::{files, platform};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};
use std::process::Stdio;

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Profile {
    pub id: String,
    pub name: String,
    pub title: String,
    pub is_default: bool,
    /// Claude Code's folder.
    pub config_dir: Option<PathBuf>,
    pub command: Option<String>,
    /// The desktop app's folder.
    pub data_dir: Option<PathBuf>,
    pub launcher: Option<PathBuf>,
    pub color: Option<String>,
    pub shell: String,
    pub rc_path: Option<PathBuf>,
    pub gh_config_dir: Option<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct AccountInfo { pub name: Option<String>, pub email: Option<String>, pub plan: Option<String>, pub organization: Option<String> }

impl Profile {
    pub fn sessions_dir(&self) -> Option<PathBuf> { self.config_dir.as_ref().map(|d| d.join("sessions")) }
    /// The file with the account's name; the stock install keeps it beside its folder.
    pub fn account_file(&self) -> Option<PathBuf> {
        if self.is_default { Some(platform::home().join(".claude.json")) } else { self.config_dir.as_ref().map(|d| d.join(".claude.json")) }
    }
    pub fn account(&self) -> Option<AccountInfo> {
        let o = files::read_object(&self.account_file()?);
        let a = o.get("oauthAccount")?.as_object()?;
        let s = |k: &str| a.get(k).and_then(Value::as_str).filter(|s| !s.is_empty()).map(str::to_owned);
        Some(AccountInfo { name: s("fullName").or_else(|| s("displayName")), email: s("emailAddress"), plan: s("planDisplayName"), organization: s("organizationName") })
    }
}

pub fn default_profile() -> Profile {
    Profile {
        id: "(default)".into(), name: "default".into(), title: "Default".into(), is_default: true, config_dir: Some(platform::home().join(".claude")),
        command: Some("claude".into()), data_dir: Some(platform::default_desktop_data()), launcher: None, color: None, shell: String::new(),
        rc_path: None, gh_config_dir: None,
    }
}

/// Short names are uppercased ("work" → "WORK"), others title-cased ("client-acme" → "Client Acme").
pub fn title_case(name: &str) -> String {
    if name.chars().count() <= 4 { return name.to_uppercase(); }
    name.split('-').filter(|w| !w.is_empty()).map(|w| w[..1].to_uppercase() + &w[1..]).collect::<Vec<_>>().join(" ")
}

fn decode(d: &Value) -> Option<Profile> {
    let name = d["name"].as_str().filter(|n| !n.is_empty() && n.is_ascii())?.to_owned();
    let (code, desk) = (&d["code"], &d["desktop"]);
    let path = |v: &Value| v.as_str().filter(|s| !s.is_empty()).map(PathBuf::from);
    Some(Profile {
        id: name.clone(), title: title_case(&name), is_default: false, config_dir: path(&code["configDir"]),
        command: code["aliasName"].as_str().map(str::to_owned), data_dir: path(&desk["dataDir"]), launcher: path(&desk["appPath"]),
        color: desk["color"].as_str().map(str::to_owned), shell: code["shell"].as_str().unwrap_or_default().into(),
        rc_path: path(&code["rcPath"]), gh_config_dir: path(&code["ghConfigDir"]), name,
    })
}

pub fn all() -> Vec<Profile> {
    let mut out = vec![default_profile()];
    if let Some(v) = files::read_json(&platform::registry_file()) { out.extend(v["profiles"].as_array().into_iter().flatten().filter_map(decode)); }
    out
}

fn modify_registry(change: impl FnOnce(&mut Vec<Value>)) -> Result<(), String> {
    let path = platform::registry_file();
    let mut obj = if path.exists() {
        match files::read_json(&path) {
            Some(Value::Object(o)) if o.get("profiles").is_some_and(Value::is_array) => o,
            _ => return Err(format!("{} isn't valid. Repair it, or restore {}.bak.", platform::tildify(&path), platform::tildify(&path))),
        }
    } else {
        let mut m = Map::new();
        m.insert("version".into(), json!(1));
        m.insert("profiles".into(), json!([]));
        m
    };
    if path.exists() { let _ = std::fs::copy(&path, path.with_extension("json.bak")); }
    if let Some(Value::Array(list)) = obj.get_mut("profiles") { change(list); }
    files::write_json(&path, &obj).map_err(|e| format!("The profile list couldn't be saved: {e}"))
}

const RESERVED: [&str; 6] = ["mem", "profiles", "multiprofile", "code", "desktop", "bridge"];

/// Why a name can't be used, if it can't.
pub fn name_problem(raw: &str, existing: &[Profile]) -> Option<String> {
    let name = raw.trim().to_lowercase();
    if name.is_empty() { return Some("Enter a name, such as work, personal or client-acme.".into()); }
    let clean = name.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-') && !name.starts_with('-') && !name.ends_with('-') && !name.contains("--");
    if !clean || name.len() > 40 { return Some("Use lowercase letters, numbers and single hyphens, such as client-acme.".into()); }
    if RESERVED.contains(&name.as_str()) { return Some(format!("\"{name}\" is reserved.")); }
    if name == "claude" || name.starts_with("claude-") { return Some("Leave out \"claude\": it is added for you.".into()); }
    if name == "default" || existing.iter().any(|p| p.name == name) { return Some(format!("A profile named \"{name}\" already exists.")); }
    None
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NewProfile { pub name: String, pub desktop: bool, pub code: bool, pub copy_setup: bool }

/// Creates a profile; returns notes for the person.
pub fn create(req: &NewProfile) -> Result<Vec<String>, String> {
    if let Some(p) = name_problem(&req.name, &all()) { return Err(p); }
    if !req.desktop && !req.code { return Err("Choose the desktop app, Claude Code, or both.".into()); }
    if req.desktop && platform::claude_desktop().is_none() { return Err("Claude's desktop app isn't installed.".into()); }
    let name = req.name.trim().to_lowercase();
    let title = title_case(&name);
    let mut p = Profile { id: name.clone(), title: title.clone(), name: name.clone(), is_default: false, config_dir: None, command: None, data_dir: None,
                          launcher: None, color: None, shell: String::new(), rc_path: None, gh_config_dir: None };
    if req.code { p.config_dir = Some(platform::home().join(format!(".claude-{name}"))); }
    if req.desktop { p.data_dir = Some(platform::config_home().join(format!("Claude-{title}"))); }
    for d in [&p.config_dir, &p.data_dir].into_iter().flatten() {
        if d.exists() { return Err(format!("{} already exists and isn't a profile. Pick another name.", platform::tildify(d))); }
    }
    let io = |what: &str, e: std::io::Error| format!("{what}: {e}");
    let mut notes = vec![];
    if let Some(dir) = p.config_dir.clone() {
        let from = platform::home().join(".claude");
        private_dir(&dir).map_err(|e| io("The Claude Code folder couldn't be made", e))?;
        if req.copy_setup && from.is_dir() {
            let carried = copy_setup(&from, &dir).map_err(|e| io("Your setup couldn't be copied", e))?;
            if !carried.is_empty() { notes.push(format!("Copied your setup: {}.", carried.join(", "))); }
        }
        let command = format!("claude-{name}");
        let (shell, rc) = add_command(&command, &dir).map_err(|e| io("The command couldn't be added", e))?;
        notes.push(format!("Added the command {command}. Open a new terminal to use it."));
        p.command = Some(command);
        p.shell = shell;
        p.rc_path = Some(rc);
    }
    if let Some(dir) = &p.data_dir {
        private_dir(dir).map_err(|e| io("The desktop app's folder couldn't be made", e))?;
        p.launcher = Some(make_launcher(&p).map_err(|e| io("The launcher couldn't be made", e))?);
        notes.push(format!("Added \"Claude {title}\" to your applications."));
    }
    let record = json!({
        "name": name, "type": match (req.desktop, req.code) { (true, true) => "both", (true, false) => "desktop", _ => "code" },
        "createdAt": chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
        "desktop": p.data_dir.as_ref().map(|d| json!({"dataDir": d, "appPath": p.launcher, "claudeAppPath": platform::claude_desktop(), "color": null})),
        "code": p.config_dir.as_ref().map(|d| json!({"configDir": d, "aliasName": p.command, "shell": p.shell, "rcPath": p.rc_path, "ghConfigDir": null})),
    });
    modify_registry(|l| l.push(record))?;
    Ok(notes)
}

const TRASH: &str = if cfg!(windows) { "Recycle Bin" } else { "Trash" };

/// Removes a profile's launcher, command and record. Its folders go to the Trash only when asked.
pub fn remove(id: &str, trash_data: bool) -> Result<Vec<String>, String> {
    let p = all().into_iter().find(|p| p.id == id && !p.is_default).ok_or("That profile doesn't exist.")?;
    if desktop_pid(&p).is_some() { return Err(format!("Quit Claude {} first.", p.title)); }
    let mut notes = vec![];
    if let Some(l) = p.launcher.as_ref().filter(|l| is_our_launcher(l)) { let _ = std::fs::remove_file(l); }
    if let (Some(c), Some(rc)) = (&p.command, &p.rc_path) { remove_command(c, rc).map_err(|e| format!("The command couldn't be removed: {e}"))?; }
    if trash_data {
        for d in [&p.config_dir, &p.data_dir].into_iter().flatten().filter(|d| is_profile_folder(d) && d.exists()) {
            trash::delete(d).map_err(|e| format!("{} couldn't be moved to the {TRASH}: {e}", platform::tildify(d)))?;
            notes.push(format!("Moved {} to the {TRASH}.", platform::tildify(d)));
        }
    }
    modify_registry(|l| l.retain(|v| v["name"] != p.name.as_str()))?;
    Ok(notes)
}

/// Only folders this app or claude-multiprofile would have made may be thrown away.
fn is_profile_folder(d: &Path) -> bool {
    let n = d.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    (d.parent() == Some(&platform::home()) && n.len() > 8 && n.starts_with(".claude-"))
        || (d.parent() == Some(&platform::config_home()) && n.len() > 7 && n.starts_with("Claude-"))
}

fn private_dir(d: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(d)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(d, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

// MARK: Copying the setup

const SETUP: [&str; 8] = ["settings.json", "CLAUDE.md", "keybindings.json", "skills", "commands", "agents", "hooks", "output-styles"];
const PLUGIN_SETUP: [&str; 6] = ["installed_plugins.json", "known_marketplaces.json", "config.json", "blocklist.json", "cache", "marketplaces"];

/// Copies an allowlist: never conversations, history, sessions or sign-ins.
fn copy_setup(from: &Path, to: &Path) -> std::io::Result<Vec<String>> {
    let mut carried = vec![];
    for item in SETUP { if copy_all(&from.join(item), &to.join(item))? { carried.push(item.to_string()); } }
    if from.join("plugins").is_dir() {
        for item in PLUGIN_SETUP { copy_all(&from.join("plugins").join(item), &to.join("plugins").join(item))?; }
        for f in ["plugins/installed_plugins.json", "plugins/known_marketplaces.json"] { rebase(&to.join(f), from, to)?; }
        carried.push("plugins".into());
    }
    rebase(&to.join("settings.json"), from, to)?;
    let servers = files::read_object(&platform::home().join(".claude.json")).remove("mcpServers");
    if let Some(Value::Object(s)) = servers.filter(|s| s.as_object().is_some_and(|o| !o.is_empty())) {
        let n = s.len();
        files::write_atomic(&to.join(".claude.json"), json!({"mcpServers": s}).to_string().as_bytes(), true)?;
        carried.push(format!("{n} MCP server{}", if n == 1 { "" } else { "s" }));
    }
    Ok(carried)
}

fn copy_all(from: &Path, to: &Path) -> std::io::Result<bool> {
    if !from.exists() { return Ok(false); }
    for e in walkdir::WalkDir::new(from).follow_root_links(true).into_iter().flatten() {
        let dest = match e.path().strip_prefix(from) { Ok(r) if !r.as_os_str().is_empty() => to.join(r), _ => to.to_path_buf() };
        if e.file_type().is_dir() || (e.depth() == 0 && e.path().is_dir()) { std::fs::create_dir_all(&dest)?; continue; }
        if let Some(d) = dest.parent() { std::fs::create_dir_all(d)?; }
        #[cfg(unix)]
        if e.path_is_symlink() && e.depth() > 0 { std::os::unix::fs::symlink(std::fs::read_link(e.path())?, &dest)?; continue; }
        std::fs::copy(e.path(), &dest)?;
    }
    Ok(true)
}

/// Points paths into the old folder at the new one, where the file exists there.
fn rebase(file: &Path, from: &Path, to: &Path) -> std::io::Result<()> {
    fn walk(v: &mut Value, from: &Path, to: &Path, changed: &mut bool) {
        match v {
            Value::String(s) => if let Ok(rest) = Path::new(s.as_str()).strip_prefix(from) {
                let new = to.join(rest);
                if !rest.as_os_str().is_empty() && new.exists() { *s = new.display().to_string(); *changed = true; }
            },
            Value::Array(a) => a.iter_mut().for_each(|x| walk(x, from, to, changed)),
            Value::Object(o) => o.values_mut().for_each(|x| walk(x, from, to, changed)),
            _ => {}
        }
    }
    let Some(mut v) = files::read_json(file) else { return Ok(()) };
    let mut changed = false;
    walk(&mut v, from, to, &mut changed);
    if changed { files::write_json(file, &v)?; }
    Ok(())
}

// MARK: The claude-<name> command

const BLOCK_START: &str = "# >>> claude-multiprofile >>>";
const BLOCK_END: &str = "# <<< claude-multiprofile <<<";

/// Adds `claude-<name>`: an alias in the shell's file, or a small .cmd file on Windows (it works
/// in PowerShell and Command Prompt). Returns the shell's name and the file.
fn add_command(command: &str, config_dir: &Path) -> std::io::Result<(String, PathBuf)> {
    if cfg!(windows) {
        // This folder is on every user's PATH.
        let dir = std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_default().join("Microsoft").join("WindowsApps");
        let file = dir.join(format!("{command}.cmd"));
        let text = format!("@echo off\r\nrem Made by {}.\r\nsetlocal\r\nset \"CLAUDE_CONFIG_DIR={}\"\r\ncall claude %*\r\n", crate::NAME, config_dir.display().to_string().replace('%', "%%"));
        files::write_atomic(&file, text.as_bytes(), false)?;
        return Ok(("cmd".into(), file));
    }
    let shell = std::env::var("SHELL").ok().and_then(|s| s.rsplit('/').next().map(str::to_owned)).filter(|s| ["bash", "zsh", "fish"].contains(&s.as_str())).unwrap_or_else(|| "bash".into());
    let rc = match shell.as_str() {
        "zsh" => platform::home().join(".zshrc"),
        "fish" => platform::home().join(".config/fish/config.fish"),
        _ => platform::home().join(".bashrc"),
    };
    let mut lines: Vec<String> = block_lines(&std::fs::read_to_string(&rc).unwrap_or_default()).into_iter().filter(|l| !defines(l, command)).collect();
    lines.push(alias_line(&shell, command, config_dir));
    lines.sort();
    write_block(&rc, &lines)?;
    Ok((shell, rc))
}

fn remove_command(command: &str, rc: &Path) -> std::io::Result<()> {
    if rc.extension().is_some_and(|e| e == "cmd") {
        let ours = std::fs::read_to_string(rc).is_ok_and(|t| t.contains(&format!("rem Made by {}", crate::NAME)));
        return if ours { std::fs::remove_file(rc) } else { Ok(()) };
    }
    let Ok(text) = std::fs::read_to_string(rc) else { return Ok(()) };
    let lines: Vec<String> = block_lines(&text).into_iter().filter(|l| !defines(l, command)).collect();
    write_block(rc, &lines)
}

fn alias_line(shell: &str, command: &str, dir: &Path) -> String {
    let special: &[char] = if shell == "fish" { &['\\', '"', '$'] } else { &['\\', '"', '$', '`'] };
    let quoted: String = dir.display().to_string().chars().flat_map(|c| special.contains(&c).then_some('\\').into_iter().chain([c])).collect();
    let env = format!("CLAUDE_CONFIG_DIR=\"{quoted}\"");
    if shell == "fish" { return format!("function {command}; {env} claude $argv; end"); }
    format!("alias {command}='{}'", format!("{env} claude").replace('\'', r"'\''"))
}

fn defines(line: &str, command: &str) -> bool {
    line.strip_prefix("alias ").is_some_and(|l| l.starts_with(&format!("{command}="))) || line.strip_prefix("function ").is_some_and(|l| l.starts_with(&format!("{command};")))
}

fn split_block(text: &str) -> Option<(&str, &str, &str)> {
    let s = text.find(BLOCK_START)?;
    let inner = s + BLOCK_START.len();
    let e = inner + text[inner..].find(BLOCK_END)?;
    Some((&text[..s], &text[inner..e], &text[e + BLOCK_END.len()..]))
}

fn block_lines(text: &str) -> Vec<String> {
    split_block(text).map(|(_, i, _)| i.lines().map(str::trim).filter(|l| l.starts_with("alias ") || l.starts_with("function ")).map(str::to_owned).collect()).unwrap_or_default()
}

fn write_block(rc: &Path, lines: &[String]) -> std::io::Result<()> {
    let text = match std::fs::read_to_string(rc) { Ok(t) => t, Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(), Err(e) => return Err(e) };
    let (before, after) = split_block(&text).map(|(b, _, a)| (b, a)).unwrap_or((&text, ""));
    let (before, after) = (before.trim_end(), after.trim_start());
    let mut out = String::from(before);
    if !lines.is_empty() {
        if !out.is_empty() { out += "\n\n"; }
        let stamp = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
        out += &format!("{BLOCK_START}\n# Managed by claude-multiprofile. Edits inside this block may be overwritten.\n# Run `claude-multiprofile list` to see what's configured.\n# updated {stamp}\n\n{}\n\n{BLOCK_END}", lines.join("\n"));
    }
    out += "\n";
    if !after.is_empty() { out += &format!("{}{after}", if lines.is_empty() { "" } else { "\n" }); }
    // Through a link, so a dotfiles folder keeps working.
    let target = std::fs::canonicalize(rc).unwrap_or_else(|_| rc.to_path_buf());
    files::write_atomic(&target, out.trim_start_matches('\n').as_bytes(), false)
}

// MARK: Launchers and opening

fn make_launcher(p: &Profile) -> std::io::Result<PathBuf> {
    if cfg!(windows) {
        let file = platform::config_home().join(r"Microsoft\Windows\Start Menu\Programs").join(format!("Claude {}.lnk", p.title));
        let me = std::env::current_exe()?;
        let icon = platform::claude_desktop().unwrap_or_else(|| me.clone());
        // A shortcut can't set CLAUDE_CONFIG_DIR, so it goes through this app.
        let q = |s: String| format!("'{}'", s.replace('\'', "''"));
        let script = format!("$s=(New-Object -ComObject WScript.Shell).CreateShortcut({}); $s.TargetPath={}; $s.Arguments={}; $s.IconLocation={}; $s.Save()",
                             q(file.display().to_string()), q(me.display().to_string()), q(format!("--open {}", p.name)), q(format!("{},0", icon.display())));
        let o = platform::command("powershell.exe").args(["-NoProfile", "-NonInteractive", "-Command", &script]).output()?;
        if !o.status.success() || !file.exists() { return Err(std::io::Error::other("Windows didn't make the shortcut")); }
        return Ok(file);
    }
    let data = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).filter(|p| p.is_absolute()).unwrap_or_else(|| platform::home().join(".local/share"));
    let file = data.join("applications").join(format!("claude-bridge-{}.desktop", p.name));
    let mut exec = vec!["env".to_string()];
    if let Some(c) = &p.config_dir { exec.push(format!("CLAUDE_CONFIG_DIR={}", c.display())); }
    exec.push(platform::claude_desktop().map_or("claude-desktop".into(), |d| d.display().to_string()));
    exec.push(format!("--user-data-dir={}", p.data_dir.as_deref().unwrap_or(Path::new("")).display()));
    let exec: Vec<String> = exec.iter().map(|a| desktop_quote(a)).collect();
    let text = format!("[Desktop Entry]\nType=Application\nName=Claude {}\nComment=Claude with the {} account\nExec={}\nIcon=claude-desktop\nTerminal=false\nCategories=Utility;Development;\nX-Claude-Bridge=true\n",
                       p.title, p.title, exec.join(" "));
    files::write_atomic(&file, text.as_bytes(), false)?;
    Ok(file)
}

/// An argument of a .desktop file's Exec line: quoted, then escaped as a string value.
fn desktop_quote(a: &str) -> String {
    let q: String = a.chars().flat_map(|c| match c { '"' | '`' | '$' | '\\' => vec!['\\', c], '%' => vec!['%', '%'], _ => vec![c] }).collect();
    format!("\"{}\"", q.replace('\\', "\\\\"))
}

fn is_our_launcher(l: &Path) -> bool {
    let n = l.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    (n.starts_with("claude-bridge-") && n.ends_with(".desktop")) || (cfg!(windows) && n.starts_with("Claude ") && n.ends_with(".lnk"))
}

/// The running desktop app of a profile.
pub fn desktop_pid(p: &Profile) -> Option<u32> {
    let mut sys = sysinfo::System::new();
    sys.refresh_processes_specifics(sysinfo::ProcessesToUpdate::All, true, sysinfo::ProcessRefreshKind::nothing().with_cmd(sysinfo::UpdateKind::Always).with_exe(sysinfo::UpdateKind::Always));
    find_desktop(p, sys.processes().values().map(|x| (x.pid().as_u32(), x.exe().map(Path::to_path_buf), x.cmd().iter().map(|c| c.to_string_lossy().into_owned()).collect())))
}

fn find_desktop(p: &Profile, list: impl Iterator<Item = (u32, Option<PathBuf>, Vec<String>)>) -> Option<u32> {
    list.filter(|(_, exe, cmd)| {
        let name = exe.as_ref().and_then(|e| e.file_name()).map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
        let app = if cfg!(windows) { name == "claude.exe" && exe.as_ref().is_some_and(|e| e.components().any(|c| c.as_os_str() == "AnthropicClaude")) } else { name == "claude-desktop" };
        if !app || cmd.iter().any(|a| a.starts_with("--type=")) { return false; }
        let dir = cmd.iter().find_map(|a| a.strip_prefix("--user-data-dir="));
        match dir { Some(d) => p.data_dir.as_deref() == Some(Path::new(d)), None => p.is_default }
    }).map(|(pid, ..)| pid).min()
}

fn environment(c: &mut std::process::Command, p: &Profile) {
    if let Some(d) = p.config_dir.as_ref().filter(|_| !p.is_default) { c.env("CLAUDE_CONFIG_DIR", d); }
    if let Some(d) = &p.gh_config_dir { c.env("GH_CONFIG_DIR", d); }
}

/// Opens a profile's desktop app, or brings it forward; `link` is a claude:// address for it.
pub fn open_desktop(p: &Profile, link: Option<&str>) -> Result<(), String> {
    let app = platform::claude_desktop().ok_or("Claude's desktop app isn't installed.")?;
    let dir = p.data_dir.as_ref().ok_or("This profile has Claude Code only.")?;
    let mut c = platform::command(app);
    environment(&mut c, p);
    if !p.is_default { c.arg(format!("--user-data-dir={}", dir.display())); }
    if let Some(l) = link {
        if !l.starts_with("claude://") { return Err("That isn't a Claude link.".into()); }
        c.arg(l);
    }
    spawn(c, "Claude")
}

fn spawn(mut c: std::process::Command, what: &str) -> Result<(), String> {
    c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        c.process_group(0);
    }
    let mut child = c.spawn().map_err(|e| format!("{what} couldn't be opened: {e}"))?;
    std::thread::spawn(move || { let _ = child.wait(); });
    Ok(())
}

/// Opens a terminal running Claude Code in this profile.
pub fn open_terminal(p: &Profile) -> Result<(), String> { open_terminal_in(p, &platform::home(), None) }

/// The same, in a folder, going on with a session.
pub fn open_terminal_in(p: &Profile, dir: &Path, resume: Option<&str>) -> Result<(), String> {
    let cli = platform::claude_cli().ok_or("Claude Code isn't installed.")?;
    if p.config_dir.is_none() { return Err("This profile has the desktop app only.".into()); }
    let cli = cli.display().to_string();
    if cfg!(windows) {
        use std::process::Command;
        #[cfg(windows)]
        let console = |c: &mut Command| { use std::os::windows::process::CommandExt; c.creation_flags(0x10); }; // CREATE_NEW_CONSOLE
        #[cfg(not(windows))]
        let console = |_: &mut Command| {};
        let mut c = platform::command(&cli);
        console(&mut c);
        environment(&mut c, p);
        if let Some(id) = resume { c.args(["--resume", id]); }
        c.current_dir(dir);
        return c.spawn().map(drop).map_err(|e| format!("Claude Code couldn't be opened: {e}"));
    }
    let terminals: [(&str, &[&str]); 8] = [("ptyxis", &["--new-window", "--"]), ("gnome-terminal", &["--"]), ("konsole", &["-e"]), ("xfce4-terminal", &["-x"]),
                     ("kitty", &[]), ("alacritty", &["-e"]), ("x-terminal-emulator", &["-e"]), ("xterm", &["-e"])];
    for (t, args) in terminals {
        let Some(path) = platform::find_in_path(t) else { continue };
        let mut c = platform::command(path);
        // These two may hand over to a running server, which doesn't know this folder.
        if ["ptyxis", "gnome-terminal"].contains(&t) { c.arg(format!("--working-directory={}", dir.display())); }
        c.args(args);
        // gnome-terminal and ptyxis hand over to a running server, which has its own environment.
        c.arg("env");
        if let Some(d) = p.config_dir.as_ref().filter(|_| !p.is_default) { c.arg(format!("CLAUDE_CONFIG_DIR={}", d.display())); }
        if let Some(d) = &p.gh_config_dir { c.arg(format!("GH_CONFIG_DIR={}", d.display())); }
        c.arg(&cli).current_dir(dir);
        if let Some(id) = resume { c.args(["--resume", id]); }
        return spawn(c, "The terminal");
    }
    Err("No terminal app was found.".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert_eq!((title_case("work"), title_case("personal"), title_case("client-acme")), ("WORK".into(), "Personal".into(), "Client Acme".into()));
        for ok in ["work", "Work", "client-acme"] { assert_eq!(name_problem(ok, &[]), None); }
        for bad in ["", "my work", "mem", "claude-work", "-x", "../x", "default", "a--b"] { assert!(name_problem(bad, &[]).is_some(), "{bad}"); }
    }

    #[test]
    fn alias_matches_the_mac_app() {
        assert_eq!(alias_line("zsh", "claude-work", Path::new("/Users/me/.claude-work")), r#"alias claude-work='CLAUDE_CONFIG_DIR="/Users/me/.claude-work" claude'"#);
        assert_eq!(alias_line("bash", "claude-x", Path::new("/Users/o'b/.claude-x")), r#"alias claude-x='CLAUDE_CONFIG_DIR="/Users/o'\''b/.claude-x" claude'"#);
    }

    #[test]
    fn block_round_trips() {
        let t = tempfile::tempdir().unwrap();
        let rc = t.path().join("rc");
        std::fs::write(&rc, "export PATH=/x\n").unwrap();
        write_block(&rc, &["alias claude-a='x'".into(), "alias claude-b='y'".into()]).unwrap();
        std::fs::write(&rc, std::fs::read_to_string(&rc).unwrap() + "after=1\n").unwrap();
        remove_command("claude-a", &rc).unwrap();
        assert_eq!(block_lines(&std::fs::read_to_string(&rc).unwrap()), ["alias claude-b='y'"]);
        remove_command("claude-b", &rc).unwrap();
        assert_eq!(std::fs::read_to_string(&rc).unwrap(), "export PATH=/x\nafter=1\n");
    }

    #[test]
    fn setup_is_copied_without_private_things() {
        let t = tempfile::tempdir().unwrap();
        let (a, b) = (t.path().join("a"), t.path().join("b"));
        for (f, c) in [("settings.json", format!(r#"{{"x":{}}}"#, json!(a.join("hooks").join("h.sh")))), ("hooks/h.sh", "x".into()), ("skills/s/SKILL.md", "x".into()),
                       (".credentials.json", "secret".into()), ("projects/p/s.jsonl", "chat".into()), ("sessions/1.json", "{}".into())] {
            std::fs::create_dir_all(a.join(f).parent().unwrap()).unwrap();
            std::fs::write(a.join(f), c).unwrap();
        }
        std::fs::create_dir(&b).unwrap();
        copy_setup(&a, &b).unwrap();
        assert_eq!(files::read_json(&b.join("settings.json")).unwrap()["x"], json!(b.join("hooks").join("h.sh")));
        assert!(b.join("skills/s/SKILL.md").exists());
        for private in [".credentials.json", "projects", "sessions"] { assert!(!b.join(private).exists(), "{private}"); }
    }

    #[test]
    fn only_profile_folders_can_be_thrown_away() {
        assert!(is_profile_folder(&platform::home().join(".claude-work")));
        for d in [platform::home(), platform::home().join(".claude"), platform::home().join(".claude-"), platform::config_home().join("Claude"), "/".into(), platform::home().join("x/.claude-work")] {
            assert!(!is_profile_folder(&d), "{}", d.display());
        }
    }

    #[test]
    fn desktop_entry_quoting() { assert_eq!(desktop_quote(r#"--user-data-dir=/h/a b%$"#), r#""--user-data-dir=/h/a b%%\\$""#); }
}
