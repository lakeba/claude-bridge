//! What differs between Linux, Windows (and macOS, where only development happens).
use std::path::{Path, PathBuf};
use std::process::Command;

pub fn home() -> PathBuf {
    std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).map(PathBuf::from).unwrap_or_default()
}

fn env_dir(name: &str, fallback: PathBuf) -> PathBuf {
    std::env::var_os(name).map(PathBuf::from).filter(|p| p.is_absolute()).unwrap_or(fallback)
}

/// Where programs keep their settings: `~/.config`, or `%APPDATA%`.
pub fn config_home() -> PathBuf {
    if cfg!(windows) { env_dir("APPDATA", home().join("AppData").join("Roaming")) } else { env_dir("XDG_CONFIG_HOME", home().join(".config")) }
}

fn local_data() -> PathBuf {
    env_dir("LOCALAPPDATA", home().join("AppData").join("Local"))
}

/// This app's settings folder.
pub fn app_dir() -> PathBuf { config_home().join("claude-bridge") }

pub fn cache_dir() -> PathBuf {
    if cfg!(windows) { local_data().join("claude-bridge") } else { env_dir("XDG_CACHE_HOME", home().join(".cache")).join("claude-bridge") }
}

/// claude-multiprofile's registry, in the same place on every system.
pub fn registry_file() -> PathBuf {
    let base = if cfg!(windows) { home().join(".config") } else { config_home() };
    base.join("claude-multiprofile").join("profiles.json")
}

/// The stock Claude desktop app's data folder.
pub fn default_desktop_data() -> PathBuf { config_home().join("Claude") }

/// Settings that pick a Claude account or say a program runs inside Claude Code. Whatever this
/// app starts must never inherit them, or a profile would run on another account's folder.
pub fn is_claude_setting(name: &str) -> bool {
    let n = name.to_ascii_uppercase();
    (n.starts_with("CLAUDE") && !n.starts_with("CLAUDE_BRIDGE_")) || n.starts_with("ANTHROPIC_") || n == "GH_CONFIG_DIR"
}

/// A command without any Claude setting in its environment, and without a console window on Windows.
pub fn command(program: impl AsRef<std::ffi::OsStr>) -> Command {
    let mut c = Command::new(program);
    for (k, _) in std::env::vars_os() {
        if is_claude_setting(&k.to_string_lossy()) { c.env_remove(&k); }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    c
}

pub fn find_in_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path).map(|d| d.join(name)).find(|p| p.is_file())
}

/// The `claude` command.
pub fn claude_cli() -> Option<PathBuf> {
    let exe = if cfg!(windows) { "claude.exe" } else { "claude" };
    let mut candidates = vec![home().join(".local").join("bin").join(exe)];
    if cfg!(windows) {
        let packages = local_data().join("Microsoft").join("WinGet").join("Packages");
        for e in std::fs::read_dir(packages).into_iter().flatten().flatten() {
            if e.file_name().to_string_lossy().starts_with("Anthropic.ClaudeCode") { candidates.push(e.path().join(exe)); }
        }
    } else {
        candidates.extend(["/usr/local/bin/claude", "/usr/bin/claude", "/opt/homebrew/bin/claude"].map(PathBuf::from));
    }
    candidates.into_iter().find(|p| p.is_file()).or_else(|| find_in_path(exe)).or_else(|| if cfg!(windows) { find_in_path("claude.cmd") } else { None })
}

/// Claude's desktop app.
pub fn claude_desktop() -> Option<PathBuf> {
    if cfg!(windows) {
        Some(local_data().join("AnthropicClaude").join("claude.exe")).filter(|p| p.is_file())
    } else {
        Some(PathBuf::from("/usr/bin/claude-desktop")).filter(|p| p.exists()).or_else(|| find_in_path("claude-desktop"))
    }
}

/// When a process started, written the way Claude Code writes it in its session records.
#[cfg(target_os = "linux")]
pub fn proc_start(pid: u32) -> Option<String> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The program name may hold spaces and brackets: count fields after its last ")".
    stat.rsplit_once(')')?.1.split_whitespace().nth(19).map(str::to_owned)
}

#[cfg(windows)]
pub fn proc_start(pid: u32) -> Option<String> {
    use windows_sys::Win32::Foundation::{CloseHandle, FILETIME};
    use windows_sys::Win32::System::Threading::{GetProcessTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};
    // SAFETY: plain calls with valid out-pointers; the handle is checked and closed.
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() { return None; }
        let mut t = [FILETIME { dwLowDateTime: 0, dwHighDateTime: 0 }; 4];
        let [a, b, c, d] = &mut t;
        let ok = GetProcessTimes(h, a, b, c, d);
        CloseHandle(h);
        (ok != 0).then(|| ((u64::from(t[0].dwHighDateTime) << 32) | u64::from(t[0].dwLowDateTime)).to_string())
    }
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn proc_start(pid: u32) -> Option<String> {
    let o = Command::new("/bin/ps").args(["-o", "lstart=", "-p", &pid.to_string()]).env("TZ", "UTC").output().ok()?;
    Some(String::from_utf8_lossy(&o.stdout).trim().to_owned()).filter(|s| !s.is_empty())
}

#[cfg(unix)]
pub fn is_alive(pid: u32) -> bool {
    // SAFETY: signal 0 only checks that the process exists.
    pid > 0 && (unsafe { libc::kill(pid as i32, 0) } == 0 || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM))
}

#[cfg(windows)]
pub fn is_alive(pid: u32) -> bool {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};
    // SAFETY: as in proc_start. 259 is STILL_ACTIVE.
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if h.is_null() { return false; }
        let mut code = 0u32;
        let ok = GetExitCodeProcess(h, &mut code);
        CloseHandle(h);
        ok != 0 && code == 259
    }
}

/// Names the machine (and, on Linux, the process namespace) a pid belongs to.
pub fn pid_domain() -> String {
    if cfg!(windows) {
        format!("win32:{}", std::env::var("COMPUTERNAME").unwrap_or_default().to_lowercase())
    } else if cfg!(target_os = "linux") {
        let id = std::fs::read_to_string("/etc/machine-id").unwrap_or_default();
        let ns = std::fs::read_link("/proc/self/ns/pid").map(|p| p.display().to_string()).unwrap_or_default();
        format!("linux:{}:{ns}", id.trim())
    } else {
        "darwin".into()
    }
}

/// Where Claude Code puts its sockets when no session is there to show it (Linux only).
pub fn default_socket_dir() -> PathBuf {
    #[cfg(target_os = "linux")]
    return match std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).filter(|d| d.is_dir()) {
        Some(d) => d.join("cc-socks"),
        // SAFETY: getuid has no failure modes.
        None => PathBuf::from(format!("/tmp/cc-socks-{}", unsafe { libc::getuid() })),
    };
    #[cfg(not(target_os = "linux"))]
    PathBuf::from("/tmp/cc-socks")
}

/// `~`-shortened path for the screen.
pub fn tildify(p: &Path) -> String {
    match p.strip_prefix(home()) {
        Ok(rest) if !home().as_os_str().is_empty() => format!("~{}{}", std::path::MAIN_SEPARATOR, rest.display()),
        _ => p.display().to_string(),
    }
}
