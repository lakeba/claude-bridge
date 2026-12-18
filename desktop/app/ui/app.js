"use strict";
const { invoke } = window.__TAURI__.core;
const $ = (id) => document.getElementById(id);

/** Builds an element. Text always goes in as text: names come from other programs. */
function h(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k === "class" || k === "style" || k.includes("-") || k === "for" || k === "role") e.setAttribute(k, v);
    else e[k] = v;
  }
  e.append(...children.flat(Infinity).filter((c) => c !== null && c !== undefined && c !== false));
  return e;
}
const button = (text, onclick, cls = "", more = {}) => h("button", { class: `b ${cls}`, type: "button", onclick, ...more }, text);
const money = (n) => "$" + n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const short = (n) => n >= 1e9 ? (n / 1e9).toFixed(1) + "B" : n >= 1e6 ? (n / 1e6).toFixed(1) + "M" : n >= 1e3 ? (n / 1e3).toFixed(1) + "K" : String(n);
const time = (t) => new Date(t).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
const plural = (n, w) => `${n} ${w}${n === 1 ? "" : "s"}`;

let view = null, tab = "profiles", movable = null, usage = null, board = null, auto = false, busy = "", seen = 0, drag = null;

let toastTimer;
function toast(text, action) {
  clearTimeout(toastTimer);
  $("toast").replaceChildren(h("span", {}, String(text)), action ? h("button", { onclick: () => { $("toast").replaceChildren(); action.run(); } }, action.label) : "");
  toastTimer = setTimeout(() => $("toast").replaceChildren(), action ? 12000 : 6000);
}
async function call(name, args) {
  try { return { value: await invoke(name, args) }; } catch (e) { toast(e); return { failed: true }; }
}
async function act(name, args, done) {
  const r = await call(name, args);
  await refresh(true);
  if (!r.failed && done) toast(done);
  return r;
}

// Dialogs

function ask(title, body, yes, run, { danger = false, check } = {}) {
  const d = $("dialog"), problem = h("p", { class: "bad", role: "alert" });
  const ok = h("button", { class: `b main`, type: "submit" }, yes);
  d.replaceChildren(h("form", { onsubmit: async (e) => {
    e.preventDefault();
    const p = check && check();
    if (p) { problem.textContent = p; return; }
    ok.disabled = true; problem.textContent = "";
    try { await run(); d.close(); } catch (err) { problem.textContent = String(err); } finally { ok.disabled = false; }
  } }, h("h1", {}, title), body, problem, h("div", { class: "buttons" }, button("Cancel", () => d.close()), ok)));
  if (danger) ok.style.background = "var(--bad)";
  d.showModal();
}
const checkbox = (text, checked, more = {}) => { const i = h("input", { type: "checkbox", checked, ...more }); return { input: i, label: h("label", { class: "check" }, i, text) }; };

function newProfile() {
  const name = h("input", { type: "text", id: "name", placeholder: "work", autocomplete: "off", spellcheck: false });
  const desktop = checkbox("The Claude desktop app", view.hasDesktop, { disabled: !view.hasDesktop }), code = checkbox("Claude Code", true);
  const copy = checkbox("Copy my setup: settings, skills, plugins, MCP servers", true);
  ask("New account", [
    h("p", { class: "soft" }, "It gets its own folders, so you can sign in with another Claude account. Your conversations and sign-ins are never copied."),
    h("label", { for: "name" }, "Name"), name, h("p", { class: "soft small" }, "For example work, personal or client-acme."),
    desktop.label, !view.hasDesktop && h("p", { class: "soft small" }, "Claude's desktop app isn't installed here."), code.label, copy.label,
  ], "Create", async () => {
    const notes = await invoke("create_profile", { request: { name: name.value, desktop: desktop.input.checked, code: code.input.checked, copySetup: copy.input.checked } });
    await refresh(true);
    toast(notes.join(" "));
  });
}

function removeProfile(p) {
  const trash = checkbox(`Also move its folders to the ${view.windows ? "Recycle Bin" : "Trash"}: conversations, settings and sign-in`, false);
  ask(`Remove ${p.title}?`, [h("p", {}, "Its launcher and command go away. Its folders stay, unless you choose otherwise."), trash.label], "Remove", async () => {
    const notes = await invoke("remove_profile", { id: p.id, trashData: trash.input.checked });
    await refresh(true);
    toast([`Removed ${p.title}.`, ...notes].join(" "));
  }, { danger: true });
}

