// Muriflora window. The app pushes state with Muriflora.receive(type, data); we send commands with post().
"use strict";
const $ = (s, el = document) => el.querySelector(s);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const post = (cmd, extra = {}) => {
  try { window.webkit.messageHandlers.muriflora.postMessage({ cmd, ...extra }); } catch (e) { console.log("post", cmd, extra); }
};

const ui = {
  state: null, meeting: null, page: "home", openId: null,
  view: "transcript", range: "all", query: "", hits: null, follow: true, filter: "", editing: null,
};

// The wallflower in a circle (four petals in a cross, as on a real wallflower, Erysimum cheiri).
let logoN = 0;
function LOGO(cls = "logo") {
  const g = "lf" + (++logoN);
  const petal = (x, y, rx, ry) => `<ellipse cx="${x}" cy="${y}" rx="${rx}" ry="${ry}" fill="url(#${g})"/>`;
  return `<svg class="${cls}" viewBox="0 0 64 64" aria-hidden="true">
    <defs><radialGradient id="${g}" cx="50%" cy="38%" r="70%"><stop offset="0" stop-color="#ffd25a"/><stop offset=".6" stop-color="#f59a32"/><stop offset="1" stop-color="#d9582a"/></radialGradient></defs>
    <circle cx="32" cy="32" r="29.5" fill="var(--panel)" stroke="var(--primary)" stroke-width="3"/>
    <path d="M32 33 C31 42 32 49 32.5 57" stroke="#4f8a3c" stroke-width="2.6" fill="none" stroke-linecap="round"/>
    <path d="M32 49 C25.5 48 21.5 43.5 20.5 38.5 C26.5 39.5 30.5 43.5 32 49Z" fill="#62a046"/>
    <path d="M32.3 44 C38.5 42.5 42.5 38 43.5 33 C37.5 34 33.5 38 32.3 44Z" fill="#62a046"/>
    ${petal(32, 15.5, 6.6, 8)}${petal(40.5, 24, 8, 6.6)}${petal(32, 32.5, 6.6, 8)}${petal(23.5, 24, 8, 6.6)}
    <circle cx="32" cy="24" r="3.6" fill="#7a2f1f"/></svg>`;
}
$("#sideLogo").outerHTML = LOGO();

window.Muriflora = {
  receive(type, data) {
    if (type === "state") { ui.state = data; applyTheme(); renderNow(); renderList(); renderBanners(); renderFoot(); if (ui.page !== "meeting") renderPage(); }
    else if (type === "view") { if (ui.page === "meeting") { ui.view = data.view; ui.editing = null; renderMeeting(true); } }
    else if (type === "nav") { navMeeting(data.to); }
    else if (type === "scrollTo") { setTimeout(() => document.getElementById(data.id)?.scrollIntoView({ behavior: "smooth", block: "start" }), 50); }
    else if (type === "focusSearch") { const q = $("#q"); q.focus(); q.select(); }
    else if (type === "focusFilter") { const f = $("#filter"); if (f) { f.focus(); f.select(); } else { const q = $("#q"); q.focus(); q.select(); } }
    else if (type === "meeting") { const first = !ui.meeting || ui.meeting.id !== data.id; ui.meeting = data; ui.openId = data.id; if (first) ui.filter = ""; renderPage(first); renderList(); }
    else if (type === "route") { go(data.page, data.id); }
    else if (type === "search") { if (data.q === ui.query) { ui.hits = new Map(data.results.map(r => [r.id, r.snippet])); renderList(); } }
  },
};

// ---------- helpers ----------
const fmtTime = t => { t = Math.floor(t); const h = Math.floor(t / 3600), m = Math.floor(t / 60) % 60, s = t % 60; return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(s).padStart(2, "0"); };
const fmtClock = sec => { const h = Math.floor(sec / 3600), m = Math.floor(sec / 60) % 60, s = sec % 60; return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(s).padStart(2, "0"); };
const day = d => d.toLocaleDateString(undefined, { weekday: "long", month: "long", day: "numeric" });
const timeOf = d => d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
function speakerColor(name) {
  const list = getComputedStyle(document.documentElement).getPropertyValue("--speakers").split(",").map(s => s.trim());
  let h = 0; for (const c of name || "") h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return list[h % list.length] || "var(--ink)";
}
function applyTheme() { const t = ui.state?.settings?.theme || "beach"; if (document.documentElement.dataset.theme !== t) document.documentElement.dataset.theme = t; }

function go(page, id) {
  ui.page = page;
  if (page === "meeting" && id && id !== ui.openId) { ui.openId = id; ui.meeting = null; post("open", { id }); }
  $("#nav-home").classList.toggle("on", page === "home" || page === "meeting");
  $("#nav-settings").classList.toggle("on", page === "settings");
  renderPage(true); renderList();
}
document.addEventListener("click", e => {
  const r = e.target.closest("[data-route]"); if (r) { e.preventDefault(); go(r.dataset.route); }
  const o = e.target.closest("[data-open]"); if (o) { e.preventDefault(); go("meeting", o.dataset.open); }
  if (!e.target.closest("#pop") && !e.target.closest(".who")) hidePop();
});

// Newer / older meeting (⌘[ and ⌘]), through the list as it's filtered now.
function navMeeting(to) {
  const ms = visibleMeetings(); if (!ms.length) return;
  const i = ui.page === "meeting" ? ms.findIndex(m => m.id === ui.openId) : -1;
  const j = i < 0 ? 0 : Math.max(0, Math.min(ms.length - 1, i + (to === "older" ? 1 : -1)));
  if (j !== i) go("meeting", ms[j].id);
}

