"use strict";
// Noolflow admin console. Signs in with an authenticator (TOTP) code, then calls /api/admin/* with a Bearer token.
// All text from the server is inserted with textContent (never innerHTML).

const API = "/api/admin";
const TOKEN_STORE = "noolflow_admin_token";
const state = { token: sessionStorage.getItem(TOKEN_STORE), stats: null, backups: null, page: "overview", q: "", busy: false };

// ---------------------------------------------------------------- helpers
function el(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k === "class") e.className = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (k === "text") e.textContent = v;
    // CSP forbids style attributes; CSSOM property writes are allowed.
    else if (k === "style") for (const d of v.split(";")) { const [p, ...r] = d.split(":"); if (p.trim()) e.style.setProperty(p.trim(), r.join(":").trim()); }
    else e.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) e.append(kid instanceof Node ? kid : String(kid));
  return e;
}
const ico = (name) => el("i", { class: `ico ico-${name}` });
const $ = (id) => document.getElementById(id);

const nf = new Intl.NumberFormat("en-IN");
const num = (n) => nf.format(n ?? 0);
function bytes(b) {
  if (b === null || b === undefined) return "–";
  const u = ["B", "KB", "MB", "GB"];
  let i = 0;
  while (b >= 1024 && i < u.length - 1) (b /= 1024), i++;
  return `${b.toFixed(i ? 1 : 0)} ${u[i]}`;
}
const dateFmt = new Intl.DateTimeFormat("en-IN", { day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit" });
const date = (ts) => (ts ? dateFmt.format(new Date(ts * 1000)) : "–");
function ago(ts) {
  if (!ts) return "Never";
  const s = Math.max(0, Date.now() / 1000 - ts);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  if (s < 30 * 86400) return `${Math.floor(s / 86400)} d ago`;
  return date(ts).split(",")[0];
}
const phone = (p) => (/^\+91\d{10}$/.test(p || "") ? `+91 ${p.slice(3, 8)} ${p.slice(8)}` : p || "");
const initials = (name) => (name || "?").trim().split(/\s+/).filter(Boolean).map((w) => [...w][0]).slice(0, 2).join("").toUpperCase() || "?";

function toast(msg, err = false) {
  const t = el("div", { class: `toast${err ? " err" : ""}`, text: msg });
  $("toasts").append(t);
  setTimeout(() => t.remove(), 3500);
}

async function api(path, opts = {}) {
  const res = await fetch(API + path, {
    method: opts.method || "GET",
    headers: { Authorization: `Bearer ${state.token || ""}`, ...(opts.body ? { "Content-Type": "application/json" } : {}) },
    body: opts.body ? JSON.stringify(opts.body) : undefined,
  });
  if (res.status === 401) {
    signOut();
    throw new Error("Session ended. Sign in again.");
  }
  if (opts.raw) {
    if (!res.ok) throw new Error(`Download failed (${res.status})`);
    return res;
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.message || `Request failed (${res.status})`);
  return data;
}

/** Modal dialog. fields: [{name,label,type,value,hint,placeholder}]. onSubmit(values) may throw to show an error. */
function ask({ title, message, fields = [], confirm = "Save", danger = false, onSubmit }) {
  const dlg = $("dialog");
  const err = el("p", { class: "error", hidden: true });
  const inputs = fields.map((f) =>
    el("label", { class: "field" }, el("span", { text: f.label }),
      el("input", { name: f.name, type: f.type || "text", value: f.value ?? "", placeholder: f.placeholder || "", required: f.required !== false, autocomplete: "off", spellcheck: "false" }),
      f.hint ? el("small", { text: f.hint }) : null));
  const ok = el("button", { class: `btn ${danger ? "danger-solid" : "primary"}`, type: "submit", text: confirm });
  const form = el("form", { method: "dialog" },
    el("h3", { text: title }), message ? el("p", { text: message }) : null, ...inputs, err,
    el("div", { class: "row" }, el("button", { class: "btn ghost", type: "button", text: "Cancel", onclick: () => dlg.close() }), ok));
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    const values = Object.fromEntries(new FormData(form));
    ok.disabled = true;
    err.hidden = true;
    try {
      await onSubmit(values);
      dlg.close();
    } catch (x) {
      err.textContent = x.message;
      err.hidden = false;
    } finally {
      ok.disabled = false;
    }
  });
  dlg.replaceChildren(form);
  dlg.showModal();
  (form.querySelector("input") || ok).focus();
}