function writeTo(s) {
  const text = h("textarea", { rows: 5, "aria-label": "Message" });
  ask(`Message to ${s.name}`, [h("p", { class: "soft" }, "Its answer shows up under Messages."), text], "Send", async () => {
    await invoke("send_message", { account: s.account, pid: s.pid, text: text.value });
    toast(`Sent to ${s.name}.`);
  });
}

// Pages

const label = (dir) => (view.config.accounts.find((a) => a.sessionsDir === dir) || {}).label || "?";
const status = () => {
  const s = view.bridge.status;
  return { starting: ["Starting", "wait"], off: ["Off", ""], waiting: [s.detail, "wait"], running: ["Running", "on"], paused: ["Paused", "wait"], failed: [s.detail, ""] }[s.state];
};

const pages = {
  profiles: { title: "Accounts", draw: () => [
    h("div", { class: "head" }, h("div", {}, h("h1", {}, "Accounts"), h("p", { class: "soft" }, "Each account has its own Claude, with its own sign-in.")), button("New account…", newProfile, "main")),
    !view.hasCode && !view.hasDesktop && h("div", { class: "banner" }, "Claude isn't installed on this computer yet. Install the desktop app or Claude Code, then come back."),
    view.profiles.map((p) => h("section", { class: "card" }, h("div", { class: "row" },
      h("span", { class: `dot ${p.running ? "on" : ""}`, title: p.running ? "The desktop app is open" : "The desktop app isn't open" }),
      h("div", { class: "grow" }, h("b", {}, p.title), p.account?.plan ? [" ", h("span", { class: "tag" }, p.account.plan)] : "",
        h("div", { class: "soft small wrap" }, p.account?.email || (p.configDir ? "Not signed in to Claude Code" : "Desktop app only")),
        h("div", { class: "soft small wrap" }, [p.command && `Command: ${p.command}`, p.folder].filter(Boolean).join(" · "))),
      p.dataDir && view.hasDesktop && button("Open Claude", () => act("open_desktop", { id: p.id })),
      p.configDir && view.hasCode && button("Open Claude Code", () => act("open_terminal", { id: p.id })),
      !p.isDefault && button("Remove…", () => removeProfile(p), "danger", { "aria-label": `Remove ${p.title}` })))),
  ] },

  bridge: { title: "Bridge", draw: () => {
    const b = view.bridge, c = view.config, [text, dot] = status();
    return [
      h("div", { class: "head" }, h("div", {}, h("h1", {}, "Bridge"), h("p", { class: "soft" }, "Lets the Claude Code sessions you allow write to sessions of your other accounts.")),
        button(c.enabled ? "Turn off" : "Turn on", () => act("set_bridge", { enabled: !c.enabled }), c.enabled ? "" : "main")),
      h("div", { class: "card row" }, h("span", { class: `dot ${dot}` }), h("div", { class: "grow" }, h("b", {}, text), h("div", { class: "soft small" },
        b.status.state === "running" ? `In ${b.joined.join(" and ")} as “${c.bridgeName}”. ${b.forwarded} passed on, ${b.rejected} refused.` : b.status.state === "paused" ? b.status.detail : "")),
        b.status.state === "paused" && button("Trust this version", () => act("trust_versions"))),
      h("h2", {}, "Sessions"),
      b.sessions.length === 0 ? h("p", { class: "soft" }, "No Claude Code session is open. Open one in each account, and they show up here.") :
      h("div", { class: "card list" }, b.sessions.map((s) => {
        const allowed = (c.accounts.find((a) => a.sessionsDir === s.account)?.allowedSessions || []).includes(s.name);
        const box = checkbox("May use the bridge", allowed, { "data-key": `${s.account}/${s.pid}`, "aria-label": `${s.name} may use the bridge`, onchange: (e) => act("allow_session", { account: s.account, name: s.name, allowed: e.target.checked }) });
        return h("div", { class: "row" }, h("div", { class: "grow" }, h("b", {}, s.name), " ", h("span", { class: "tag" }, label(s.account)), h("div", { class: "soft small wrap" }, [s.status, s.cwd].filter(Boolean).join(" · "))),
          box.label, b.status.state === "running" && s.address && button("Write…", () => writeTo(s), "", { "aria-label": `Write to ${s.name}` }));
      })),
      h("p", { class: "soft small" }, `To write from one session to another, tell Claude: send “@Session name: your message” to “${c.bridgeName}”.`),
      h("h2", {}, "Accounts on the bridge"),
      h("div", { class: "card" }, c.accounts.filter((a) => view.profiles.some((p) => p.title === a.label)).map((a) => checkbox(a.label, a.enabled, { "data-key": `acc/${a.label}`, onchange: (e) => act("enable_account", { account: a.sessionsDir, enabled: e.target.checked }) }).label)),
      b.events.length > 0 && [h("h2", {}, "Activity"), h("div", { class: "card list" }, b.events.slice(0, 40).map((e) => h("div", { class: "row small" }, h("span", { class: "soft" }, time(e.time)), h("span", { class: `grow wrap ${e.kind === "rejected" || e.kind === "error" ? "bad" : ""}` }, e.text))))],
    ];
  } },

  messages: { title: "Messages", badge: () => Math.max(0, view.bridge.inbox.length - seen), draw: () => [
    h("div", { class: "head" }, h("div", {}, h("h1", {}, "Messages"), h("p", { class: "soft" }, "Answers to what you wrote from here. They are kept until you quit."))),
    view.bridge.inbox.length === 0 ? h("p", { class: "soft" }, "Nothing yet. Write to a session from the Bridge page.") :
      view.bridge.inbox.map((m) => h("article", { class: "card" }, h("div", { class: "row" }, h("b", {}, m.from), h("span", { class: "tag" }, m.account), h("span", { class: "soft small" }, time(m.time))),
        h("p", { class: "wrap", style: "white-space: pre-wrap; margin: 8px 0 0" }, m.text))),
  ] },

  sessions: { title: "Sessions", load: async () => { movable = (await call("movable_sessions")).value || movable || []; }, draw: () => [
    h("div", { class: "head" }, h("div", {}, h("h1", {}, "Sessions"), h("p", { class: "soft" }, "Go on with a session in another account."))),
    !movable ? h("p", { class: "soft" }, "Reading…") : movable.map((m) => [h("h2", {}, m.title),
      m.sessions.length === 0 ? h("p", { class: "soft" }, "No sessions.") : h("div", { class: "card list" }, m.sessions.slice(0, 50).map((s) => h("div", { class: "row" },
        h("span", { class: `dot ${{ running: "on", busy: "wait" }[s.state] || ""}`, title: s.state }),
        h("div", { class: "grow" }, h("b", {}, s.title), h("div", { class: "soft small wrap" }, [s.cwd, new Date(s.lastActivity).toLocaleString([], { dateStyle: "medium", timeStyle: "short" })].join(" · "))),
        movable.length > 1 && button("Move…", () => moveSession(s, m), "", { disabled: s.state === "busy", title: s.state === "busy" ? "Claude is working in it" : "", "aria-label": `Move ${s.title}` }))))]),
  ] },

  computers: { title: "Computers", load: async () => { if (view.pairing.paired.length) await call("remote_sessions"); }, draw: () => {
    const p = view.pairing;
    return [
      h("div", { class: "head" }, h("div", {}, h("h1", {}, "Computers"), h("p", { class: "soft" }, "Pair with Claude Bridge on another computer, Mac, Windows or Linux, and bring its sessions here.")),
        p.available && h("div", { class: "row" }, button("Open a link…", () => joinLink("")), button("Invite…", () => act("pair_invite"), "main"))),
      !p.available && h("div", { class: "banner" }, "Pairing isn't set up in this build."),
      p.problem && h("div", { class: "banner", role: "alert" }, p.problem),
      inviteCard(p), joinCard(p),
      p.transfers.length > 0 && [h("h2", {}, "Transfers"), p.transfers.map((t) => h("div", { class: "card" }, h("b", {}, `${t.title} from ${t.peer}`), t.steps.map((s) => h("div", { class: "small wrap" }, `✓ ${s}`)),
        t.current && h("div", { class: "small soft" }, t.current), t.error && h("div", { class: "small bad wrap", role: "alert" }, t.error))), p.transfers.some((t) => t.finished) && button("Clear", () => act("clear_transfers"))],
      p.paired.length === 0 && h("p", { class: "soft" }, "No computer is paired yet. Click Invite on the computer that has the sessions, and open the link on the other one."),
      p.paired.map((m) => [h("h2", {}, m.peerName, " ", h("span", { class: `dot ${p.online.includes(m.peerID) ? "on" : ""}` }), h("span", { class: "soft small" }, p.online.includes(m.peerID) ? " online" : " not online")),
        h("div", { class: "card list" }, (p.sessions[m.pairID] || []).map((s) => h("div", { class: "row" }, h("div", { class: "grow" }, h("b", {}, s.title), " ", h("span", { class: "tag" }, s.profile), h("div", { class: "soft small wrap" }, [s.state, s.cwd].join(" · "))),
          button("Bring here…", () => bringHere(m, s), "", { "aria-label": `Bring ${s.title} here` }))),
          (p.sessions[m.pairID] || []).length === 0 && h("div", { class: "row soft" }, p.online.includes(m.peerID) ? "Asking for its sessions…" : "Its sessions show up when it is online."),
          h("div", { class: "row" }, h("div", { class: "grow" }, checkbox(`${m.peerName} may bring sessions from here`, m.allowPeerToBring, { "data-key": `let/${m.pairID}`, onchange: (e) => act("pair_let_bring", { pair: m.pairID, on: e.target.checked }) }).label),
            button("Unpair…", () => ask(`Unpair ${m.peerName}?`, h("p", {}, "Neither computer can then see the other's sessions. Nothing that was brought over changes."), "Unpair", async () => { await invoke("pair_end", { pair: m.pairID }); await refresh(true); }, { danger: true }), "danger")))]),
    ];
  } },

  usage: { title: "Usage", load: async () => { usage = (await call("usage_report")).value || usage || []; }, draw: () => [
    h("div", { class: "head" }, h("div", {}, h("h1", {}, "Usage"), h("p", { class: "soft" }, "What Claude Code used on this computer, at API prices. With a subscription you don't pay these amounts."))),
    !usage ? h("p", { class: "soft" }, "Reading…") : usage.map((u) => {
      const r = u.report, top = Math.max(...r.days.map((d) => d[1]), 0.01);
      const table = (name, rows) => rows.length > 0 && [h("h2", {}, name), h("table", {}, rows.slice(0, 6).map((m) => h("tr", {}, h("td", {}, m.name), h("td", { class: "soft" }, `${short(m.tokens)} tokens`), h("td", {}, m.unpriced === m.replies ? "no price" : money(m.cost)))))];
      return h("section", { class: "card" }, h("div", { class: "row" }, h("b", { class: "grow" }, u.title), button(u.budget ? "Change budget…" : "Set a weekly budget…", () => budget(u))),
        r.month.replies === 0 ? h("p", { class: "soft", style: "margin: 8px 0 0" }, "Nothing in the last 30 days.") : [
        u.budget && [h("div", { class: "meter" }, h("i", { style: `width:${Math.min(100, r.budget_week / u.budget * 100)}%` })), h("p", { class: `small ${r.budget_week > u.budget ? "bad" : "soft"}` }, `${money(r.budget_week)} of ${money(u.budget)} since Monday`)],
        h("div", { class: "numbers", style: "margin-top: 12px" }, [["Today", r.today], ["7 days", r.week], ["30 days", r.month]].map(([n, t]) => h("div", {}, h("span", { class: "soft small" }, n), h("strong", {}, money(t.cost)), h("span", { class: "soft small" }, `${short(t.tokens)} tokens`)))),
        h("div", { class: "bars", role: "img", "aria-label": `Cost of each of the last 30 days, at most ${money(top)}` }, r.days.map((d) => h("i", { style: `height:${d[1] / top * 100}%`, title: `${d[0]}: ${money(d[1])}` }))),
        h("div", { class: "row small soft" }, h("span", { class: "grow" }, r.days[0][0]), h("span", {}, "Today")),
        table("Models", r.models), table("Projects", r.projects)]);
    }),
  ] },

  plugins: { title: "Plugins", load: async () => { board = (await call("plugin_board")).value || board || []; }, draw: () => [
    h("div", { class: "head" }, h("div", {}, h("h1", {}, "Plugins"), h("p", { class: "soft" }, "Drag a plugin to another account to copy it there, or use its menu.")), busy && h("span", { class: "soft", role: "status" }, busy)),
    !board ? h("p", { class: "soft" }, "Reading…") : board.length < 2 ? h("p", { class: "soft" }, "With a second account, you can copy plugins between them here.") : h("div", { class: "board" }, board.map(column)),
  ] },

  settings: { title: "Settings", load: async () => { auto = (await call("autostart", { on: null })).value || false; }, draw: () => {
    const name = h("input", { type: "text", value: view.config.bridgeName, "aria-label": "Name of the bridge", style: "max-width: 280px", "data-key": "bridge-name" });
    return [h("h1", {}, "Settings"),
      h("div", { class: "card" }, checkbox("Start when I sign in to this computer", auto, { "data-key": "auto", onchange: async (e) => { auto = (await call("autostart", { on: e.target.checked })).value ?? auto; draw(); } }).label,
        h("p", { class: "soft small" }, view.tray ? "Closing the window leaves the app running in the tray. If your desktop shows no tray, open the app again to get the window back." : "Closing the window leaves the app running. Open the app again to get the window back.")),
      h("div", { class: "card" }, h("b", {}, "Name of the bridge"), h("p", { class: "soft small" }, "Your sessions see the bridge under this name."), h("div", { class: "row" }, h("div", {}, name), button("Save", () => act("set_bridge", { name: name.value }, "Saved.")))),
      h("div", { class: "card row" }, h("div", { class: "grow" }, h("b", {}, `Claude Bridge ${view.version}`), h("div", { class: "soft small" }, "Free and open source. Not made by or affiliated with Anthropic.")), button("Quit", () => invoke("quit"), "danger"))];
  } },
};