function renderFoot() {
  const a = ui.state?.app; if (!a) return;
  $("#sideFoot").innerHTML = `<a href="#" data-route="about">About Muriflora</a>`
    + (a.installing ? `<span class="upd">Installing ${esc(a.installing)}…</span>`
      : a.update ? `<a href="#" data-route="about" class="upd">⬆︎ Update to ${esc(a.update.version)}</a>` : `<span>v${esc(a.version)}</span>`);
}

// ---------- "now" card ----------
function renderNow() {
  const s = ui.state; if (!s) return;
  const el = $("#now");
  let dot = "", label = "Ready", talk = "", sub = "", btn = "";
  if (s.phase === "recording" || s.phase === "starting") {
    dot = "rec"; label = s.phase === "starting" ? "Starting…" : "Recording · " + fmtClock(s.elapsed);
    talk = s.talking ? "🎙️ " + esc(s.talking) : (s.phase === "recording" ? "Listening…" : "");
    sub = s.people ? s.people + " in the call" : "";
    btn = `<div class="row"><button class="btn ghost small" data-open="${esc(s.session || "")}" ${s.session ? "" : "disabled"}>Live transcript</button><span style="flex:1"></span><button class="btn danger small" id="stopBtn">■ Stop</button></div>`;
  } else if (s.phase === "finishing") {
    dot = "rec"; label = "Finishing"; talk = "Writing the transcript and notes…";
    btn = s.slowStop ? `<button class="btn ghost small wide" id="forceBtn">Force stop and finish from the audio</button>` : "";
  } else {
    if (s.nudge === "asking" || s.nudge === "missed") { dot = "ask"; label = "Zoom meeting on"; talk = "Not recording yet"; }
    else if (s.inMeeting) { label = "Zoom meeting on"; talk = "Not recording"; }
    else { talk = "No Zoom meeting right now"; }
    btn = `<button class="btn primary wide" id="startBtn" ${allGranted() ? "" : "disabled"}>● Start recording</button>`
      + ((s.nudge === "asking" || s.nudge === "missed") ? `<button class="btn ghost small wide" style="margin-top:6px" id="declineBtn">Not this meeting</button>` : "");
  }
  el.innerHTML = `<div class="row"><span class="dot ${dot}"></span><span class="label">${label}</span></div>
    <div class="talk">${talk}</div>${sub ? `<div class="sub" style="margin:-8px 0 10px">${esc(sub)}</div>` : ""}${btn}`;
  $("#startBtn")?.addEventListener("click", () => post("start"));
  $("#stopBtn")?.addEventListener("click", () => post("stop"));
  $("#forceBtn")?.addEventListener("click", () => post("forceStop"));
  $("#declineBtn")?.addEventListener("click", () => post("decline"));
}
const allGranted = () => { const p = ui.state?.permissions; return p && p.accessibility && p.screen && p.microphone; };

// ---------- banners ----------
function renderBanners() {
  const s = ui.state, out = [];
  const p = s.permissions;
  if (!allGranted()) {
    const miss = [["accessibility", "Accessibility", "to read names from Zoom"], ["screen", "Screen & System Audio Recording", "to hear Zoom"], ["microphone", "Microphone", "to hear you"]]
      .filter(([k]) => !p[k]).map(([k, n, why]) => `<button class="btn small" data-perm="${k}">Allow ${n}</button>`).join(" ");
    out.push(`<div class="banner warn"><div class="grow"><b>Muriflora needs a few permissions.</b> Switch on <b>Muriflora</b> in each. Screen Recording may need the app reopened.</div>${miss}</div>`);
  }
  if (s.claude?.prompt && allGranted()) out.push(`<div class="banner"><div class="grow">🌼 <b>Let Claude read your meetings.</b> Connect Muriflora to ${[s.claude.code, s.claude.desktop].filter(x => x === "missing" || x === "stale").length > 1 ? "Claude Code and Claude Desktop" : s.claude.code === "missing" || s.claude.code === "stale" ? "Claude Code" : "Claude Desktop"} so you can ask about past meetings. Read-only, on this Mac.</div><button class="btn primary small" id="claudeAll">Connect</button><button class="btn ghost small" id="claudeLater">Not now</button></div>`);
  if (s.problem) out.push(`<div class="banner bad"><div class="grow">${esc(s.problem)}</div><button class="btn small" id="dismissProblem">Dismiss</button></div>`);
  if (s.warning && (s.phase === "recording" || s.phase === "starting")) out.push(`<div class="banner warn"><div class="grow">⚠️ ${esc(s.warning)}</div></div>`);
  if (s.driveStatus && /fail|error|Couldn/i.test(s.driveStatus)) out.push(`<div class="banner bad"><div class="grow">${esc(s.driveStatus)}</div></div>`);
  $("#banners").innerHTML = out.join("");
  document.querySelectorAll("[data-perm]").forEach(b => b.addEventListener("click", () => post("permission", { kind: b.dataset.perm })));
  $("#dismissProblem")?.addEventListener("click", () => post("dismissProblem"));
  $("#claudeAll")?.addEventListener("click", e => { e.target.disabled = true; e.target.textContent = "Connecting…"; post("claudeSetup", { which: "all" }); });
  $("#claudeLater")?.addEventListener("click", () => post("claudeDismiss"));
}