// ---------------------------------------------------------------- auth
function showLogin() {
  $("app").hidden = true;
  $("login").hidden = false;
  $("login-code").value = "";
  $("login-code").focus();
}
function signOut() {
  if (state.token) fetch("/api/admin-auth/logout", { method: "POST", headers: { Authorization: `Bearer ${state.token}` } }).catch(() => {});
  state.token = null;
  state.stats = state.backups = null;
  sessionStorage.removeItem(TOKEN_STORE);
  closeDrawer();
  showLogin();
}
$("login-code").addEventListener("input", () => {
  const i = $("login-code");
  i.value = i.value.replace(/\D/g, "").slice(0, 6);
  if (i.value.length === 6) $("login-form").requestSubmit();
});
$("login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const btn = $("login-btn");
  if (btn.disabled) return;
  btn.disabled = true;
  $("login-error").hidden = true;
  try {
    const res = await fetch("/api/admin-auth/login", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: $("login-code").value }),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.message || `Sign-in failed (${res.status}).`);
    state.token = data.token;
    sessionStorage.setItem(TOKEN_STORE, state.token);
    start();
  } catch (x) {
    $("login-error").textContent = x.message;
    $("login-error").hidden = false;
    $("login-code").value = "";
    $("login-code").focus();
  } finally {
    btn.disabled = false;
  }
});
$("signout").addEventListener("click", signOut);

// ---------------------------------------------------------------- data + routing
async function load(force = false) {
  if (state.busy) return;
  state.busy = true;
  $("refresh").disabled = true;
  try {
    const [stats, backups] = await Promise.all([
      force || !state.stats ? api("/stats") : state.stats,
      api("/backups").catch(() => ({ backups: null })),
    ]);
    state.stats = stats;
    state.backups = backups.backups;
    $("updated").textContent = `Updated ${new Date().toLocaleTimeString("en-IN", { hour: "numeric", minute: "2-digit" })}`;
    render();
  } catch (x) {
    toast(x.message, true);
  } finally {
    state.busy = false;
    $("refresh").disabled = false;
  }
}
$("refresh").addEventListener("click", () => load(true));

const TITLES = { overview: "Overview", users: "Users", database: "Database & backups" };
function route() {
  const page = (location.hash || "#overview").slice(1);
  state.page = TITLES[page] ? page : "overview";
  closeDrawer();
  if ($("dialog").open) $("dialog").close();
  for (const a of document.querySelectorAll("#nav a")) a.classList.toggle("active", a.dataset.page === state.page);
  for (const p of Object.keys(TITLES)) $(`page-${p}`).hidden = p !== state.page;
  $("page-title").textContent = TITLES[state.page];
  render();
}
window.addEventListener("hashchange", route);

function render() {
  const s = state.stats;
  const root = $(`page-${state.page}`);
  if (!s) return root.replaceChildren(el("div", { class: "skeleton" }));
  if (state.page === "overview") root.replaceChildren(...overview(s));
  if (state.page === "users") root.replaceChildren(...users(s));
  if (state.page === "database") root.replaceChildren(...database(s));
}

// ---------------------------------------------------------------- overview
function kpi(label, value, sub, accent) {
  return el("div", { class: `card kpi${accent ? " accent" : ""}` },
    el("div", { class: "label", text: label }), el("div", { class: "value num", text: value }), sub ? el("div", { class: "sub", text: sub }) : null);
}

