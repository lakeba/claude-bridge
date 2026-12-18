//! Connections between sessions: sockets on Linux, named pipes on Windows. One JSON object a line.
use interprocess::local_socket::{prelude::*, GenericFilePath, ListenerOptions, Stream};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::time::Duration;

fn open(address: &str) -> io::Result<Stream> { Stream::connect(address.to_fs_name::<GenericFilePath>()?) }

/// Runs blocking work with a limit: a pipe whose owner hangs must not hang the bridge.
fn limited<T: Send + 'static>(work: impl FnOnce() -> io::Result<T> + Send + 'static) -> io::Result<T> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || { let _ = tx.send(work()); });
    rx.recv_timeout(Duration::from_secs(5)).unwrap_or_else(|_| Err(io::ErrorKind::TimedOut.into()))
}

/// Whether someone answers at this address.
pub fn probe(address: &str) -> bool {
    let a = address.to_owned();
    limited(move || open(&a).map(drop)).is_ok()
}

/// Sends one message, opened with the session's key when there is one (Windows requires it).
pub fn send(address: &str, token: Option<&str>, line: &str) -> io::Result<()> {
    let mut data = String::new();
    if let Some(t) = token.filter(|_| cfg!(windows)) {
        data = serde_json::json!({"type": "auth", "token": t}).to_string() + "\n";
    }
    data += line;
    data.push('\n');
    let a = address.to_owned();
    limited(move || {
        let mut s = open(&a)?;
        s.write_all(data.as_bytes())?;
        s.flush()?;
        // On Windows, closing right away can discard what the other side hasn't read yet.
        #[cfg(windows)]
        std::thread::sleep(Duration::from_millis(400));
        Ok(())
    })
}

pub struct Listener { pub address: String, stop: Arc<AtomicBool> }

impl Listener {
    /// `on_line` runs on a connection's thread. With `token`, a connection must open with it.
    pub fn start(address: &str, token: Option<String>, max_line: usize, on_line: impl Fn(Vec<u8>) + Send + Sync + 'static) -> io::Result<Listener> {
        #[cfg(unix)]
        {
            if let Some(d) = std::path::Path::new(address).parent() {
                use std::os::unix::fs::DirBuilderExt;
                if !d.exists() { std::fs::DirBuilder::new().mode(0o700).create(d)?; }
            }
            let _ = std::fs::remove_file(address);
        }
        let l = ListenerOptions::new().name(address.to_fs_name::<GenericFilePath>()?).create_sync()?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(address, std::fs::Permissions::from_mode(0o600))?;
        }
        let (stop, handler) = (Arc::new(AtomicBool::new(false)), Arc::new(on_line));
        let stopped = stop.clone();
        std::thread::spawn(move || {
            for conn in l.incoming() {
                if stopped.load(Ordering::Relaxed) { break; }
                let Ok(conn) = conn else { std::thread::sleep(Duration::from_millis(100)); continue };
                let (h, t) = (handler.clone(), token.clone());
                std::thread::spawn(move || read_lines(conn, t, max_line, &*h));
            }
        });
        Ok(Listener { address: address.into(), stop })
    }
}

fn read_lines(conn: Stream, token: Option<String>, max: usize, on_line: &dyn Fn(Vec<u8>)) {
    let mut reader = BufReader::new(conn);
    let mut known = token.is_none();
    loop {
        let mut line = Vec::new();
        match reader.by_ref().take(max as u64 + 1).read_until(b'\n', &mut line) {
            Ok(0) | Err(_) => return,
            Ok(n) if n > max => return, // too long: drop the connection
            Ok(_) => {}
        }
        if !known {
            let v: serde_json::Value = serde_json::from_slice(&line).unwrap_or_default();
            known = v["type"] == "auth" && v["token"].as_str() == token.as_deref();
            if !known { return; }
            continue;
        }
        if !line.iter().all(u8::is_ascii_whitespace) { on_line(line); }
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        let _ = open(&self.address); // wakes the thread, which then closes the listener
        #[cfg(unix)]
        let _ = std::fs::remove_file(&self.address);
    }
}

/// A fresh address for this process's inbox.
pub fn own_address(socket_dir: &std::path::Path) -> String {
    if cfg!(windows) { format!(r"\\.\pipe\LOCAL\cc-msg-{}", uuid::Uuid::new_v4().simple()) }
    else { socket_dir.join(format!("{}.sock", std::process::id())).display().to_string() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    #[test]
    fn lines_arrive_and_keys_are_checked() {
        let dir = tempfile::tempdir().unwrap();
        let address = if cfg!(windows) { own_address(dir.path()) } else { dir.path().join("t.sock").display().to_string() };
        let got = Arc::new(Mutex::new(vec![]));
        let g = got.clone();
        let token = cfg!(windows).then(|| "k".to_string());
        let l = Listener::start(&address, token, 1000, move |line| g.lock().unwrap().push(String::from_utf8(line).unwrap())).unwrap();
        assert!(probe(&address));
        send(&address, Some("k"), "one").unwrap();
        send(&address, Some("k"), "two").unwrap();
        if cfg!(windows) { let _ = send(&address, Some("wrong"), "never"); let _ = send(&address, None, "never"); }
        let _ = send(&address, Some("k"), &"x".repeat(2000));
        std::thread::sleep(Duration::from_millis(500));
        assert_eq!(*got.lock().unwrap(), ["one\n", "two\n"]);
        drop(l);
        std::thread::sleep(Duration::from_millis(200));
        assert!(!probe(&address));
    }
}