function budget(u) {
  const n = h("input", { type: "number", min: "0", step: "1", value: u.budget || "", "aria-label": "Dollars a week" });
  ask(`Weekly budget for ${u.title}`, [h("p", { class: "soft" }, "In dollars, from Monday. It only shows how far you are; it stops nothing. Leave it empty for none."), n], "Save", async () => {
    await invoke("set_budget", { id: u.id, dollars: n.value ? Number(n.value) : null });
    await refresh(true); await load();
  });
}

// Moving and bringing sessions

const accountChoice = (list) => h("select", { "aria-label": "Account" }, list.map((p) => h("option", { value: p.id }, p.title)));

function moveSession(s, from) {
  const to = accountChoice(movable.filter((m) => m.id !== from.id));
  ask(`Move ${s.title}`, [h("label", {}, "To the account", to), h("p", { class: "soft small", style: "margin-top: 10px" },
    "The whole conversation goes along, and its first reply there uses more than usual. Here the session is stopped, and leaves Claude's sidebar once that app has been closed. Its history stays.")], "Move", async () => {
    const done = await invoke("move_session", { session: s.id, from: from.id, to: to.value });
    await load(); toast(done + ".");
  });
}

function bringHere(m, s) {
  const to = accountChoice(view.profiles.filter((p) => p.configDir)), dest = h("input", { type: "text", id: "dest", spellcheck: false });
  const project = checkbox("Bring the project too", true), secrets = checkbox("Also its .env files and keys", false), stop = checkbox(`Stop it on ${m.peerName}`, true);
  invoke("remote_project", { pair: m.pairID, session: s.cliSessionId, cwd: s.cwd }).then((d) => { if (!dest.value) dest.value = d; }).catch(toast);
  ask(`Bring ${s.title} here`, [h("label", {}, "Account", to), h("label", { for: "dest", style: "display: block; margin-top: 10px" }, "Folder"), dest,
    h("p", { class: "soft small" }, "Nothing here is overwritten: if the project is already there, the work arrives as a new git branch."), project.label, secrets.label, stop.label], "Bring here", async () => {
    await invoke("bring_session", { pair: m.pairID, session: s.cliSessionId, project: project.input.checked, secrets: secrets.input.checked, stop: stop.input.checked, dest: dest.value, to: to.value });
    await refresh(true);
  }, { check: () => dest.value.trim() ? null : "Choose a folder." });
}