function chart(perDay) {
  const NS = "http://www.w3.org/2000/svg";
  const svg = (tag, attrs, text) => {
    const e = document.createElementNS(NS, tag);
    for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v);
    if (text !== undefined) e.textContent = text;
    return e;
  };
  // Last 30 days (IST), filled with zeros.
  const by = Object.fromEntries(perDay.map((d) => [d.d, d]));
  const days = [];
  for (let i = 29; i >= 0; i--) {
    const d = new Date(Date.now() + 5.5 * 3600e3 - i * 86400e3).toISOString().slice(0, 10);
    days.push({ d, o: by[d]?.orders || 0, p: by[d]?.payments || 0 });
  }
  const max = Math.max(4, ...days.map((x) => Math.max(x.o, x.p)));
  const W = 720, H = 220, L = 28, B = 24, T = 8;
  const cw = (W - L) / days.length;
  const y = (v) => T + (H - B - T) * (1 - v / max);
  const root = svg("svg", { class: "chart", viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: "none", role: "img", "aria-label": "Orders and payments per day" });
  for (const v of [0, Math.round(max / 2), max]) {
    root.append(svg("line", { class: "grid-line", x1: L, x2: W, y1: y(v), y2: y(v) }));
    root.append(svg("text", { class: "axis", x: 0, y: y(v) + 4 }, String(v)));
  }
  days.forEach((x, i) => {
    const bw = Math.max(2, cw / 2 - 2), x0 = L + i * cw + 2;
    const r1 = svg("rect", { class: "bar-o", x: x0, y: y(x.o), width: bw, height: Math.max(0, H - B - y(x.o)), rx: 2 });
    r1.append(svg("title", {}, `${x.d}: ${x.o} order(s)`));
    const r2 = svg("rect", { class: "bar-p", x: x0 + bw + 1, y: y(x.p), width: bw, height: Math.max(0, H - B - y(x.p)), rx: 2 });
    r2.append(svg("title", {}, `${x.d}: ${x.p} payment(s)`));
    root.append(r1, r2);
    if (i % 5 === 0 || i === days.length - 1) {
      const [, m, d] = x.d.split("-");
      const last = i === days.length - 1;
      root.append(svg("text", { class: "axis", x: last ? W : x0, y: H - 6, "text-anchor": last ? "end" : "start" }, `${+d}/${+m}`));
    }
  });
  return root;
}

function barsList(rows, label, value, sub, orange) {
  const max = Math.max(1, ...rows.map(value));
  if (!rows.length) return el("p", { class: "empty", text: "Nothing yet" });
  return el("div", { class: "bars" }, rows.map((r) =>
    el("div", { class: "bar-row" },
      el("b", { text: label(r) }), el("span", { class: "muted small num", text: sub(r) }),
      el("div", { class: "track" }, el("div", { class: `fill${orange ? " orange" : ""}`, style: `width:${(value(r) / max) * 100}%` })))));
}