// ---------- meeting list ----------
$("#q").addEventListener("input", e => {
  ui.query = e.target.value.trim(); ui.hits = null;
  clearTimeout(ui.qt); ui.qt = setTimeout(() => { if (ui.query) post("search", { q: ui.query }); else renderList(); }, 220);
  renderList();
});
$("#ranges").addEventListener("click", e => {
  const b = e.target.closest("button"); if (!b) return;
  ui.range = b.dataset.range; document.querySelectorAll("#ranges button").forEach(x => x.classList.toggle("on", x === b)); renderList();
  if (ui.page === "home") renderPage();
});
function inRange(d) {
  const now = new Date(), start = new Date(now); start.setHours(0, 0, 0, 0);
  if (ui.range === "today") return d >= start;
  if (ui.range === "week") { const w = new Date(start); w.setDate(w.getDate() - ((w.getDay() + 6) % 7)); return d >= w; }
  if (ui.range === "month") return d.getMonth() === now.getMonth() && d.getFullYear() === now.getFullYear();
  return true;
}
function visibleMeetings() {
  const all = (ui.state?.meetings || []).map(m => ({ ...m, date: new Date(m.start) })).filter(m => inRange(m.date));
  if (!ui.query) return all;
  if (!ui.hits) { const q = ui.query.toLowerCase(); return all.filter(m => (m.title + " " + m.people.join(" ")).toLowerCase().includes(q)); }
  return all.filter(m => ui.hits.has(m.id)).map(m => ({ ...m, snippet: ui.hits.get(m.id) }));
}
function renderList() {
  const list = visibleMeetings(); let html = "", last = "";
  for (const m of list) {
    const d = day(m.date); if (d !== last) { html += `<div class="day">${esc(d)}</div>`; last = d; }
    const live = ui.state.session === m.id && (ui.state.phase === "recording" || ui.state.phase === "starting");
    html += `<a href="#" class="item ${ui.page === "meeting" && ui.openId === m.id ? "on" : ""}" data-open="${esc(m.id)}">
      <div class="t">${esc(m.title)}</div>
      <div class="m">${esc(timeOf(m.date))} · ${m.minutes} min ${live ? '<span class="tag live">LIVE</span>' : ""}${m.drive ? '<span title="On Google Drive">☁️</span>' : ""}${!m.local ? '<span class="tag">Drive only</span>' : ""}</div>
      ${m.snippet ? `<div class="snip">${esc(m.snippet)}</div>` : ""}</a>`;
  }
  $("#list").innerHTML = html || `<div class="empty">${ui.query ? "No meetings match." : "No meetings yet.<br>They'll show up here."}</div>`;
}

// ---------- pages ----------
function renderPage(reset) {
  const page = $("#page");
  if (ui.page === "settings") { if (reset || !page.querySelector(".settings")) page.innerHTML = settingsHTML(); syncSettings(); return; }
  if (ui.page === "about") { const key = JSON.stringify(ui.state?.app); if (reset || page.dataset.about !== key || !page.querySelector(".about")) { page.dataset.about = key; page.innerHTML = aboutHTML(); } return; }
  if (ui.page === "meeting") { renderMeeting(reset); return; }
  const key = JSON.stringify([ui.range, ui.query, ui.hits && [...ui.hits.keys()], (ui.state?.meetings || []).map(m => m.id + m.title)]);
  if (!reset && page.dataset.home === key && page.querySelector(".grid")) return;
  page.dataset.home = key;
  page.innerHTML = homeHTML();
}

function homeHTML() {
  const ms = visibleMeetings().slice(0, 24);
  const hour = new Date().getHours(), hi = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening";
  const mark = { beach: "🌊", sunset: "🌅", seaglass: "🐚", wallflower: "🌼", mushroom: "🍄", fairy: "🧚" }[document.documentElement.dataset.theme] || "🌼";
  return `<div class="wrap"><div class="hero"><h1>${hi} ${mark}</h1><div class="meta">Your meetings, transcribed on this Mac with names from Zoom. ${ui.state?.meetings?.length || 0} saved.</div></div>
    <div class="grid">${ms.map(m => `<div class="card mcard" data-open="${esc(m.id)}"><div class="t">${esc(m.title)}</div>
      <div class="m">${esc(day(m.date))} · ${esc(timeOf(m.date))} · ${m.minutes} min</div>
      <div class="p">${esc(m.people.slice(0, 5).join(", "))}${m.people.length > 5 ? " +" + (m.people.length - 5) : ""}</div></div>`).join("") || `<div class="empty">Nothing here yet.</div>`}</div></div>`;
}