function joinLink(link) {
  const i = h("input", { type: "text", value: link, placeholder: "https://…#…", "aria-label": "Link", spellcheck: false });
  ask("Pair with another computer", [h("p", { class: "soft" }, "Paste the link from the other computer. Only open links you made yourself: a paired computer can let you take its sessions."), i], "Continue", async () => { await invoke("pair_join", { link: i.value }); await refresh(true); });
}

function inviteCard(p) {
  const i = p.invite, close = () => act("pair_cancel");
  if (i.step === "waiting") { const l = h("input", { type: "text", readOnly: true, value: i.link, "aria-label": "Invite link", "data-key": "invite", onfocus: (e) => e.target.select() });
    return h("div", { class: "card" }, h("b", {}, "Open this link on the other computer"), h("p", { class: "soft small" }, "It works once, for 15 minutes. Send it only to yourself."), l,
      h("div", { class: "buttons" }, button("Cancel", close), button("Copy", async () => { l.select(); try { await navigator.clipboard.writeText(i.link); } catch { document.execCommand("copy"); } toast("Copied."); }, "main"))); }
  if (i.step === "askAllow") return h("div", { class: "card" }, h("b", {}, `Allow ${i.name}?`), h("p", { class: "soft small" }, "It will see the names of your sessions and can bring them over."), h("div", { class: "buttons" }, button("Don't allow", () => act("pair_allow", { yes: false })), button("Allow", () => act("pair_allow", { yes: true }), "main")));
  if (i.step === "showCode") return h("div", { class: "card" }, h("b", {}, `Type this code on ${i.name}`), h("div", { style: "font-size: 34px; letter-spacing: 6px; margin: 8px 0", "aria-label": i.code.split("").join(" ") }, i.code), h("div", { class: "buttons" }, button("Cancel", close)));
  if (i.step === "done") return h("div", { class: "card row" }, h("b", { class: "grow good" }, `Paired with ${i.name}.`), button("Close", close));
  if (i.step === "failed") return h("div", { class: "card row" }, h("span", { class: "grow bad" }, i.why), button("Close", close));
}

