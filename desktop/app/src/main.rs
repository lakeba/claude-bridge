#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! The window and tray icon of Claude Bridge for Linux and Windows. The engine is in ../core.
use bridge_core::bridge::{Bridge, Snapshot, Status};
use bridge_core::config::Config;
use bridge_core::pairing::{self, Pairing};
use bridge_core::profiles::{self, AccountInfo, NewProfile, Profile};
use bridge_core::{package, platform, plugins, sessions, usage};
use serde::Serialize;
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::{AppHandle, Emitter, Manager, State};
use tauri_plugin_autostart::ManagerExt;
use tauri_plugin_notification::NotificationExt;

struct App {
    bridge: Arc<Bridge>,
    pairing: Arc<Pairing>,
    scanner: Mutex<usage::Scanner>,
    /// One plugin change at a time: Claude Code rewrites whole files.
    changing: Mutex<()>,
    /// Plugins that wait for the person, by follower.
    waiting: Mutex<BTreeMap<String, Vec<String>>>,
    tray: Mutex<bool>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> { m.lock().unwrap_or_else(|e| e.into_inner()) }
type Answer<T = ()> = Result<T, String>;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProfileView {
    #[serde(flatten)]
    profile: Profile,
    account: Option<AccountInfo>,
    running: bool,
    folder: Option<String>,
    data_folder: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct View { profiles: Vec<ProfileView>, config: Config, bridge: Snapshot, pairing: pairing::View, has_desktop: bool, has_code: bool, tray: bool, windows: bool, version: &'static str }

fn profile(id: &str) -> Answer<Profile> { profiles::all().into_iter().find(|p| p.id == id).ok_or_else(|| "That profile doesn't exist any more.".into()) }

/// Accounts of the bridge are the profiles that have Claude Code.
fn sync_accounts(bridge: &Bridge) {
    let found: Vec<(PathBuf, String)> = profiles::all().iter().filter_map(|p| Some((p.sessions_dir()?, p.title.clone()))).collect();
    if bridge.config().merge(found.clone()) { let _ = bridge.configure(|c| { c.merge(found); }); }
}

#[tauri::command(async)]
fn view(app: State<App>) -> View {
    sync_accounts(&app.bridge);
    View {
        profiles: profiles::all().into_iter().map(|p| ProfileView {
            account: p.account(), running: p.data_dir.is_some() && profiles::desktop_pid(&p).is_some(),
            folder: p.config_dir.as_deref().map(platform::tildify), data_folder: p.data_dir.as_deref().map(platform::tildify), profile: p,
        }).collect(),
        config: app.bridge.config(), bridge: app.bridge.snapshot(), pairing: app.pairing.view(), has_desktop: platform::claude_desktop().is_some(), has_code: platform::claude_cli().is_some(),
        tray: *lock(&app.tray), windows: cfg!(windows), version: env!("CARGO_PKG_VERSION"),
    }
}

#[tauri::command(async)]
fn create_profile(app: State<App>, handle: AppHandle, request: NewProfile) -> Answer<Vec<String>> {
    let notes = profiles::create(&request)?;
    sync_accounts(&app.bridge);
    rebuild_tray(&handle);
    Ok(notes)
}

#[tauri::command(async)]
fn remove_profile(app: State<App>, handle: AppHandle, id: String, trash_data: bool) -> Answer<Vec<String>> {
    let p = profile(&id)?;
    app.bridge.refresh();
    if app.bridge.snapshot().sessions.iter().any(|s| Some(&s.account) == p.sessions_dir().as_ref()) { return Err(format!("End the Claude Code sessions of {} first.", p.title)); }
    // Leave its folder before it goes to the Trash.
    let dir = p.sessions_dir();
    app.bridge.configure(|c| c.accounts.retain(|a| Some(&a.sessions_dir) != dir.as_ref()))?;
    let result = profiles::remove(&id, trash_data);
    if result.is_ok() {
        let mut f = plugins::load_follows();
        f.retain(|k, v| *k != id && v.leader != id);
        let _ = plugins::save_follows(&f);
    }
    rebuild_tray(&handle);
    result
}

#[tauri::command(async)]
fn open_desktop(id: String) -> Answer { profiles::open_desktop(&profile(&id)?, None) }
#[tauri::command(async)]
fn open_terminal(id: String) -> Answer { profiles::open_terminal(&profile(&id)?) }

#[tauri::command(async)]
fn allow_session(app: State<App>, account: PathBuf, name: String, allowed: bool) -> Answer {
    app.bridge.configure(|c| if let Some(a) = c.accounts.iter_mut().find(|a| a.sessions_dir == account) {
        a.allowed_sessions.retain(|n| *n != name);
        if allowed { a.allowed_sessions.push(name); }
    })
}

#[tauri::command(async)]
fn enable_account(app: State<App>, account: PathBuf, enabled: bool) -> Answer {
    app.bridge.configure(|c| if let Some(a) = c.accounts.iter_mut().find(|a| a.sessions_dir == account) { a.enabled = enabled; })
}

#[tauri::command(async)]
fn set_bridge(app: State<App>, enabled: Option<bool>, name: Option<String>) -> Answer {
    let name = name.map(|n| n.trim().to_owned());
    if name.as_ref().is_some_and(|n| n.is_empty() || n.chars().count() > 60 || n.chars().any(|c| c.is_control() || "@:/<>\"".contains(c))) {
        return Err("Use up to 60 characters, without @ : / < > or quotes.".into());
    }
    app.bridge.configure(|c| { c.enabled = enabled.unwrap_or(c.enabled);
        if let Some(n) = name { c.bridge_name = n; }
    })
}

#[tauri::command(async)]
fn trust_versions(app: State<App>) -> Answer {
    let s = app.bridge.snapshot();
    app.bridge.configure(|c| for v in s.sessions.iter().filter_map(|s| s.version.clone()) { if !c.trusted_versions.contains(&v) { c.trusted_versions.push(v); } })
}

#[tauri::command(async)]
fn set_budget(app: State<App>, id: String, dollars: Option<f64>) -> Answer {
    app.bridge.configure(|c| { match dollars.filter(|d| d.is_finite() && *d > 0.0) { Some(d) => { c.budgets.insert(id, d); } None => { c.budgets.remove(&id); } } })
}

#[tauri::command(async)]
fn send_message(app: State<App>, account: PathBuf, pid: u32, text: String) -> Answer {
    if text.trim().is_empty() { return Err("Write a message first.".into()); }
    app.bridge.send_from_user(&account, pid, text.trim())
}

#[derive(Serialize)]
struct UsageView { id: String, title: String, report: usage::Report, budget: Option<f64> }

#[tauri::command(async)]
fn usage_report(app: State<App>) -> Vec<UsageView> {
    let (mut scanner, config, today) = (lock(&app.scanner), app.bridge.config(), chrono::Local::now().date_naive());
    profiles::all().into_iter().filter_map(|p| {
        let records = scanner.scan(p.config_dir.as_ref()?);
        Some(UsageView { report: usage::report(&records, today), budget: config.budgets.get(&p.id).copied(), id: p.id, title: p.title })
    }).collect()
}

// MARK: Sessions and other computers

#[derive(Serialize)]
struct SessionsOf { id: String, title: String, sessions: Vec<sessions::Candidate> }

#[tauri::command(async)]
fn movable_sessions(app: State<App>) -> Vec<SessionsOf> {
    let live = app.bridge.snapshot().sessions;
    profiles::all().into_iter().filter(|p| p.config_dir.is_some()).map(|p| SessionsOf { sessions: sessions::candidates(&p, &live), id: p.id, title: p.title }).collect()
}

#[tauri::command(async)]
fn move_session(app: State<App>, session: String, from: String, to: String) -> Answer<String> {
    app.bridge.refresh();
    let (from, to) = (profile(&from)?, profile(&to)?);
    let c = sessions::candidates(&from, &app.bridge.snapshot().sessions).into_iter().find(|c| c.id == session).ok_or("That session isn't there any more.")?;
    sessions::move_to(&c, &from, &to)
}

#[tauri::command(async)]
fn pair_invite(app: State<App>) -> Answer { app.pairing.create_invite() }
#[tauri::command(async)]
fn pair_allow(app: State<App>, yes: bool) -> Answer { app.pairing.allow(yes) }
#[tauri::command(async)]
fn pair_cancel(app: State<App>) { app.pairing.cancel(); }
#[tauri::command(async)]
fn pair_join(app: State<App>, link: String) -> Answer { app.pairing.join(&link) }
#[tauri::command(async)]
fn pair_code(app: State<App>, code: String) -> Answer { app.pairing.enter_code(&code) }
#[tauri::command(async)]
fn pair_end(app: State<App>, pair: String) -> Answer { app.pairing.unpair(&pair) }
#[tauri::command(async)]
fn pair_let_bring(app: State<App>, pair: String, on: bool) -> Answer { app.pairing.set_allow(&pair, on) }
#[tauri::command(async)]
fn remote_sessions(app: State<App>) -> Answer { app.pairing.ask_sessions() }
/// Asks about the project, and says where it would go here.
#[tauri::command(async)]
fn remote_project(app: State<App>, pair: String, session: String, cwd: String) -> Answer<PathBuf> { app.pairing.ask_project(&pair, &session)?; Ok(package::suggest_folder(&cwd)) }
#[tauri::command(async)]
#[allow(clippy::too_many_arguments)]
fn bring_session(app: State<App>, pair: String, session: String, project: bool, secrets: bool, stop: bool, dest: String, to: String) -> Answer {
    app.pairing.bring(pairing::Bring { pair, session, include_project: project, include_secrets: secrets, stop_original: stop, dest: dest.trim().to_owned(), profile: to })
}
#[tauri::command(async)]
fn clear_transfers(app: State<App>) { app.pairing.clear_transfers(); }
/// A pairing link this app was opened with.
#[tauri::command]
fn opened_link(link: State<OpenedLink>) -> Option<String> { lock(&link.0).take() }

struct OpenedLink(Mutex<Option<String>>);
fn link_argument(args: &[String]) -> Option<String> { args.iter().find(|a| a.starts_with("claudebridge://pair/")).cloned() }

// MARK: Plugins

#[derive(Serialize)]
struct PluginColumn { id: String, title: String, plugins: Vec<plugins::Plugin>, follows: Option<String>, waiting: Vec<String>, /** What each plugin of the others would do here, by `profile id` then `plugin id`. */ moves: BTreeMap<String, BTreeMap<String, plugins::Move>> }

#[tauri::command(async)]
fn plugin_board(app: State<App>) -> Vec<PluginColumn> {
    let all: Vec<(Profile, Vec<plugins::Plugin>)> = profiles::all().into_iter().filter(|p| p.config_dir.is_some()).map(|p| { let l = plugins::of(&p); (p, l) }).collect();
    let (follows, waiting) = (plugins::load_follows(), lock(&app.waiting).clone());
    all.iter().map(|(p, list)| {
        let markets = p.config_dir.as_deref().map(plugins::marketplaces).unwrap_or_default();
        PluginColumn {
            id: p.id.clone(), title: p.title.clone(), plugins: list.clone(), follows: follows.get(&p.id).map(|f| f.leader.clone()), waiting: waiting.get(&p.id).cloned().unwrap_or_default(),
            moves: all.iter().filter(|(q, _)| q.id != p.id).map(|(q, theirs)| (q.id.clone(), theirs.iter().map(|x| (x.id.clone(), plugins::plan_move(x, list, &markets))).collect())).collect(),
        }
    }).collect()
}

#[tauri::command(async)]
fn plugin_copy(app: State<App>, plugin: String, from: String, to: String, approved: bool) -> Answer<plugins::Receipt> {
    let _one = lock(&app.changing);
    let (from, to) = (profile(&from)?, profile(&to)?);
    let p = plugins::of(&from).into_iter().find(|p| p.id == plugin).ok_or("That plugin isn't there any more.")?;
    plugins::copy(&p, &to, approved)
}
#[tauri::command(async)]
fn plugin_update(app: State<App>, plugin: String, of: String, approved: bool) -> Answer<bool> { let _one = lock(&app.changing); plugins::update(&plugin, &profile(&of)?, approved) }
#[tauri::command(async)]
fn plugin_enable(app: State<App>, plugin: String, of: String, on: bool) -> Answer { let _one = lock(&app.changing); plugins::set_enabled(&plugin, on, &profile(&of)?) }
#[tauri::command(async)]
fn plugin_remove(app: State<App>, plugin: String, of: String) -> Answer { let _one = lock(&app.changing); plugins::remove(&plugin, &profile(&of)?) }
#[tauri::command(async)]
fn plugin_undo(app: State<App>, receipt: plugins::Receipt, of: String) -> Answer { let _one = lock(&app.changing); plugins::undo(&receipt, &profile(&of)?) }

#[tauri::command(async)]
fn plugin_follow(app: State<App>, follower: String, leader: Option<String>) -> Answer {
    let mut rules = plugins::load_follows();
    match leader {
        Some(l) if !plugins::may_follow(&follower, &l, &rules) => return Err("These two would follow each other in a circle.".into()),
        Some(l) => { rules.insert(follower.clone(), plugins::Follow { leader: l, ..Default::default() }); }
        None => { rules.remove(&follower); lock(&app.waiting).remove(&follower); }
    }
    plugins::save_follows(&rules)?;
    apply_follows(&app)
}

#[tauri::command(async)]
fn plugin_approve(app: State<App>, follower: String, plugin: String, yes: bool) -> Answer {
    let mut rules = plugins::load_follows();
    let rule = rules.get_mut(&follower).ok_or("This profile doesn't follow another one.")?;
    if yes { rule.approved.insert(plugin); } else { rule.skipped.insert(plugin); }
    plugins::save_follows(&rules)?;
    apply_follows(&app)
}

fn apply_follows(app: &App) -> Answer {
    let _one = lock(&app.changing);
    let all = profiles::all();
    let mut problem = None;
    for id in plugins::load_follows().into_keys() {
        // Read again for each: the person may have changed the rules meanwhile.
        let mut rules = plugins::load_follows();
        let Some(rule) = rules.get_mut(&id) else { continue };
        let (Some(f), Some(l)) = (all.iter().find(|p| p.id == id), all.iter().find(|p| p.id == rule.leader)) else { continue };
        let before = rule.clone();
        match rule.apply(l, f) { Ok((_, w)) => { lock(&app.waiting).insert(id.clone(), w); } Err(e) => problem = Some(format!("{}: {e}", f.title)) }
        // Also after a failure: what was installed must stay known as this rule's.
        if *rule != before { plugins::save_follows(&rules)?; }
    }
    problem.map_or(Ok(()), Err)
}

// MARK: Start, tray and quitting

#[tauri::command(async)]
fn autostart(handle: AppHandle, on: Option<bool>) -> Answer<bool> {
    let a = handle.autolaunch();
    if let Some(on) = on { if on { a.enable() } else { a.disable() }.map_err(|e| format!("That couldn't be changed: {e}"))?; }
    a.is_enabled().map_err(|e| e.to_string())
}

#[tauri::command]
fn quit(handle: AppHandle) { handle.exit(0); }

fn show(handle: &AppHandle) {
    if let Some(w) = handle.get_webview_window("main") { let _ = w.show(); let _ = w.unminimize(); let _ = w.set_focus(); }
}

fn tray_menu(handle: &AppHandle) -> tauri::Result<Menu<tauri::Wry>> {
    let menu = Menu::with_items(handle, &[&MenuItem::with_id(handle, "show", "Open Claude Bridge", true, None::<&str>)?, &PredefinedMenuItem::separator(handle)?])?;
    for p in profiles::all() {
        let sub = Submenu::new(handle, &p.title, true)?;
        if p.data_dir.is_some() && platform::claude_desktop().is_some() { sub.append(&MenuItem::with_id(handle, format!("desktop:{}", p.id), "Open Claude", true, None::<&str>)?)?; }
        if p.config_dir.is_some() && platform::claude_cli().is_some() { sub.append(&MenuItem::with_id(handle, format!("terminal:{}", p.id), "Open Claude Code", true, None::<&str>)?)?; }
        if !sub.items()?.is_empty() { menu.append(&sub)?; }
    }
    menu.append(&PredefinedMenuItem::separator(handle)?)?;
    menu.append(&MenuItem::with_id(handle, "quit", "Quit", true, None::<&str>)?)?;
    Ok(menu)
}

fn rebuild_tray(handle: &AppHandle) {
    let h = handle.clone();
    // Menus belong to the main thread.
    let _ = handle.run_on_main_thread(move || if let (Some(t), Ok(m)) = (h.tray_by_id("main"), tray_menu(&h)) { let _ = t.set_menu(Some(m)); });
}

fn make_tray(handle: &AppHandle) -> tauri::Result<()> {
    let mut t = tauri::tray::TrayIconBuilder::with_id("main").tooltip(bridge_core::NAME).menu(&tray_menu(handle)?).show_menu_on_left_click(false)
        .on_menu_event(|h, e| {
            let id = e.id().as_ref().to_owned();
            match id.as_str() {
                "show" => show(h),
                "quit" => h.exit(0),
                _ => {
                    let h = h.clone();
                    std::thread::spawn(move || {
                        let r = id.split_once(':').map_or(Ok(()), |(k, p)| profile(p).and_then(|p| if k == "desktop" { profiles::open_desktop(&p, None) } else { profiles::open_terminal(&p) }));
                        if let Err(e) = r { let _ = h.notification().builder().title(bridge_core::NAME).body(e).show(); }
                    });
                }
            }
        })
        .on_tray_icon_event(|t, e| if let tauri::tray::TrayIconEvent::Click { button: tauri::tray::MouseButton::Left, button_state: tauri::tray::MouseButtonState::Up, .. } = e { show(t.app_handle()) });
    if let Some(i) = handle.default_window_icon() { t = t.icon(i.clone()); }
    t.build(handle).map(drop)
}

/// `--open work`, from a profile's Start menu shortcut.
fn open_argument(args: &[String]) -> Option<String> { args.iter().position(|a| a == "--open").and_then(|i| args.get(i + 1)).cloned() }

fn main() {
    if cfg!(target_os = "macos") && std::env::var_os("CLAUDE_BRIDGE_DEV").is_none() {
        eprintln!("On a Mac, use the Mac app. (For development: CLAUDE_BRIDGE_DEV=1 with HOME set to a test folder.)");
        std::process::exit(1);
    }
    let args: Vec<String> = std::env::args().collect();
    if let Some(name) = open_argument(&args) {
        let r = profile(&name).and_then(|p| profiles::open_desktop(&p, None));
        if let Err(e) = &r { eprintln!("{e}"); }
        std::process::exit(i32::from(r.is_err()));
    }
    let hidden = args.iter().any(|a| a == "--hidden");
    let link = link_argument(&args);
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|h, args, _| {
            if let (Some(l), Some(s)) = (link_argument(&args), h.try_state::<OpenedLink>()) { *lock(&s.0) = Some(l); let _ = h.emit("link", ()); }
            show(h);
        }))
        .plugin(tauri_plugin_autostart::init(tauri_plugin_autostart::MacosLauncher::LaunchAgent, Some(vec!["--hidden"])))
        .plugin(tauri_plugin_notification::init())
        .invoke_handler(tauri::generate_handler![view, create_profile, remove_profile, open_desktop, open_terminal, allow_session, enable_account, set_bridge, trust_versions,
            set_budget, send_message, usage_report, plugin_board, plugin_copy, plugin_update, plugin_enable, plugin_remove, plugin_undo, plugin_follow, plugin_approve, autostart, quit,
            movable_sessions, move_session, pair_invite, pair_allow, pair_cancel, pair_join, pair_code, pair_end, pair_let_bring, remote_sessions, remote_project, bring_session,
            clear_transfers, opened_link])
        .manage(OpenedLink(Mutex::new(link)))
        .setup(move |a| {
            let handle = a.handle().clone();
            let (h, seen) = (handle.clone(), Mutex::new((None, None)));
            let bridge = Bridge::start(Config::load(), move |s| {
                let _ = h.emit("changed", ());
                let news = {
                    let mut seen = lock(&seen);
                    let (answer, state) = (s.inbox.first().map(|r| r.time), Some(s.status.clone()));
                    let reply = s.inbox.first().filter(|r| seen.0 != Some(r.time)).map(|r| (format!("{} answered", r.from), r.text.chars().take(200).collect::<String>()));
                    let paused = match &s.status { Status::Paused(why) if seen.1 != state => Some(("The bridge is paused".to_owned(), why.clone())), _ => None };
                    *seen = (answer, state);
                    reply.or(paused)
                };
                if let Some((title, body)) = news { let _ = h.notification().builder().title(title).body(body).show(); }
            });
            // Some Linux desktops have no tray: the window then stays the way in.
            let tray = make_tray(&handle).is_ok();
            let h = handle.clone();
            let pairing = Pairing::start(env!("RELAY_URL"), env!("RELAY_KEY"), env!("PAIRING_PAGE"), env!("CARGO_PKG_VERSION"), bridge.clone(), move |news| {
                let _ = h.emit("changed", ());
                if let Some((title, body)) = news { let _ = h.notification().builder().title(title).body(body).show(); }
            });
            a.manage(App { bridge, pairing, scanner: Mutex::default(), changing: Mutex::default(), waiting: Mutex::default(), tray: Mutex::new(tray) });
            let h = handle.clone();
            std::thread::spawn(move || for n in (0u32..40).cycle() {
                let app = h.state::<App>();
                sync_accounts(&app.bridge);
                sessions::apply_pending();
                if n == 0 { let _ = apply_follows(&app); } // every 10 minutes
                std::thread::sleep(Duration::from_secs(15));
            });
            if !hidden { show(&handle); }
            Ok(())
        })
        .on_window_event(|w, e| if let tauri::WindowEvent::CloseRequested { api, .. } = e { api.prevent_close(); let _ = w.hide(); })
        .build(tauri::generate_context!()).expect("the app couldn't start")
        .run(|h, e| if let tauri::RunEvent::Exit = e { if let Some(a) = h.try_state::<App>() { a.bridge.stop(); } });
}