function renderMeeting(reset) {
  const page = $("#page"), m = ui.meeting;
  if (!m) { page.innerHTML = `<div class="wrap"><div class="empty">Loading…</div></div>`; return; }
  const scrolledToEnd = page.scrollHeight - page.scrollTop - page.clientHeight < 80;
  const keep = !reset ? page.scrollTop : 0;
  const started = new Date(m.start);
  const tabs = [["transcript", "Transcript"], ["withChat", "Transcript + chat"], ["chat", "Chat"], ["notes", "Notes"]];
  page.innerHTML = `<div class="wrap">
    <div class="hero">
      <h1 contenteditable="plaintext-only" spellcheck="false" id="title">${esc(m.title)}</h1>
      <div class="meta">${esc(day(started))} · ${esc(timeOf(started))} · ${m.minutes} min ${m.live ? ' · <span class="tag live">LIVE</span>' : ""}</div>
      <div class="people">${m.people.map(p => `<span class="person">${esc(p)}</span>`).join("")}</div>
      <div class="actions">
        <button class="btn small" id="undoBtn" ${m.canUndo ? "" : "disabled"}>↶ Undo</button>
        ${m.live ? "" : `<button class="btn small" id="notesBtn">✨ Rewrite notes</button>`}
        ${m.drive ? `<button class="btn small" id="driveBtn">☁️ Open in Drive</button>` : ""}
        <button class="btn small" id="folderBtn">📁 Folder</button>
      </div>
    </div>
    <div class="tabs">${tabs.map(([k, n]) => `<button class="tab ${ui.view === k ? "on" : ""}" data-view="${k}">${n}${k === "chat" && !m.hasChat ? "" : ""}</button>`).join("")}
      <span class="spacer"></span>${ui.view === "notes" ? "" : `<input id="filter" type="search" placeholder="Find in this meeting" value="${esc(ui.filter)}">`}</div>
    <div class="card" id="body">${ui.view === "notes" ? notesHTML(m.summary) : linesHTML(m)}</div></div>`;
  wireMeeting(m);
  if (m.live && ui.follow && (scrolledToEnd || reset)) page.scrollTop = page.scrollHeight; else page.scrollTop = keep;
}

function linesHTML(m) {
  const show = { transcript: k => k !== "chat", withChat: () => true, chat: k => k === "chat" }[ui.view];
  const q = ui.filter.toLowerCase();
  const atStart = m.entries.filter(e => e.kind === "join" && e.text === "in call at start").map(e => e.who);
  let rows = m.entries.filter(e => show(e.kind) && !(e.kind === "join" && e.text === "in call at start"));
  if (q) rows = rows.filter(e => (e.text || "").toLowerCase().includes(q) || (e.who || "").toLowerCase().includes(q));
  let html = "";
  if (ui.view !== "chat" && atStart.length && !q) html += `<div class="line event"><span class="time">0:00</span><span>In the call when recording started: ${esc(atStart.join(", "))}</span><span></span></div>`;
  for (const e of rows) {
    if (e.kind === "join" || e.kind === "leave" || e.kind === "meta") {
      const what = e.kind === "meta" ? "Recording resumed after an interruption" : `${esc(e.who)} ${e.kind === "join" ? "joined" : "left"}`;
      html += `<div class="line event" data-id="${esc(e.id)}"><span class="time">${fmtTime(e.t)}</span><span>${what}</span><span class="tools"><button class="icon" data-del title="Delete line">🗑</button></span></div>`;
      continue;
    }
    const chat = e.kind === "chat", unknown = !e.who || e.who === "Unknown speaker";
    const body = ui.editing === e.id
      ? `<textarea id="editBox">${esc(e.text)}</textarea><div class="editbar"><button class="btn primary small" data-save>Save</button><button class="btn ghost small" data-cancel>Cancel</button><span style="color:var(--muted);font-size:12px;align-self:center">⌘↩ to save · Esc to cancel</span></div>`
      : `<div class="text" title="Double-click to edit">${esc(e.text)}</div>`;
    html += `<div class="line ${chat ? "chat" : ""}" data-id="${esc(e.id)}">
      <span class="time">${chat ? esc(e.clock || fmtTime(e.t)) : fmtTime(e.t)}</span>
      <div>${chat ? '<span class="bubble">💬</span>' : ""}<button class="who ${unknown ? "unknown" : ""}" style="--sp:${speakerColor(e.who)}" data-who>${esc(e.who || "Unknown speaker")}</button>${body}</div>
      <span class="tools"><button class="icon" data-edit title="Edit text">✏️</button><button class="icon" data-del title="Delete line">🗑</button></span></div>`;
  }
  if (!rows.length) html += `<div class="empty">${q ? "Nothing matches." : ui.view === "chat" ? "No chat messages were captured." : m.live ? "Listening… lines appear a few seconds after they're spoken." : "No transcript."}</div>`;
  if (m.live) html += `<div class="livebar"><span class="dot rec"></span> Live — new lines appear as people talk <span style="flex:1"></span><label><input type="checkbox" id="follow" ${ui.follow ? "checked" : ""}> Follow along</label></div>`;
  return `<div class="lines">${html}</div>`;
}