function joinCard(p) {
  const j = p.join, close = () => act("pair_cancel");
  if (j.step === "enterCode") { const c = h("input", { type: "text", inputMode: "numeric", maxLength: 6, id: "code", "data-key": "code", value: codeSoFar, oninput: (e) => { codeSoFar = e.target.value; }, style: "max-width: 160px; font-size: 20px; letter-spacing: 4px" });
    return h("form", { class: "card", onsubmit: (e) => { e.preventDefault(); const code = c.value; codeSoFar = ""; act("pair_code", { code }); } }, h("label", { for: "code" }, h("b", {}, `Click Allow on ${j.name}, then type its code here`)), h("div", { class: "row", style: "margin-top: 8px" }, c, h("button", { class: "b main", type: "submit" }, "Pair"), button("Cancel", close)),
      j.triesLeft < 3 && h("p", { class: "small bad", role: "alert" }, `That wasn't the code. ${plural(j.triesLeft, "try").replace("trys", "tries")} left.`)); }
  if (j.step === "pairing") return h("div", { class: "card" }, `Pairing with ${j.name}…`);
  if (j.step === "done") return h("div", { class: "card row" }, h("b", { class: "grow good" }, `Paired with ${j.name}.`), button("Close", close));
  if (j.step === "failed") return h("div", { class: "card row" }, h("span", { class: "grow bad" }, j.why), button("Close", close));
}
let codeSoFar = "";
async function openedLink() { const l = (await call("opened_link")).value; if (l) { go("computers"); joinLink(l); } }