function overview(s) {
  const t = s.totals;
  const lastBackup = state.backups?.[0];
  const top = [...s.users].filter((u) => u.orders30d > 0).sort((a, b) => b.orders30d - a.orders30d).slice(0, 6);
  return [
    el("div", { class: "grid kpis" },
      kpi("Users", num(t.users), `${num(t.activeUsers)} active`, true),
      kpi("Seen today", num(t.seen24h), `${num(t.seen7d)} in the last 7 days`),
      kpi("Signed-in devices", num(t.sessions), "Active sessions"),
      kpi("Orders", num(t.orders), `${num(t.orders30d)} in 30 days · ${num(t.orders24h)} today`),
      kpi("Payments & fuel", num(t.payments + t.fuel), `${num(t.payments)} payments · ${num(t.fuel)} fuel`),
      kpi("Database", bytes(s.database.sizeBytes), lastBackup ? `Last backup ${ago(lastBackup.createdAt)}` : "No backup yet")),
    el("div", { class: "grid two section-gap" },
      el("div", { class: "card" },
        el("div", { class: "card-head" },
          el("div", {}, el("h3", { text: "Activity, last 30 days" }), el("p", { class: "muted small", text: "Orders and payments entered per day" })),
          el("div", { class: "legend" }, el("span", {}, el("i", { style: "background:var(--orange)" }), "Orders"), el("span", {}, el("i", { style: "background:var(--navy)" }), "Payments"))),
        chart(s.perDay)),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("div", {}, el("h3", { text: "App versions in use" }), el("p", { class: "muted small", text: "Signed-in devices by version" }))),
        barsList(s.versions, (v) => (v.version === "unknown" ? "Unknown" : `v${v.version}`), (v) => v.users, (v) => `${v.users} user(s) · ${v.sessions} device(s)`))),
    el("div", { class: "grid two section-gap" },
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("div", {}, el("h3", { text: "Recently active users" }), el("p", { class: "muted small", text: "Last seen in the app" })),
          el("a", { href: "#users", class: "btn ghost sm", text: "All users" })),
        usersTable(s.users.slice(0, 6), true)),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("div", {}, el("h3", { text: "Most orders (30 days)" }), el("p", { class: "muted small", text: "Busiest accounts" }))),
        barsList(top, (u) => u.name, (u) => u.orders30d, (u) => `${num(u.orders30d)} orders`, true))),
  ];
}

// ---------------------------------------------------------------- users
function statusPill(u) {
  return u.is_active ? el("span", { class: "pill green", text: "Active" }) : el("span", { class: "pill red", text: "Disabled" });
}

function usersTable(list, compact) {
  if (!list.length) return el("p", { class: "empty", text: "No users found" });
  return el("div", { class: "table-wrap" }, el("table", {},
    el("thead", {}, el("tr", {},
      el("th", { text: "User" }), el("th", { text: "Status" }), el("th", { text: "Last seen" }),
      compact ? null : el("th", { text: "App" }), compact ? null : el("th", { class: "right", text: "Devices" }),
      el("th", { class: "right", text: compact ? "Orders" : "Orders (30 d)" }))),
    el("tbody", {}, list.map((u) =>
      el("tr", { class: "click", onclick: () => openUser(u.id) },
        el("td", {}, el("div", { class: "who" }, el("div", { class: "avatar", text: initials(u.name) }),
          el("div", {}, el("b", { text: u.name }), el("span", { text: phone(u.phone) })))),
        el("td", {}, statusPill(u)),
        el("td", { class: "muted", text: ago(u.last_seen) }),
        compact ? null : el("td", {}, u.app_version ? el("span", { class: "pill navy", text: `v${u.app_version}` }) : el("span", { class: "muted", text: "–" })),
        compact ? null : el("td", { class: "right num", text: num(u.sessions) }),
        el("td", { class: "right num" }, num(u.orders), compact ? null : el("span", { class: "muted small", text: ` (${num(u.orders30d)})` })))))));
}

function users(s) {
  const q = state.q.trim().toLowerCase();
  const list = s.users.filter((u) => !q || u.name.toLowerCase().includes(q) || u.phone.replace(/\D/g, "").includes(q.replace(/\D/g, "") || "\u0000"));
  const search = el("input", { class: "search", type: "search", placeholder: "Search name or mobile", value: state.q });
  search.addEventListener("input", () => {
    state.q = search.value;
    const pos = search.selectionStart;
    render();
    const again = document.querySelector("#page-users input.search");
    again.focus();
    again.setSelectionRange(pos, pos);
  });
  return [
    el("div", { class: "card" },
      el("div", { class: "card-head" },
        el("div", {}, el("h3", { text: `${num(list.length)} user(s)` }), el("p", { class: "muted small", text: "Click a user to see devices, data and actions" })),
        el("div", { class: "input-row" }, search, el("button", { class: "btn primary", onclick: addUser }, ico("plus"), "Add user"))),
      usersTable(list, false)),
  ];
}

