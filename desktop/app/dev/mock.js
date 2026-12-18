// Pretend engine, to look at the window in a browser: see dev/serve.sh. Not part of the app.
(() => {
  const plan = (o) => ({ version: "1.2.0", enabled: true, marketplace: "official", fromAccount: false, source: "o/r", contents: { skills: 2, commands: 1, agents: 0, hooks: 0, connectors: 0, runsCode: false, needsSetup: false, dependencies: 0 }, ...o, id: `${o.name}@official` });
  const A = [plan({ name: "pdf-tools" }), plan({ name: "guard", contents: { skills: 0, commands: 0, agents: 0, hooks: 3, connectors: 1, runsCode: true, needsSetup: true, dependencies: 0 } }), plan({ name: "team", fromAccount: true })], B = [plan({ name: "pdf-tools", version: "1.0.0", enabled: false })];
  const now = new Date().toISOString(), days = Array.from({ length: 30 }, (_, i) => [`2026-12-${String(i + 1).padStart(2, "0")}`, 5 + 4 * Math.sin(i / 3) + (i % 7 ? 2 : -1)]);
  const total = (cost) => ({ cost, tokens: cost * 1.3e6, replies: 10, unpriced: 0 });
  const data = {
    view: { hasDesktop: true, hasCode: true, tray: true, windows: false, version: "0.1.0",
      profiles: [{ id: "(default)", title: "Default", isDefault: true, configDir: "/h/.claude", dataDir: "/h/c", command: "claude", folder: "~/.claude", running: true, account: { email: "me@example.com", plan: "Max" } },
        { id: "work", title: "WORK", configDir: "/h/.claude-work", dataDir: "/h/w", command: "claude-work", folder: "~/.claude-work", running: false, account: null }],
      config: { enabled: true, bridgeName: "Claude Bridge", accounts: [{ sessionsDir: "/a", label: "Default", allowedSessions: ["Shop website"], enabled: true }, { sessionsDir: "/b", label: "WORK", allowedSessions: [], enabled: true }] },
      bridge: { status: { state: "running" }, joined: ["Default", "WORK"], forwarded: 3, rejected: 1, untrusted: [],
        sessions: [{ account: "/a", pid: 1, name: "Shop website", address: "x", status: "idle", cwd: "/home/me/shop" }, { account: "/b", pid: 2, name: "API <b>server</b>", address: "y", status: "busy", cwd: "/home/me/api" }],
        events: [{ time: now, kind: "forwarded", text: "Shop website (Default) → API server (WORK), 42 bytes" }, { time: now, kind: "rejected", text: "From API server: no live session named \"Bob\" in another account." }],
        inbox: [{ time: now, from: "Shop website", account: "Default", text: "The tests pass.\nAnything else?" }] },
      pairing: { available: true, name: "pc", paired: [{ pairID: "p1", peerID: "d1", peerName: "Office Mac", allowPeerToBring: true }], online: ["d1"], projects: {}, problem: null,
        sessions: { p1: [{ cliSessionId: "s1", title: "Checkout page", cwd: "/Users/me/shop", profile: "Work", state: "running", lastActivity: 1 }] },
        invite: { step: "showCode", code: "042917", name: "Laptop" }, join: { step: "enterCode", name: "Office Mac", triesLeft: 2 },
        transfers: [{ id: "t", title: "API", peer: "Office Mac", steps: ["Packed and locked: 2.1 MB"], current: "Receiving 1.0 MB of 2.1 MB", error: null, finished: false }] } },
    movable_sessions: [{ id: "(default)", title: "Default", sessions: [{ id: "a", title: "Shop website", cwd: "/home/me/shop", state: "running", lastActivity: 1797600000000 }, { id: "b", title: "API", cwd: "/home/me/api", state: "busy", lastActivity: 1797500000000 }] }, { id: "work", title: "WORK", sessions: [] }],
    remote_project: "/home/me/shop", move_session: "Opened in Claude WORK",
    usage_report: [{ id: "(default)", title: "Default", budget: 50, report: { today: total(6.2), week: total(38.4), month: total(171.9), budget_week: 31, days, models: [{ name: "claude-opus-5-5", ...total(150) }, { name: "claude-haiku-5-5", ...total(21.9) }], projects: [{ name: "shop", ...total(120) }] } },
      { id: "work", title: "WORK", budget: null, report: { today: total(0), week: total(0), month: { cost: 0, tokens: 0, replies: 0 }, budget_week: 0, days: days.map((d) => [d[0], 0]), models: [], projects: [] } }],
    plugin_board: [{ id: "(default)", title: "Default", plugins: A, follows: null, waiting: [], moves: { work: { "pdf-tools@official": { kind: "same" } } } },
      { id: "work", title: "WORK", plugins: B, follows: "(default)", waiting: ["guard@official"], moves: { "(default)": { "pdf-tools@official": { kind: "update" }, "guard@official": { kind: "copy" }, "team@official": { kind: "blocked", reason: "It stays with its own claude.ai account" } } } }],
    autostart: true,
  };
  window.calls = [];
  window.__TAURI__ = { core: { invoke: async (n, a) => { window.calls.push([n, a]); if (n === "plugin_copy") return { pluginId: a.plugin, addedMarketplace: null, turnedOff: false }; if (n === "create_profile" && a.request.name !== "client") throw "Enter a name, such as work, personal or client-acme."; if (n === "create_profile") return ["Added the command."]; return structuredClone(data[n] ?? null); } }, event: { listen() {} } };
})();