// Plugins

const inside = (c) => [[c.skills, "skill"], [c.commands, "command"], [c.agents, "agent"], [c.hooks, "hook"], [c.connectors, "connector"]].filter((x) => x[0]).map((x) => plural(...x)).join(", ") || "No details available";
const asksFirst = (c) => c.runsCode || c.needsSetup || c.dependencies > 0;

async function change(text, name, args, done) {
  if (busy) { toast("Wait for the other change to finish."); return { failed: true }; }
  busy = text; draw();
  const r = await call(name, args);
  busy = ""; await load();
  if (!r.failed && done) done(r.value);
  return r;
}

function transfer(plugin, from, to) {
  const move = to.moves[from.id]?.[plugin.id];
  if (!move || move.kind === "same") return toast(`${to.title} already has ${plugin.name}.`);
  if (move.kind === "blocked") return toast(`${plugin.name} can't be copied: ${move.reason}.`);
  const go = (approved) => move.kind === "update"
    ? change(`Updating ${plugin.name} in ${to.title}…`, "plugin_update", { plugin: plugin.id, of: to.id, approved }, (off) => toast(off ? `${plugin.name} now runs code it didn't announce, so it was switched off.` : `${plugin.name} is up to date in ${to.title}.`))
    : change(`Copying ${plugin.name} to ${to.title}…`, "plugin_copy", { plugin: plugin.id, from: from.id, to: to.id, approved }, (receipt) =>
        toast(receipt.turnedOff ? `${plugin.name} is in ${to.title}, switched off: it runs code it didn't announce.` : `${plugin.name} is in ${to.title}. New sessions use it.`,
          { label: "Undo", run: () => change(`Removing ${plugin.name}…`, "plugin_undo", { receipt, of: to.id }) }));
  if (!asksFirst(plugin.contents)) return go(false);
  const c = plugin.contents;
  ask(`${move.kind === "update" ? "Update" : "Copy"} ${plugin.name} ${move.kind === "update" ? "in" : "to"} ${to.title}?`, [h("p", {}, inside(c)), h("ul", {},
    c.runsCode && h("li", {}, "It runs programs on this computer by itself."), c.needsSetup && h("li", {}, "It may ask you to sign in or to fill in settings there."),
    c.dependencies > 0 && h("li", {}, `It brings along ${plural(c.dependencies, "other plugin")}.`))], move.kind === "update" ? "Update" : "Copy", async () => { go(true); });
}