const PASSWORD_HINT = "At least 8 characters with a lowercase letter, an uppercase letter and a digit.";

function addUser() {
  ask({
    title: "Add user",
    message: "There is no public sign-up: users get their login from you.",
    confirm: "Create user",
    fields: [
      { name: "name", label: "Full name", placeholder: "e.g. Sri Murugan Transport" },
      { name: "phone", label: "Mobile number", type: "tel", placeholder: "98765 43210" },
      { name: "password", label: "Password", type: "text", hint: PASSWORD_HINT },
    ],
    onSubmit: async (v) => {
      await api("/users", { method: "POST", body: v });
      toast(`${v.name} added`);
      await load(true);
    },
  });
}

// ---------------------------------------------------------------- user drawer
function closeDrawer() {
  $("drawer").hidden = true;
  $("drawer-backdrop").hidden = true;
}
$("drawer-backdrop").addEventListener("click", closeDrawer);
document.addEventListener("keydown", (e) => e.key === "Escape" && !$("dialog").open && closeDrawer());

async function openUser(id) {
  const d = $("drawer");
  d.replaceChildren(el("div", { class: "drawer-body" }, el("div", { class: "skeleton" })));
  d.hidden = false;
  $("drawer-backdrop").hidden = false;
  let data;
  try {
    data = await api(`/users/${id}`);
  } catch (x) {
    closeDrawer();
    return toast(x.message, true);
  }
  const u = data.user, c = data.counts;
  const after = async (msg) => {
    toast(msg);
    await load(true);
    if (!$("drawer").hidden) openUser(id);
  };
  const locked = u.locked_until && u.locked_until > Date.now() / 1000;
  d.replaceChildren(
    el("div", { class: "drawer-head" },
      el("div", { class: "avatar", text: initials(u.name) }),
      el("div", {}, el("h3", { text: u.name }), el("p", { text: phone(u.phone) }), el("div", { style: "margin-top:8px" }, statusPill(u),
        locked ? el("span", { class: "pill orange", style: "margin-left:6px", text: "Locked (wrong passwords)" }) : null)),
      el("button", { class: "btn icon-btn", title: "Close", onclick: closeDrawer }, ico("close"))),
    el("div", { class: "drawer-body" },
      el("div", { class: "stats" },
        [["Orders", c.orders], ["Parties", c.parties], ["Mills", c.mills], ["Drivers", c.drivers], ["Vehicles", c.vehicles], ["Payments", c.payments]].map(([l, v]) =>
          el("div", { class: "stat" }, el("b", { class: "num", text: num(v) }), el("span", { text: l })))),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("h3", { text: "Account" })),
        el("table", {}, el("tbody", {},
          [["Created", date(u.created_at)], ["Last order", date(c.lastOrderAt)], ["Password changed", date(u.password_changed_at)],
            ["Fuel entries", num(c.fuel)], ["Hidden (deleted) orders", num(c.hiddenOrders)]].map(([k, v]) =>
            el("tr", {}, el("td", { class: "muted", style: "padding:6px 0", text: k }), el("td", { class: "right", style: "padding:6px 0", text: v })))))),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("h3", { text: `Signed-in devices (${data.sessions.length})` })),
        data.sessions.length
          ? data.sessions.map((s) => el("div", { class: "device" }, ico("phone"),
            el("div", {}, el("b", { text: s.device_name || "Unknown device" }),
              el("span", { text: [s.app_version ? `v${s.app_version}` : null, s.location, `last used ${ago(s.last_used_at)}`].filter(Boolean).join(" · ") }))))
          : el("p", { class: "muted", text: "Not signed in on any device." })),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("h3", { text: "Actions" })),
        el("div", { class: "btn-grid" },
          el("button", { class: "btn ghost", text: "Edit name", onclick: () => ask({
            title: "Edit name", fields: [{ name: "name", label: "Full name", value: u.name }],
            onSubmit: async (v) => { await api(`/users/${id}`, { method: "PATCH", body: { name: v.name } }); await after("Name updated"); },
          }) }),
          el("button", { class: "btn ghost", text: "Reset password", onclick: () => ask({
            title: "Reset password", message: "They will be signed out of every device and log in with the new password.",
            confirm: "Reset password", fields: [{ name: "password", label: "New password", hint: PASSWORD_HINT }],
            onSubmit: async (v) => { await api(`/users/${id}`, { method: "PATCH", body: { password: v.password } }); await after("Password reset"); },
          }) }),
          el("button", { class: "btn ghost", text: "Sign out all devices", disabled: !data.sessions.length, onclick: () => ask({
            title: "Sign out all devices?", message: `${u.name} will need to log in again on every device.`, confirm: "Sign out",
            onSubmit: async () => { const r = await api(`/users/${id}/signout`, { method: "POST" }); await after(`Signed out of ${r.signedOut} device(s)`); },
          }) }),
          u.is_active
            ? el("button", { class: "btn danger", text: "Disable login", onclick: () => ask({
              title: "Disable this user?", message: "They are signed out and can't log in until you enable them again. Their data is kept.",
              confirm: "Disable", danger: true,
              onSubmit: async () => { await api(`/users/${id}`, { method: "PATCH", body: { isActive: false } }); await after("User disabled"); },
            }) })
            : el("button", { class: "btn ghost", text: "Enable login", onclick: async () => {
              try { await api(`/users/${id}`, { method: "PATCH", body: { isActive: true } }); await after("User enabled"); } catch (x) { toast(x.message, true); }
            } })),
        el("details", { style: "margin-top:16px" },
          el("summary", { class: "small", text: "Delete user permanently" }),
          el("p", { class: "muted small", text: "This erases the user and ALL their data (orders, contacts, payments). A database backup is taken automatically first. Prefer “Disable login”." }),
          el("button", { class: "btn danger-solid sm", onclick: () => ask({
            title: "Delete user permanently?", danger: true, confirm: "Delete forever",
            message: `All of ${u.name}'s data will be erased. Type the last 4 digits of their mobile number to confirm.`,
            fields: [{ name: "confirm", label: "Last 4 digits", placeholder: "••••" }],
            onSubmit: async (v) => {
              if (v.confirm.trim() !== u.phone.slice(-4)) throw new Error("The digits don't match.");
              await api(`/users/${id}`, { method: "DELETE" });
              closeDrawer();
              toast(`${u.name} deleted (backup saved first)`);
              await load(true);
            },
          }) }, ico("trash"), "Delete user")))));
}