function notesHTML(md) {
  if (!md) return `<div class="notes"><p class="empty">No notes yet. They're written when the meeting ends.</p></div>`;
  const out = []; let list = false;
  const inline = s => esc(s).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>").replace(/_(.+?)_/g, "<i>$1</i>");
  for (const raw of md.split("\n")) {
    const l = raw.trimEnd();
    if (/^# /.test(l)) continue;
    const li = l.match(/^\s*[-*] (\[( |x)\] )?(.*)$/);
    if (li) { if (!list) { out.push("<ul>"); list = true; } out.push(li[1] ? `<li class="todo">${li[2] === "x" ? "☑" : "☐"} ${inline(li[3])}</li>` : `<li>${inline(li[3])}</li>`); continue; }
    if (list) { out.push("</ul>"); list = false; }
    if (/^### /.test(l)) out.push(`<h3>${inline(l.slice(4))}</h3>`);
    else if (/^## /.test(l)) out.push(`<h2>${inline(l.slice(3))}</h2>`);
    else if (l.trim()) out.push(`<p>${inline(l)}</p>`);
  }
  if (list) out.push("</ul>");
  return `<div class="notes">${out.join("")}</div>`;
}

function wireMeeting(m) {
  const title = $("#title");
  title.addEventListener("keydown", e => { if (e.key === "Enter") { e.preventDefault(); title.blur(); } });
  title.addEventListener("blur", () => { const t = title.textContent.trim(); if (t && t !== m.title) post("title", { text: t }); });
  $("#undoBtn")?.addEventListener("click", () => post("undo"));
  $("#notesBtn")?.addEventListener("click", () => post("rewriteNotes"));
  $("#driveBtn")?.addEventListener("click", () => post("driveOpen", { url: m.drive }));
  $("#folderBtn")?.addEventListener("click", () => post("folder"));
  document.querySelectorAll("[data-view]").forEach(b => b.addEventListener("click", () => { ui.view = b.dataset.view; ui.editing = null; renderMeeting(true); }));
  const f = $("#filter"); f?.addEventListener("input", () => { ui.filter = f.value; const pos = f.selectionStart; renderMeeting(); const g = $("#filter"); g.focus(); g.setSelectionRange(pos, pos); });
  $("#follow")?.addEventListener("change", e => { ui.follow = e.target.checked; });
  const body = $("#body");
  body.addEventListener("dblclick", e => { const line = e.target.closest(".line[data-id]"); if (line && e.target.closest(".text")) startEdit(line.dataset.id); });
  body.addEventListener("click", e => {
    const line = e.target.closest(".line[data-id]"); if (!line) return;
    const id = line.dataset.id;
    if (e.target.closest("[data-edit]")) startEdit(id);
    else if (e.target.closest("[data-del]")) post("delete", { id });
    else if (e.target.closest("[data-save]")) { post("edit", { id, text: $("#editBox").value }); ui.editing = null; }
    else if (e.target.closest("[data-cancel]")) { ui.editing = null; renderMeeting(); }
    else if (e.target.closest("[data-who]")) speakerMenu(e.target.closest("[data-who]"), id);
  });
  const box = $("#editBox");
  if (box) {
    box.focus(); box.setSelectionRange(box.value.length, box.value.length);
    box.addEventListener("keydown", e => {
      if (e.key === "Enter" && e.metaKey) { post("edit", { id: ui.editing, text: box.value }); ui.editing = null; }
      if (e.key === "Escape") { ui.editing = null; renderMeeting(); }
    });
  }
}
function startEdit(id) { ui.editing = id; renderMeeting(); }
document.addEventListener("keydown", e => {
  // ⌘Z outside a text box undoes the last transcript fix (preventDefault keeps the Edit menu out of it)
  if (e.key === "z" && e.metaKey && !e.shiftKey && !e.target.closest("textarea, input, [contenteditable]") && ui.page === "meeting") { e.preventDefault(); post("undo"); }
});

function speakerMenu(btn, id) {
  const m = ui.meeting, cur = btn.textContent;
  const people = [...new Set([...(m.people || []), ...m.entries.map(e => e.who).filter(Boolean)])].filter(p => p !== "Unknown speaker");
  const pop = $("#pop"), r = btn.getBoundingClientRect();
  pop.innerHTML = `<div class="h">Who said this?</div>${people.filter(p => p !== cur).map(p => `<button data-p="${esc(p)}">${esc(p)}</button>`).join("")}
    <input id="otherName" placeholder="Someone else… (Enter)">
    <hr><div class="h">Rename “${esc(cur)}” from here on</div>${people.filter(p => p !== cur).map(p => `<button data-all="${esc(p)}">→ ${esc(p)}</button>`).join("")}`;
  pop.hidden = false;
  pop.style.left = Math.min(r.left, innerWidth - 260) + "px";
  pop.style.top = Math.min(r.bottom + 4, innerHeight - 370) + "px";
  pop.onclick = e => {
    const one = e.target.closest("[data-p]"), all = e.target.closest("[data-all]");
    if (one) { post("speaker", { id, who: one.dataset.p }); hidePop(); }
    if (all) { post("renameFrom", { id, who: all.dataset.all }); hidePop(); }
  };
  $("#otherName").addEventListener("keydown", e => { if (e.key === "Enter" && e.target.value.trim()) { post("speaker", { id, who: e.target.value.trim() }); hidePop(); } });
}
function hidePop() { $("#pop").hidden = true; }

// ---------- settings ----------
const sw = (id, on) => `<span class="switch"><input type="checkbox" id="${id}" ${on ? "checked" : ""}><span></span></span>`;

function settingsHTML() {
  const s = ui.state.settings, a = s.alert, p = ui.state.permissions;
  const mode = (k, t, d) => `<label class="radio ${s.startMode === k ? "on" : ""}"><input type="radio" name="mode" value="${k}" ${s.startMode === k ? "checked" : ""}><span><b>${t}</b><small>${d}</small></span></label>`;
  const perm = (k, n) => `<div class="perm"><span class="${p[k] ? "ok" : "bad"}">${p[k] ? "✔︎" : "✘"}</span><span style="flex:1">${n}</span>${p[k] ? "" : `<button class="btn small" data-perm="${k}">Allow…</button>`}</div>`;
  return `<div class="wrap settings"><h1>Settings</h1>
  <div class="card"><h2>Look</h2><p class="hint">Light or dark follows your Mac unless you pick one here. Every color scheme has both.</p>
    <div class="seg" id="appearance">${[["system", "Match System"], ["light", "Light"], ["dark", "Dark"]].map(([k, n]) => `<button data-appearance="${k}" class="${s.appearance === k ? "on" : ""}">${n}</button>`).join("")}</div>
    <div class="themes">${s.themes.map(t => `<button class="theme ${s.theme === t.id ? "on" : ""}" data-theme-pick="${t.id}"><div class="sw" data-theme="${t.id}"></div><div class="nm">${esc(t.name)}</div></button>`).join("")}</div></div>

  <div class="card"><h2>When a Zoom meeting starts</h2><p class="hint">Muriflora notices Zoom meetings by itself, and stops and writes the transcript when the meeting window closes.</p>
    <div class="radios">
      ${mode("ask", "Flash and beep until I start recording", "The menu-bar icon flashes, then beeps. Click it to start, or choose “Not this meeting”.")}
      ${mode("auto", "Start recording automatically", "Every Zoom meeting is recorded from the moment it starts.")}
      ${mode("off", "Do nothing", "Start recordings yourself.")}
    </div></div>

  <div class="card"><h2>Alert</h2><p class="hint">How the reminder sounds. Snooze or mute it any time from the menu-bar icon.</p>
    <div class="field"><label>Mute (flash only, no sound)</label>${sw("a-muted", a.muted)}</div>
    <div class="field"><label>Sound</label><select id="a-sound">${s.sounds.map(x => `<option value="${x.id}" ${x.id === a.sound ? "selected" : ""}>${esc(x.name)}</option>`).join("")}</select><button class="btn small" id="prevSound">▶︎ Play</button></div>
    <div class="field"><label>Volume</label><input type="range" id="a-volume" min="0" max="1" step="0.05" value="${a.volume}"></div>
    <div class="field"><label>Flash quietly for this long first (seconds)</label><input type="number" id="soundDelay" min="0" max="600" value="${s.soundDelay}"></div>
    <div class="field"><label>Plays in a row at first</label><input type="number" id="a-burstPlays" min="1" max="10" value="${a.burstPlays}"></div>
    <div class="field"><label>Then once every (seconds, 0 = never)</label><input type="number" id="a-repeatEvery" min="0" max="600" value="${a.repeatEvery}"></div>
    <div class="field"><label>Go quiet after (seconds)</label><input type="number" id="a-silenceAfter" min="10" max="3600" value="${a.silenceAfter}"></div>
    <div class="field"><label>Also say a phrase</label>${sw("a-speaks", a.speaks)}</div>
    <div class="field"><label>Phrase (<code>{meeting}</code> = meeting name)</label><input type="text" id="a-phrase" value="${esc(a.phrase)}"><button class="btn small" id="prevVoice">▶︎ Say</button></div>
    <div class="field"><label>Snooze all alerts</label><span id="snoozeBox"></span></div>
  </div>

  <div class="card"><h2>Recording</h2>
    <div class="field"><label>Open Zoom's chat panel when recording starts (needed to capture chat)</label>${sw("openChatPanel", s.openChatPanel)}</div>
    <div class="field"><label>Open Muriflora when I log in (and restart it if it crashes)</label>${sw("atLogin", s.atLogin)}</div>
    <div class="field"><label>Keep Muriflora up to date automatically</label>${sw("autoUpdate", ui.state.app.autoUpdate)}</div>
    <h2 style="margin-top:14px">Permissions</h2>${perm("accessibility", "Accessibility: read names and chat from Zoom")}${perm("screen", "Screen & System Audio Recording: hear Zoom")}${perm("microphone", "Microphone: hear you")}
  </div>

  <div class="card" id="claudeCard"><h2>Use with Claude</h2><p class="hint">Muriflora includes a read-only MCP server, so Claude can list, search and read your meetings and notes. It only reads your Muriflora folder: it can't record, change or send anything.</p>
    <div id="claudeRows"></div>
    <details><summary>Set it up by hand instead</summary>
      <p class="hint" style="margin-top:8px">Claude Code, in Terminal: <button class="btn small" data-copy="${esc(ui.state.app.mcpAdd)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpAdd)}</code>
      <p class="hint" style="margin-top:8px">Claude Desktop: Settings → Developer → Edit Config, under <code>mcpServers</code>: <button class="btn small" data-copy="${esc(ui.state.app.mcpDesktop)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpDesktop)}</code>
    </details>
    <p class="hint" style="margin-top:10px">Then ask Claude things like “what did we decide in yesterday's planning meeting?” or “find where Ana talked about the budget”.</p>
  </div>

  <div class="card"><h2>Keep on this Mac</h2><p class="hint">Older files go to the Trash, so they can still be recovered for a while.</p>
    <div class="field"><label>Keep audio for (days)</label><input type="number" id="audioDays" min="1" max="3650" value="${s.audioDays}"></div>
    <div class="field"><label>Keep transcripts and notes for (days)</label><input type="number" id="transcriptDays" min="1" max="36500" value="${s.transcriptDays}"></div>
    <div class="field"><label>Also move the Google Doc to Drive's trash when a transcript ages out</label>${sw("archiveDeletesDrive", s.archiveDeletesDrive)}</div>
  </div>

  <div class="card"><h2>Google Drive</h2><p class="hint">Each finished meeting becomes a Google Doc: notes first, then the transcript with chat. Edits update the same Doc. Muriflora can only see files it creates.</p>
    <div class="field"><label>Save meetings to Google Drive</label>${sw("driveEnabled", s.driveEnabled)}</div>
    <div class="field"><label>Folder (use / for sub-folders)</label><input type="text" id="driveFolder" value="${esc(s.driveFolder)}"></div>
    <div class="field"><label>OAuth client ID</label><input type="text" id="googleClientID" value="${esc(s.googleClientID)}"></div>
    <div class="field"><label>OAuth client secret ${s.hasSecret ? "(saved)" : ""}</label><input type="password" id="secret" placeholder="${s.hasSecret ? "••••••••" : ""}"></div>
    <div class="field"><label id="driveState">${s.driveConnected ? '<span class="ok">✔︎ Connected</span>' : "Not connected"}${ui.state.driveStatus ? " · " + esc(ui.state.driveStatus) : ""}</label>
      ${s.driveConnected ? `<button class="btn small" id="uploadPending">Upload meetings not on Drive yet</button><button class="btn ghost small" id="disconnect">Disconnect</button>` : `<button class="btn primary small" id="connect">Connect to Google Drive…</button>`}</div>
    <details><summary>How to get a client ID</summary><ol>
      <li>Open <a href="https://console.cloud.google.com/">console.cloud.google.com</a> and pick or create a project.</li>
      <li>APIs &amp; Services → Library → enable <b>Google Drive API</b>.</li>
      <li>APIs &amp; Services → OAuth consent screen: set it up (<i>Internal</i>, if your Workspace allows it).</li>
      <li>Credentials → Create credentials → OAuth client ID → Application type <b>Desktop app</b>.</li>
      <li>Paste the client ID and secret above, then Connect.</li></ol></details>
  </div></div>`;
}

function syncSettings() {
  const s = ui.state.settings, page = $("#page");
  if (page.dataset.wired) {
    const st = $("#driveState"); if (st) st.innerHTML = (s.driveConnected ? '<span class="ok">✔︎ Connected</span>' : "Not connected") + (ui.state.driveStatus ? " · " + esc(ui.state.driveStatus) : "");
    renderSnooze(); renderClaude(); return;
  }
  page.dataset.wired = "1";
  const send = values => post("settings", { values });
  page.addEventListener("change", e => {
    const t = e.target, id = t.id;
    if (t.name === "mode") { send({ startMode: t.value }); document.querySelectorAll(".radio").forEach(r => r.classList.toggle("on", r.contains(t))); return; }
    if (id.startsWith("a-")) {
      const k = id.slice(2), v = t.type === "checkbox" ? t.checked : t.type === "range" || t.type === "number" ? Number(t.value) : t.value;
      send({ alert: { [k]: v } }); return;
    }
    if (["openChatPanel", "atLogin", "archiveDeletesDrive", "driveEnabled", "autoUpdate"].includes(id)) send({ [id]: t.checked });
    if (["audioDays", "transcriptDays", "soundDelay"].includes(id)) send({ [id]: Number(t.value) });
    if (["driveFolder", "googleClientID"].includes(id)) send({ [id]: t.value });
  });
  page.addEventListener("click", e => {
    const th = e.target.closest("[data-theme-pick]");
    if (th) { document.documentElement.dataset.theme = th.dataset.themePick; send({ theme: th.dataset.themePick }); document.querySelectorAll(".theme").forEach(x => x.classList.toggle("on", x === th)); renderList(); }
    const ap = e.target.closest("[data-appearance]");
    if (ap) { send({ appearance: ap.dataset.appearance }); document.querySelectorAll("[data-appearance]").forEach(x => x.classList.toggle("on", x === ap)); }
    const pm = e.target.closest("[data-perm]"); if (pm) post("permission", { kind: pm.dataset.perm });
    if (e.target.id === "prevSound") post("previewSound");
    if (e.target.id === "prevVoice") post("previewVoice");
    if (e.target.id === "connect") post("connectDrive", { clientID: $("#googleClientID").value, secret: $("#secret").value });
    if (e.target.id === "disconnect") post("disconnectDrive");
    if (e.target.id === "uploadPending") post("uploadPending");
    const cp = e.target.closest("[data-copy]"); if (cp) { post("copy", { text: cp.dataset.copy }); cp.textContent = "Copied ✓"; }
    const cl = e.target.closest("[data-claude]"); if (cl) { cl.disabled = true; cl.textContent = "Setting up…"; post("claudeSetup", { which: cl.dataset.claude }); }
    if (e.target.closest("[data-claude-restart]")) post("claudeRestartDesktop");
    const sn = e.target.closest("[data-snooze]"); if (sn) post("snooze", { minutes: Number(sn.dataset.snooze) });
  });
  renderSnooze(); renderClaude();
}
const CLAUDE_TEXT = {
  ready: ['<span class="ok">✔︎ Connected</span>', ""],
  missing: ["Not connected", "Connect"],
  stale: ["Set up for an older copy of Muriflora", "Fix"],
  notInstalled: ["Not installed", ""],
};
function renderClaude() {
  const box = $("#claudeRows"), c = ui.state.claude; if (!box || !c) return;
  const row = (k, name) => { const [t, b] = CLAUDE_TEXT[c[k]] || ["", ""];
    return `<div class="field"><label><b>${name}</b> · ${t}</label>${b ? `<button class="btn primary small" data-claude="${k}">${b}</button>` : ""}</div>`; };
  box.innerHTML = row("code", "Claude Code") + row("desktop", "Claude Desktop")
    + (c.message ? `<p class="hint">${esc(c.message)}${c.desktop === "ready" && c.desktopRunning && /restart/i.test(c.message) && !/Restarting/.test(c.message) ? ` <button class="btn small" data-claude-restart>Restart Claude Desktop now</button>` : ""}</p>` : "");
}
function renderSnooze() {
  const box = $("#snoozeBox"); if (!box) return;
  const until = ui.state.settings.snoozedUntil;
  box.innerHTML = until
    ? `Snoozed until ${esc(new Date(until).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }))} <button class="btn small" data-snooze="0">Resume</button>`
    : [[30, "30 min"], [60, "1 hour"], [180, "3 hours"]].map(([m, n]) => `<button class="btn ghost small" data-snooze="${m}">${n}</button>`).join(" ");
}

// ---------- about ----------
function aboutHTML() {
  const a = ui.state?.app || {};
  const built = [a.build && "build " + esc(a.build), a.commit && "commit " + esc(a.commit)].filter(Boolean).join(" · ");
  const upd = a.update
    ? `<p><b>Muriflora ${esc(a.update.version)} is available.</b> You have ${esc(a.version)}.</p>
       ${a.update.notes ? `<div class="notes-pre">${esc(a.update.notes)}</div>` : ""}
       <p>${a.installing ? `<b>Installing ${esc(a.installing)}…</b> This takes a few minutes; Muriflora reopens by itself when it's done.`
          : a.canInstall ? `<button class="btn primary" id="installUpd">Install ${esc(a.update.version)} now</button> <a href="#" data-url="${esc(a.update.url)}" style="margin-left:8px">What's new</a>`
          : `<button class="btn primary" data-url="${esc(a.update.url)}">Get version ${esc(a.update.version)} on GitHub</button>`}</p>`
    : `<p>${esc(a.updateStatus || "")}${a.lastChecked ? ` <span class="pron">Last checked ${esc(new Date(a.lastChecked).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" }))}.</span>` : ""}</p>`;
  return `<div class="wrap about">
  <div class="top">${LOGO()}<h1>Muriflora</h1><div class="ver">Version ${esc(a.version || "")}${built ? " (" + built + ")" : ""}</div>
    <p class="tagline">Meeting transcripts with real names, made on your Mac.</p></div>

  <div class="card"><h2>Updates</h2>${upd}
    <p><button class="btn" id="checkUpd" ${a.checking ? "disabled" : ""}>${a.checking ? "Checking…" : "Check for Updates"}</button>
    ${a.repo ? `<a href="#" data-url="https://github.com/${esc(a.repo)}" style="margin-left:10px">github.com/${esc(a.repo)}</a>` : ""}</p>
    ${a.installError ? `<p class="bad">${esc(a.installError)}</p>` : ""}
    <div class="field"><label>Keep Muriflora up to date automatically<br><span class="pron">Off: Muriflora tells you about new versions and you choose when to install. On: it installs them by itself when nothing is being recorded.</span></label>${sw("autoUpdateAbout", a.autoUpdate)}</div>
    <p class="pron">${a.canInstall ? "Updates are built from the copy of the code this app was installed from." : "This copy wasn't installed from a git checkout, so updates are only announced."} Checking sends nothing about you or your meetings.</p></div>

  <div class="card"><h2>The name</h2>
    <p><b>Muriflora</b> <span class="pron">(mur-ih-FLOR-uh)</span> is a Latin-style name for the wallflower: <i>mūrus</i> is a wall (<i>mūrī</i>, “of the wall”) and <i>flōs, flōris</i> is a flower, the word behind <i>Flōra</i>, the Roman goddess of flowers. It's a made-up compound rather than a word the Romans used; botanists call the plant <i>Erysimum cheiri</i>.</p>
    <ul>
      <li>The wallflower belongs to the cabbage and mustard family, Brassicaceae. Each flower has four petals set in a cross, the shape in the logo, which gave the family its old name, Cruciferae, “the cross-bearers”.</li>
      <li>It's thought to come from the eastern Mediterranean and has grown wild across Europe for centuries. It roots in the cracks of old walls, castle ruins, cliffs and quarries, living on lime mortar and almost no soil, which is how it got its name.</li>
      <li>It flowers in spring in gold, orange, rust and deep red, with a strong sweet scent. Tudor and Elizabethan gardeners called it the wall gillyflower.</li>
      <li>Robert Herrick's 1648 poem “How the Wall-flower came first, and why so called” tells of a girl who fell from a wall as she climbed to meet her love, and was turned into the flower.</li>
      <li>In the Victorian language of flowers, the wallflower meant faithfulness in adversity.</li>
      <li>Since the early 1800s, a “wallflower” has also been someone at the edge of the dance, watching rather than joining in.</li>
    </ul>
    <p>That's the job: Muriflora sits quietly at the edge of your meetings. It doesn't join the call or show up in the participant list, and your audio never leaves your Mac. It listens, notices who's talking, and keeps faithful notes.</p></div>

  <div class="card"><h2>How it works</h2>
    <p>Speech is turned into text by macOS on this Mac. Names come from Zoom's own screen: the green edge around whoever is talking. Notes are written by Claude when the meeting ends.</p>
    <p class="pron">Meetings are kept in your Documents folder, in Muriflora.</p></div>
  </div>`;
}
document.addEventListener("change", e => { if (e.target.id === "autoUpdateAbout") post("settings", { values: { autoUpdate: e.target.checked } }); });
document.addEventListener("click", e => {
  if (e.target.id === "installUpd") { e.target.disabled = true; e.target.textContent = "Installing…"; post("installUpdate"); }
  const u = e.target.closest("[data-url]"); if (u) { e.preventDefault(); post("openURL", { url: u.dataset.url }); }
  if (e.target.id === "checkUpd") post("checkUpdates");
});

post("ready");