function pluginMenu(p, col) {
  const others = board.filter((b) => b.id !== col.id);
  const close = () => $("dialog").close();
  $("dialog").replaceChildren(h("h1", {}, p.name), h("p", { class: "soft" }, `${col.title} · ${p.version} · ${inside(p.contents)}`),
    h("div", { style: "display:grid; gap:8px" }, others.map((o) => {
      const m = o.moves[col.id]?.[p.id] || { kind: "same" };
      const text = { copy: `Copy to ${o.title}`, update: `Update in ${o.title}`, same: `${o.title} has it`, blocked: `${o.title}: ${m.reason}` }[m.kind];
      return button(text, () => { close(); transfer(p, col, o); }, "", { disabled: m.kind === "same" || m.kind === "blocked" });
    }), !p.fromAccount && [
      button(p.enabled ? "Switch off" : "Switch on", () => { close(); change("Changing…", "plugin_enable", { plugin: p.id, of: col.id, on: !p.enabled }); }),
      button("Remove…", () => { close(); ask(`Remove ${p.name} from ${col.title}?`, h("p", {}, "Its saved data stays, in case you install it again."), "Remove", async () => { change(`Removing ${p.name}…`, "plugin_remove", { plugin: p.id, of: col.id }); }, { danger: true }); }, "danger")]),
    h("div", { class: "buttons" }, button("Close", close)));
  $("dialog").showModal();
}