// ---------------------------------------------------------------- database
const KIND = { auto: ["Daily", "navy"], manual: ["Manual", "orange"], "before-delete": ["Before delete", "red"] };

async function backupNow(btn) {
  btn.disabled = true;
  btn.textContent = "Backing up…";
  try {
    const r = await api("/backups", { method: "POST" });
    toast(`Backup saved: ${num(r.backup.rows)} rows, ${bytes(r.backup.size)}`);
    await load(true);
  } catch (x) {
    toast(x.message, true);
    btn.disabled = false;
    btn.textContent = "Back up now";
  }
}

async function download(b) {
  try {
    const name = b.key.replace(/^backups\//, "");
    const res = await api(`/backups/${encodeURIComponent(name)}/download`, { raw: true });
    const url = URL.createObjectURL(await res.blob());
    const a = el("a", { href: url, download: `noolflow-${name}` });
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  } catch (x) {
    toast(x.message, true);
  }
}

function removeBackup(b) {
  ask({
    title: "Delete this backup?", danger: true, confirm: "Delete",
    message: `${date(b.createdAt)} · ${bytes(b.size)}. This can't be undone.`,
    onSubmit: async () => {
      await api(`/backups/${encodeURIComponent(b.key.replace(/^backups\//, ""))}`, { method: "DELETE" });
      toast("Backup deleted");
      await load(true);
    },
  });
}

function database(s) {
  const tables = [...s.database.tables].sort((a, b) => b.rows - a.rows);
  const total = tables.reduce((a, t) => a + t.rows, 0);
  const backups = state.backups;
  const btn = el("button", { class: "btn primary" }, ico("shield"), "Back up now");
  btn.addEventListener("click", () => backupNow(btn));
  return [
    el("div", { class: "grid kpis four" },
      kpi("Database size", bytes(s.database.sizeBytes), "Cloudflare D1", true),
      kpi("Tables", num(tables.length), `${num(total)} rows in total`),
      kpi("Backups", backups ? num(backups.length) : "–", backups?.[0] ? `Latest ${ago(backups[0].createdAt)}` : "None yet"),
      kpi("Automatic backup", "Daily", "08:30 IST · newest 30 kept")),
    el("div", { class: "grid two section-gap" },
      el("div", { class: "card" },
        el("div", { class: "card-head" },
          el("div", {}, el("h3", { text: "Backups" }), el("p", { class: "muted small", text: "Full SQL dump (schema + all rows), stored privately in R2" })),
          btn),
        backups === null
          ? el("p", { class: "error", text: "Couldn't load the backup list." })
          : !backups.length
            ? el("p", { class: "empty", text: "No backups yet. Take the first one now." })
            : el("div", { class: "table-wrap" }, el("table", {},
              el("thead", {}, el("tr", {}, el("th", { text: "Taken" }), el("th", { text: "Type" }), el("th", { class: "right", text: "Rows" }),
                el("th", { class: "right", text: "Size" }), el("th", { class: "right", text: "" }))),
              el("tbody", {}, backups.map((b) => {
                const [label, color] = KIND[b.kind] || [b.kind, "grey"];
                return el("tr", {},
                  el("td", {}, el("b", { text: date(b.createdAt) }), el("div", { class: "muted small", text: ago(b.createdAt) })),
                  el("td", {}, el("span", { class: `pill ${color}`, text: label })),
                  el("td", { class: "right num", text: num(b.rows) }),
                  el("td", { class: "right num", text: bytes(b.size) }),
                  el("td", {}, el("div", { class: "actions" },
                    el("button", { class: "btn ghost sm", title: "Download", onclick: () => download(b) }, ico("download"), "Download"),
                    el("button", { class: "btn danger icon-btn", title: "Delete", onclick: () => removeBackup(b) }, ico("trash")))));
              })))),
        el("details", { class: "section-gap" },
          el("summary", { text: "How to restore a backup" }),
          el("div", { class: "note section-gap" },
            "Restoring replaces data, so it is done from the command line, not from this page. Download the backup, then load it into a new, empty D1 database:",
            el("p", {}, el("code", { text: "npx wrangler d1 create noolflow-restore" })),
            el("p", {}, el("code", { text: "npx wrangler d1 execute noolflow-restore --remote --file=noolflow-<backup>.sql" })),
            "Check the restored data, then point the worker's DB binding at it (wrangler.jsonc) and deploy."))),
      el("div", { class: "card" },
        el("div", { class: "card-head" }, el("div", {}, el("h3", { text: "Tables" }), el("p", { class: "muted small", text: "Rows in each table" }))),
        barsList(tables, (t) => t.name, (t) => t.rows, (t) => num(t.rows)))),
  ];
}

// ---------------------------------------------------------------- start
function start() {
  $("login").hidden = true;
  $("app").hidden = false;
  route();
  load(!state.stats);
}
if (state.token) start();
else showLogin();