function column(col) {
  const can = () => drag && drag.from.id !== col.id && ["copy", "update"].includes(col.moves[drag.from.id]?.[drag.plugin.id]?.kind);
  const follow = h("select", { "aria-label": `${col.title} follows`, "data-key": `follow/${col.id}`, onchange: async (e) => {
    const leader = e.target.value || null;
    if (!leader) return change("Saving…", "plugin_follow", { follower: col.id, leader });
    const name = board.find((b) => b.id === leader).title;
    draw(); // shows the old choice until the person agrees
    ask(`Keep ${col.title} in step with ${name}?`, h("p", {}, `${col.title} gets ${name}'s plugins, now and later. Plugins that run code or need a sign-in wait for your OK. What ${col.title} has by itself stays.`), "Follow", async () => { change(`Bringing ${col.title} in step…`, "plugin_follow", { follower: col.id, leader }); });
  } }, h("option", { value: "" }, "Follows nobody"), board.filter((b) => b.id !== col.id).map((b) => h("option", { value: b.id, selected: col.follows === b.id }, `Follows ${b.title}`)));
  const e = h("section", { class: "column", "aria-label": col.title,
    ondragover: (ev) => { if (can()) { ev.preventDefault(); ev.dataTransfer.dropEffect = "copy"; e.classList.add("over"); } },
    ondragleave: (ev) => { if (!e.contains(ev.relatedTarget)) e.classList.remove("over"); },
    ondrop: (ev) => { ev.preventDefault(); e.classList.remove("over"); const d = drag; drag = null; if (d) transfer(d.plugin, d.from, col); },
  }, h("div", { class: "row", style: "margin-bottom: 8px" }, h("b", { class: "grow" }, col.title), h("span", { class: "soft small" }, plural(col.plugins.length, "plugin"))), follow,
  col.waiting.map((id) => h("div", { class: "banner small", style: "margin: 8px 0 0" }, h("p", {}, `${id.split("@")[0]} runs code or needs a sign-in. Bring it here too?`),
    h("div", { class: "row" }, button("Yes", () => change("Copying…", "plugin_approve", { follower: col.id, plugin: id, yes: true })), button("No", () => change("Saving…", "plugin_approve", { follower: col.id, plugin: id, yes: false }))))),
  col.plugins.map((p) => h("div", { class: `card plugin ${p.enabled ? "" : "off"}`, draggable: !p.fromAccount && !busy,
    ondragstart: (ev) => { drag = { plugin: p, from: col }; ev.dataTransfer.setData("text/plain", p.name); ev.dataTransfer.effectAllowed = "copy"; }, ondragend: () => { drag = null; },
  }, h("div", { class: "row" }, h("b", { class: "grow" }, p.name), button("⋯", () => pluginMenu(p, col), "", { "aria-label": `Menu of ${p.name}`, disabled: !!busy, style: "padding: 0 9px" })),
    h("div", { class: "soft small" }, inside(p.contents)), h("div", { class: "soft small wrap" }, [p.version, p.fromAccount ? "from the Claude account" : p.marketplace, !p.enabled && "off"].filter(Boolean).join(" · ")))));
  return e;
}

// Drawing

function draw() {
  if (!view || drag) return;
  const focused = document.activeElement?.getAttribute?.("data-key");
  const typing = focused === "bridge-name";
  $("nav").replaceChildren(...Object.entries(pages).map(([k, p]) => {
    const n = k !== tab && p.badge ? p.badge() : 0;
    return h("button", { "aria-current": tab === k ? "page" : null, onclick: () => go(k) }, p.title, n ? h("span", { class: "tag" }, String(n)) : "");
  }), h("div", { class: "status" }, h("span", { class: `dot ${status()[1]}` }), ` Bridge: ${status()[0]}`));
  if (typing) return;
  if (tab === "messages") seen = view.bridge.inbox.length;
  $("main").replaceChildren(...[pages[tab].draw()].flat(9).filter(Boolean));
  if (focused) document.querySelector(`[data-key="${CSS.escape(focused)}"]`)?.focus();
}
async function load() { if (pages[tab].load) { await pages[tab].load(); } draw(); }
function go(t) { tab = t; draw(); $("main").scrollTop = 0; load(); }

let last = "", reading = false;
async function refresh(force) {
  if (reading && !force) return;
  reading = true;
  try {
    const v = await invoke("view"), text = JSON.stringify(v);
    view = v;
    if (text !== last || force) { last = text; draw(); }
  } catch (e) { toast(e); } finally { reading = false; }
}
window.__TAURI__.event.listen("changed", () => { if (!document.hidden) refresh(); });
setInterval(() => { if (tab === "computers" && !document.hidden && view?.pairing.paired.length) invoke("remote_sessions").catch(() => {}); }, 20000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
window.__TAURI__.event.listen("link", openedLink);
refresh(true).then(openedLink);
