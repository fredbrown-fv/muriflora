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
    if (type === "state") { ui.state = data; applyTheme(); applyA11y(); announceStatus(); renderNow(); renderList(); renderBanners(); renderFoot(); if (ui.page !== "meeting") renderPage(); }
    else if (type === "view") { if (ui.page === "meeting") { ui.view = data.view; ui.editing = null; renderMeeting(true); } }
    else if (type === "nav") { navMeeting(data.to); }
    else if (type === "scrollTo") { const sec = document.getElementById(data.id)?.closest("section[data-cat]"); if (sec) { ui.setCat = sec.dataset.cat; const q = $("#setq"); if (q) q.value = ""; filterSettings(); } setTimeout(() => document.getElementById(data.id)?.scrollIntoView({ behavior: "smooth", block: "start" }), 50); }
    else if (type === "settingsCat") { ui.setCat = data.cat; go("settings"); setTimeout(() => document.querySelector(`.setnav [data-cat-pick="${data.cat}"]`)?.focus(), 30); }
    else if (type === "palette") { openPalette(data.mode || "all"); }
    else if (type === "focusSearch") { const q = $("#q"); q.focus(); q.select(); }
    else if (type === "focusFilter" && ui.page === "settings") { const q = $("#setq"); q?.focus(); q?.select(); }
    else if (type === "focusFilter") { const f = $("#filter"); if (f) { f.focus(); f.select(); } else { const q = $("#q"); q.focus(); q.select(); } }
    else if (type === "meeting") { const first = !ui.meeting || ui.meeting.id !== data.id; announceLines(data, first); ui.meeting = data; ui.openId = data.id; if (first) ui.filter = ""; renderPage(first); renderList(); }
    else if (type === "route") { go(data.page, data.id); }
    else if (type === "partial") { ui.partial = data.lines || []; renderPartial(); }
    else if (type === "diagnostics") { const d = $("#fbDiagText"); if (d) d.textContent = data.text; }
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
// ---------- accessibility ----------
// the app sends these inside settings
const A = () => ui.state?.settings?.a11y || {};
const mq = q => window.matchMedia(q).matches;
function setA11y(v) { ui.state.settings.a11y = { ...A(), ...v }; applyA11y(); post("settings", { values: { a11y: v } }); }
function showTextSize(v) { const l = $("#textSizeVal"); if (l) l.textContent = Math.round(v * 100) + "%"; $("#x-textSize")?.setAttribute("aria-valuetext", Math.round(v * 100) + " percent"); }
function applyA11y() {
  const a = A(), c = document.documentElement.classList;
  c.toggle("a11y-contrast", a.contrast === "more" || mq("(prefers-contrast: more)"));
  c.toggle("a11y-reduce", a.motion === "reduce" || mq("(prefers-reduced-motion: reduce)"));
  c.toggle("a11y-spacing", !!a.spacing);
  c.toggle("font-verdana", a.font === "verdana");
  c.toggle("font-mono", a.font === "mono");
  c.toggle("a11y-big", !!a.bigTargets);
  c.toggle("a11y-tools", !!a.showTools);
  c.toggle("a11y-captions", !!a.captions);
}
["(prefers-contrast: more)", "(prefers-reduced-motion: reduce)"].forEach(q => window.matchMedia(q).addEventListener?.("change", applyA11y));

// VoiceOver hears what's put in these (they're off-screen): one polite, one for the transcript
function say(text, where = "announce") {
  const el = document.getElementById(where); if (!el || !text) return;
  el.textContent = ""; setTimeout(() => { el.textContent = text; }, 60);
}
let lastStatus = null;
function announceStatus() {
  const st = ui.state, now = !st ? null : st.phase === "finishing" ? "finishing" : st.phase === "recording" ? (st.paused ? "paused" : "recording") : "idle";
  if (lastStatus !== null && now !== lastStatus && A().announceStatus !== false) {
    const text = { recording: lastStatus === "paused" ? "Transcribing again." : "Recording started.", paused: "Transcription paused.",
      finishing: "Recording stopped. Writing the transcript.", idle: lastStatus === "finishing" ? "Transcript done." : "Recording stopped." }[now];
    say(text);
  }
  lastStatus = now;
}
// new finished words in the open meeting; a paragraph that grows reads only the new part
let heard = new Map();
function announceLines(m, first) {
  const speech = (m.entries || []).filter(e => e.kind === "speech" || e.kind === "chat");
  if (first || !A().announceLines || !m.live) { heard = new Map(speech.map(e => [e.id, e.text || ""])); return; }
  const out = [];
  for (const e of speech) {
    const old = heard.get(e.id), t = e.text || "";
    if (old === undefined) out.push(`${e.who || "Unknown speaker"}${e.kind === "chat" ? " in chat" : ""}: ${t}`);
    else if (t.length > old.length && t.startsWith(old)) out.push(t.slice(old.length).trim());
    heard.set(e.id, t);
  }
  if (out.length) say(out.join(" "), "announceLines");
}
function lineLabel(l) {
  const who = l.querySelector(".who")?.textContent || "", text = l.querySelector(".text")?.textContent || l.textContent;
  const time = l.querySelector(".time")?.textContent || "";
  return `${who ? who + ", " : ""}${time}: ${text}`.trim().slice(0, 600);
}
function firstControl(root) {
  if (!root) return null;
  return [...root.querySelectorAll("input, select, textarea, button, a[href], summary, [tabindex='0']")]
    .find(el => !el.disabled && el.offsetParent !== null && !el.closest("[hidden]") && !(el.type === "radio" && !el.checked));
}
// labels the page's markup doesn't carry: icon buttons get their tooltip as a name, switches get their row's
// label, and emoji that are only decoration are hidden from VoiceOver
function labelThings(root) {
  root.querySelectorAll("button[title]:not([aria-label])").forEach(b => { if (!/[a-z]{2}/i.test(b.textContent)) b.setAttribute("aria-label", b.title); });
  root.querySelectorAll(".switch input:not([aria-label])").forEach(i => {
    const lab = i.closest(".field")?.querySelector("label:not(.switch)");
    if (lab) { const t = lab.cloneNode(true); t.querySelectorAll(".pron").forEach(x => x.remove()); i.setAttribute("aria-label", t.textContent.trim()); }
    i.setAttribute("role", "switch");
  });
  root.querySelectorAll(".bubble, .dot, .caret").forEach(x => x.setAttribute("aria-hidden", "true"));
  root.querySelectorAll("#partial").forEach(x => x.setAttribute("aria-hidden", "true"));
}
new MutationObserver(ms => { for (const m of ms) for (const n of m.addedNodes) if (n.nodeType === 1) labelThings(n.parentNode || n); })
  .observe(document.body, { childList: true, subtree: true });
labelThings(document.body);

function applyTheme() { const t = ui.state?.settings?.theme || "beach"; if (document.documentElement.dataset.theme !== t) document.documentElement.dataset.theme = t; }

function go(page, id) {
  ui.page = page;
  if (page === "meeting" && id && id !== ui.openId) { ui.openId = id; ui.meeting = null; post("open", { id }); }
  $("#nav-home").classList.toggle("on", page === "home" || page === "meeting");
  $("#nav-settings").classList.toggle("on", page === "settings");
  ["home", "settings"].forEach(k => { const on = k === "settings" ? page === "settings" : page === "home" || page === "meeting"; on ? $("#nav-" + k).setAttribute("aria-current", "page") : $("#nav-" + k).removeAttribute("aria-current"); });
  renderPage(true); renderList();
}
document.addEventListener("click", e => {
  const r = e.target.closest("[data-route]"); if (r) { e.preventDefault(); go(r.dataset.route); }
  if (e.target.closest("[data-route-ai]")) { e.preventDefault(); ui.setCat = "ai"; go("settings"); }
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
      : a.installWaiting || a.relaunchWaiting ? `<a href="#" data-route="about" class="upd">Update after this recording</a>`
      : a.update ? `<a href="#" data-route="about" class="upd">⬆︎ ${esc(a.updateVerb || "Update to")} ${esc(a.update.version)}</a>` : `<span>v${esc(a.version)} <span class="beta">${a.earlyBuild ? "early" : "beta"}</span></span>`);
}

// ---------- "now" card ----------
function renderNow() {
  const s = ui.state; if (!s) return;
  const el = $("#now");
  let dot = "", label = "Ready", talk = "", sub = "", btn = "";
  if (s.phase === "recording" || s.phase === "starting") {
    dot = s.paused ? "paused" : "rec";
    label = s.phase === "starting" ? "Starting…" : (s.paused ? "Paused · " : "Recording · ") + fmtClock(s.elapsed);
    talk = s.paused ? "⏸ Nothing is being transcribed" : s.talking ? "🎙️ " + esc(s.talking) : (s.phase === "recording" ? "Listening…" : "");
    const nt = s.notice || {};
    const noted = { posted: "note posted in chat", already: "already noted in chat" + (nt.detail ? " by " + nt.detail : ""), self: "you're telling people", posting: "posting note…" }[nt.state];
    sub = [s.people ? s.people + " in the call" : "", noted ? "💬 " + noted : ""].filter(Boolean).join(" · ");
    const pauseBtn = s.phase !== "recording" ? "" : s.paused
      ? `<button class="btn primary small grow" id="resumeBtn" title="Resume transcribing (⌥⌘P)">▶ Resume</button>`
      : `<button class="btn ghost small grow" id="pauseBtn" title="Pause transcribing (⌥⌘P)">⏸ Pause</button>`;
    btn = `<div class="row" style="gap:6px">${pauseBtn}<button class="btn danger small grow" id="stopBtn">■ Stop</button></div>
      <button class="btn ghost small wide" style="margin-top:6px" data-open="${esc(s.session || "")}" ${s.session ? "" : "disabled"}>Live transcript</button>`;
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
  // State arrives several times a second while people talk. Only the parts that changed are redrawn: rebuilding
  // the buttons between a press and its release would swallow the click.
  if (!el.querySelector(":scope > .nowhead")) {
    el.innerHTML = `<div class="row nowhead"><span class="dot"></span><span class="label"></span></div><div class="talk"></div><div class="sub" style="margin:-8px 0 10px"></div><div class="nowbtns"></div>`;
    el.addEventListener("click", e => {
      const act = { startBtn: "start", stopBtn: "stop", pauseBtn: "pause", resumeBtn: "resume", forceBtn: "forceStop", declineBtn: "decline" }[e.target.closest("button")?.id];
      if (act) post(act);
    });
  }
  const set = (sel, html) => { const n = el.querySelector(sel); if (n.innerHTML !== html) n.innerHTML = html; return n; };
  el.querySelector(".nowhead .dot").className = `dot ${dot}`;
  set(".nowhead .label", label);
  set(".talk", talk);
  set(".sub", sub ? esc(sub) : "").hidden = !sub;
  const btns = el.querySelector(".nowbtns");
  if (btns.dataset.html !== btn) { btns.dataset.html = btn; btns.innerHTML = btn; }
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
  const nt = s.notice || {}, live = s.phase === "recording" || s.phase === "starting";
  if (live && (nt.state === "ask" || nt.state === "failed")) out.push(`<div class="banner ${nt.state === "failed" ? "warn" : ""}"><div class="grow">💬 ${nt.state === "failed"
      ? `<b>Couldn't post the note in Zoom's chat</b> (${esc(nt.detail || "")}). Let people know another way, or try again.`
      : `<b>Let people know you're transcribing.</b> Some places require everyone in a conversation to agree.`}</div>
    <button class="btn primary small" id="noticePost">${nt.state === "failed" ? "Try again" : "Post note in chat"}</button><button class="btn ghost small" id="noticeSelf">I'll tell them myself</button></div>`);
  if (s.problem) out.push(`<div class="banner bad"><div class="grow">${esc(s.problem)}</div><button class="btn small" id="dismissProblem">Dismiss</button></div>`);
  if (s.warning && (s.phase === "recording" || s.phase === "starting")) out.push(`<div class="banner warn"><div class="grow">⚠️ ${esc(s.warning)}</div></div>`);
  if (s.driveStatus && /fail|error|Couldn/i.test(s.driveStatus)) out.push(`<div class="banner bad"><div class="grow">${esc(s.driveStatus)}</div></div>`);
  $("#banners").innerHTML = out.join("");
  document.querySelectorAll("[data-perm]").forEach(b => b.addEventListener("click", () => post("permission", { kind: b.dataset.perm })));
  $("#noticePost")?.addEventListener("click", e => { e.target.disabled = true; e.target.textContent = "Posting…"; post("noticePost"); });
  $("#noticeSelf")?.addEventListener("click", () => post("noticeSelf"));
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
  if (ui.page === "feedback") { if (reset || !page.querySelector(".feedback")) { page.innerHTML = feedbackHTML(); wireFeedback(); } return; }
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
  // live lines re-render the page often: keep what's being typed
  const box = $("#editBox"), draft = box && { v: box.value, a: box.selectionStart, b: box.selectionEnd };
  const t0 = $("#title"), titling = t0 && document.activeElement === t0 ? t0.textContent : null;
  const fl = document.activeElement?.closest?.("#body .line[data-id]");
  ui.restoreLineFocus = fl === document.activeElement; if (fl) ui.lineFocus = fl.dataset.id;
  const started = new Date(m.start);
  const tabs = [["transcript", "Transcript"], ["withChat", "Transcript + chat"], ["chat", "Chat"], ["notes", "Notes"]];
  page.innerHTML = `<div class="wrap">
    <div class="hero">
      <h1 contenteditable="plaintext-only" spellcheck="false" id="title">${esc(m.title)}</h1>
      <div class="meta">${esc(day(started))} · ${esc(timeOf(started))} · ${m.minutes} min ${m.live ? ' · <span class="tag live">LIVE</span>' : ""}</div>
      <div class="people">${m.people.map(p => `<span class="person">${esc(p)}</span>`).join("")}</div>
      ${aiInfoHTML(m)}
      <div class="actions">
        <button class="btn small" id="undoBtn" ${m.canUndo ? "" : "disabled"}>↶ Undo</button>
        ${m.live || !m.aiEnabled ? "" : `<button class="btn small" id="notesBtn">✨ Rewrite notes</button>`}
        ${m.drive ? `<button class="btn small" id="driveBtn">☁️ Open in Drive</button>` : ""}
        <button class="btn small" id="folderBtn">📁 Folder</button>
      </div>
    </div>
    <div class="tabs">${tabs.map(([k, n]) => `<button class="tab ${ui.view === k ? "on" : ""}" data-view="${k}" aria-pressed="${ui.view === k}">${n}${k === "chat" && !m.hasChat ? "" : ""}</button>`).join("")}
      <span class="spacer"></span>${ui.view === "notes" ? "" : `<input id="filter" type="search" placeholder="Find in this meeting" value="${esc(ui.filter)}">`}</div>
    <div class="card" id="body">${ui.view === "notes" ? notesHTML(m.summary) : linesHTML(m)}</div></div>`;
  wireMeeting(m);
  if (draft && $("#editBox")) { const b = $("#editBox"); b.value = draft.v; b.setSelectionRange(draft.a, draft.b); }
  if (titling !== null) { const t = $("#title"); t.textContent = titling; t.focus(); const r = document.createRange(); r.selectNodeContents(t); r.collapse(false); getSelection().removeAllRanges(); getSelection().addRange(r); }
  renderPartial();
  if (m.live && ui.follow && (scrolledToEnd || reset)) page.scrollTop = page.scrollHeight; else page.scrollTop = keep;
}

// What's being said right now (not final yet): grey lines under the transcript, replaced as the words settle.
function renderPartial() {
  const el = $("#partial"); if (!el) return;
  const page = $("#page"), atEnd = page.scrollHeight - page.scrollTop - page.clientHeight < 80;
  const lines = (ui.meeting?.live ? ui.partial || [] : []).slice().sort((a, b) => a.t - b.t);
  el.innerHTML = lines.map(l => `<div class="line partial"><span class="time">${fmtTime(l.t)}</span>
    <div><span class="who" style="--sp:${speakerColor(l.who)}">${esc(l.who || "Unknown speaker")}</span><div class="text">${esc(l.text)}<span class="caret"></span></div></div><span></span></div>`).join("");
  if (ui.follow && atEnd) page.scrollTop = page.scrollHeight;
}

// Words the cleanup pass fixed get a dotted underline; hovering shows what speech-to-text heard.
function withFixes(text, fixes) {
  let html = esc(text), from = 0;  // fixes come in reading order: search after the last one, never inside it
  for (const f of fixes) {
    const to = esc(f.to), i = html.indexOf(to, from);
    if (i < 0) continue;
    const mark = `<span class="fixed" title="Heard “${esc(f.from)}”">${to}</span>`;
    html = html.slice(0, i) + mark + html.slice(i + to.length);
    from = i + mark.length;
  }
  return html;
}

function linesHTML(m) {
  const show = { transcript: k => k !== "chat", withChat: () => true, chat: k => k === "chat" }[ui.view];
  const q = ui.filter.toLowerCase();
  const atStart = m.entries.filter(e => e.kind === "join" && e.text === "in call at start").map(e => e.who);
  let rows = m.entries.filter(e => show(e.kind) && !(e.kind === "join" && e.text === "in call at start"));
  if (q) rows = rows.filter(e => (e.text || "").toLowerCase().includes(q) || (e.who || "").toLowerCase().includes(q));
  let html = "";
  if (ui.view !== "chat" && atStart.length && !q) html += `<div class="line event"><span class="time">0:00</span><span>In the call when recording started: ${esc(atStart.join(", "))}</span><span></span></div>`;
  // a follow-on line from the same person (meetings recorded before paragraphs were joined) shows without its own
  // time and name, so it reads as one paragraph; same limits as Paragraphs in Session.swift
  const groups = [];
  for (const e of rows) {
    const g = groups[groups.length - 1];
    if (e.kind === "speech" && !q && g && g.kind === "speech" && g.who === e.who && e.t - g.endT < 2 && (e.end || e.t) - g.t < 35) {
      g.parts.push(e); g.endT = e.end || e.t; g.text += " " + e.text;
    } else groups.push({ ...e, parts: [e], endT: e.end || e.t });
  }
  for (const e of groups) {
    const ids = e.parts.map(p => p.id).join(",");
    if (e.kind === "join" || e.kind === "leave" || e.kind === "meta") {
      const what = e.kind === "meta" ? ({ paused: "⏸ Transcription paused", unpaused: "▶ Transcription resumed" }[e.text] || "Recording resumed after an interruption") : `${esc(e.who)} ${e.kind === "join" ? "joined" : "left"}`;
      html += `<div class="line event" data-id="${esc(e.id)}"><span class="time">${fmtTime(e.t)}</span><span>${what}</span><span class="tools"><button class="icon" data-del title="Delete line">🗑</button></span></div>`;
      continue;
    }
    const chat = e.kind === "chat", unknown = !e.who || e.who === "Unknown speaker";
    const body = ui.editing === e.id
      ? `<textarea id="editBox">${esc(e.text)}</textarea><div class="editbar"><button class="btn primary small" data-save>Save</button><button class="btn ghost small" data-cancel>Cancel</button><span style="color:var(--muted);font-size:12px;align-self:center">⌘↩ to save · Esc to cancel</span></div>`
      : `<div class="text" title="Double-click to edit">${withFixes(e.text, e.parts.flatMap(p => p.fixes || []))}</div>`;
    html += `<div class="line ${chat ? "chat" : ""}" data-id="${esc(e.id)}" data-ids="${esc(ids)}">
      <span class="time">${chat ? esc(e.clock || fmtTime(e.t)) : fmtTime(e.t)}</span>
      <div>${chat ? '<span class="bubble">💬</span>' : ""}<button class="who ${unknown ? "unknown" : ""}" style="--sp:${speakerColor(e.who)}" data-who>${esc(e.who || "Unknown speaker")}</button>${body}</div>
      <span class="tools"><button class="icon" data-edit title="Edit text">✏️</button><button class="icon" data-del title="Delete line">🗑</button></span></div>`;
  }
  if (!rows.length) html += `<div class="empty">${q ? "Nothing matches." : ui.view === "chat" ? "No chat messages were captured." : m.live ? "Listening…" : "No transcript."}</div>`;
  if (m.live && ui.view !== "chat" && !q) html += `<div id="partial"></div>`;
  if (m.live) html += `<div class="livebar"><span class="dot ${ui.state?.paused ? "paused" : "rec"}"></span> ${ui.state?.paused ? "Paused — nothing is being transcribed" : "Live — words appear as people talk"} <span style="flex:1"></span><label><input type="checkbox" id="follow" ${ui.follow ? "checked" : ""}> Follow along</label></div>`;
  return `<div class="lines">${html}</div>`;
}

// What AI did to this meeting, when, and how many tokens it used; or, with AI clean-up off, what that means.
function aiInfoHTML(m) {
  const runs = m.ai || [];
  const when = iso => { const d = new Date(iso); return `${day(d)} ${timeOf(d)}`; };
  const tok = r => r.tokens != null ? ` · ${Number(r.tokens).toLocaleString()} tokens` : "";
  const what = r => r.task === "cleanup"
    ? `Transcript cleaned up by ${esc(r.provider)}: ${r.fixes ? `${r.fixes} misheard word${r.fixes === 1 ? "" : "s"} fixed (underlined)` : "nothing to fix"}`
    : `Notes written by ${esc(r.provider)}`;
  if (runs.length) {
    const total = runs.reduce((n, r) => n + (r.tokens || 0), 0);
    return `<div class="aiinfo">✨ ${runs.map(r => `<span title="${esc([r.model, r.input != null ? `${r.input} in, ${r.output} out` : ""].filter(Boolean).join(" · "))}">${what(r)} · ${esc(when(r.at))}${tok(r)}</span>`).join("<br>")}${runs.length > 1 && total ? `<br><span class="muted">${total.toLocaleString()} tokens in all</span>` : ""}</div>`;
  }
  if (!m.aiEnabled && !m.live) return `<div class="aiinfo muted">AI clean-up is off: misheard words aren't fixed and there are no notes. <a href="#" data-route-ai>Turn it on in Settings</a></div>`;
  return "";
}

function notesHTML(md) {
  if (!md && !ui.meeting?.aiEnabled) return `<div class="notes"><p class="empty">No notes: AI clean-up is off. Turn it on in Settings → AI clean-up to get notes for meetings from then on.</p></div>`;
  if (!md) return `<div class="notes"><p class="empty">No notes yet. They're written when the meeting ends.</p></div>`;
  return `<div class="notes">${mdHTML(md)}</div>`;
}

/// Markdown as written in meeting notes and release notes: headings, lists, bold, italics, `code` and links.
function mdHTML(md) {
  const out = []; let list = false;
  const inline = s => esc(s)
    .replace(/`([^`]+)`/g, "<code>$1</code>")
    .replace(/\*\*(.+?)\*\*/g, "<b>$1</b>")
    .replace(/(^|[\s(])[_*]([^_*\s][^_*]*?)[_*](?=[\s.,;:!?)]|$)/g, "$1<i>$2</i>")
    .replace(/\[([^\]]+)\]\((https:\/\/[^)\s]+)\)/g, '<a href="#" data-url="$2">$1</a>');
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
  return out.join("");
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
    const id = line.dataset.id, ids = (line.dataset.ids || id).split(",");
    if (e.target.closest("[data-edit]")) startEdit(id);
    else if (e.target.closest("[data-del]")) ids.forEach(id => post("delete", { id }));
    else if (e.target.closest("[data-save]")) saveEdit($("#editBox").value);
    else if (e.target.closest("[data-cancel]")) { ui.editing = null; renderMeeting(); }
    else if (e.target.closest("[data-who]")) speakerMenu(e.target.closest("[data-who]"), ids);
  });
  // keyboard: Tab reaches the transcript, ↑↓ (or j/k) move between lines, ↩ edits, S changes who said it,
  // ⌫ deletes, Home/End jump. One line at a time is in the Tab order.
  const lines = [...body.querySelectorAll(".line[data-id]")];
  const cur = lines.find(l => l.dataset.id === ui.lineFocus) || lines[0];
  lines.forEach(l => { l.tabIndex = l === cur ? 0 : -1; l.setAttribute("aria-label", lineLabel(l)); });
  body.addEventListener("focusin", e => { const l = e.target.closest(".line[data-id]"); if (l) { ui.lineFocus = l.dataset.id; lines.forEach(x => x.tabIndex = x === l ? 0 : -1); } });
  body.addEventListener("keydown", e => {
    const l = e.target.closest(".line[data-id]"); if (!l || e.target !== l || e.metaKey || e.ctrlKey || e.altKey) return;
    const i = lines.indexOf(l), go = j => { const t = lines[Math.max(0, Math.min(lines.length - 1, j))]; if (t) { t.focus(); t.scrollIntoView({ block: "nearest" }); } };
    const ids = (l.dataset.ids || l.dataset.id).split(",");
    if (e.key === "ArrowDown" || e.key === "j") { e.preventDefault(); go(i + 1); }
    else if (e.key === "ArrowUp" || e.key === "k") { e.preventDefault(); go(i - 1); }
    else if (e.key === "Home") { e.preventDefault(); go(0); }
    else if (e.key === "End") { e.preventDefault(); go(lines.length - 1); }
    else if (e.key === "Enter" && l.querySelector("[data-edit]")) { e.preventDefault(); startEdit(l.dataset.id); }
    else if ((e.key === "s" || e.key === "S") && l.querySelector("[data-who]")) { e.preventDefault(); speakerMenu(l.querySelector("[data-who]"), ids); }
    else if (e.key === "Backspace" || e.key === "Delete") { e.preventDefault(); go(i + 1 < lines.length ? i + 1 : i - 1); ids.forEach(id => post("delete", { id })); }
  });
  if (ui.restoreLineFocus) { ui.restoreLineFocus = false; cur?.focus({ preventScroll: true }); }
  const box = $("#editBox");
  if (box) {
    box.focus(); box.setSelectionRange(box.value.length, box.value.length);
    box.addEventListener("keydown", e => {
      if (e.key === "Enter" && e.metaKey) saveEdit(box.value);
      if (e.key === "Escape") { ui.editing = null; renderMeeting(); }
    });
  }
}
// The one short change in an edit ("Ford" → "forward"), or null for a bigger rewrite.
function wordFix(before, after) {
  const a = before.trim().split(/\s+/), b = after.trim().split(/\s+/);
  let i = 0; while (i < a.length && i < b.length && a[i] === b[i]) i++;
  let j = 0; while (j < a.length - i && j < b.length - i && a[a.length - 1 - j] === b[b.length - 1 - j]) j++;
  const strip = w => w.join(" ").replace(/^[\s"“'(]+|[\s"”'),.!?;:]+$/g, "");
  const from = strip(a.slice(i, a.length - j)), to = strip(b.slice(i, b.length - j));
  if (!from || !to || from.toLowerCase() === to.toLowerCase()) return null;
  if (from.split(" ").length > 4 || to.split(" ").length > 4) return null;
  if ((ui.state.settings.learned || []).some(f => f.from.toLowerCase() === from.toLowerCase() && f.to === to)) return null;
  return { from, to };
}
// A small bar at the bottom: remember this fix for future clean-ups?
function offerLearn(fix) {
  let bar = $("#learnBar");
  if (!bar) { bar = document.createElement("div"); bar.id = "learnBar"; bar.className = "learnbar"; bar.setAttribute("role", "status"); document.body.appendChild(bar); }
  const on = ui.state.settings.aiEnabled;
  bar.innerHTML = `<span>Remember “${esc(fix.from)}” → “${esc(fix.to)}” for future clean-ups?${on ? "" : " <small>(used once AI clean-up is on)</small>"}</span>
    <button class="btn primary small" data-learn-yes>Remember</button><button class="btn ghost small" data-learn-no>No thanks</button>`;
  bar.hidden = false;
  clearTimeout(bar._t); bar._t = setTimeout(() => { bar.hidden = true; }, 15000);
  bar.onclick = e => {
    if (e.target.closest("[data-learn-yes]")) { post("learn", fix); bar.innerHTML = "<span>Remembered. See Settings → AI clean-up.</span>"; clearTimeout(bar._t); bar._t = setTimeout(() => { bar.hidden = true; }, 3000); }
    if (e.target.closest("[data-learn-no]")) bar.hidden = true;
  };
}
function startEdit(id) { ui.editing = id; renderMeeting(); }
/// A paragraph made of several saved lines: the edited text goes on the first, the rest are removed.
function saveEdit(text) {
  const line = document.querySelector(`.line[data-id="${CSS.escape(ui.editing)}"]`);
  const ids = (line?.dataset.ids || ui.editing).split(",");
  const before = ids.map(id => ui.meeting.entries.find(e => e.id === id)?.text || "").join(" ");
  const fix = wordFix(before, text);
  if (fix) offerLearn(fix);
  post("edit", { id: ids[0], text });
  ids.slice(1).forEach(id => post("delete", { id }));
  ui.editing = null;
}
document.addEventListener("keydown", e => {
  // ⌘Z outside a text box undoes the last transcript fix (preventDefault keeps the Edit menu out of it)
  if (e.key === "z" && e.metaKey && !e.shiftKey && !e.target.closest("textarea, input, [contenteditable]") && ui.page === "meeting") { e.preventDefault(); post("undo"); }
});

function speakerMenu(btn, ids) {
  const id = ids[0];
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
    if (one) { ids.forEach(id => post("speaker", { id, who: one.dataset.p })); hidePop(); }
    if (all) { post("renameFrom", { id, who: all.dataset.all }); hidePop(); }
  };
  $("#otherName").addEventListener("keydown", e => { if (e.key === "Enter" && e.target.value.trim()) { ids.forEach(id => post("speaker", { id, who: e.target.value.trim() })); hidePop(); } });
  // keyboard: focus moves into the menu, ↑↓ move, esc closes and goes back to the name
  pop.setAttribute("role", "menu"); pop.setAttribute("aria-label", "Who said this?");
  popOpener = btn;
  pop.onkeydown = e => {
    const items = [...pop.querySelectorAll("button, input")], i = items.indexOf(document.activeElement);
    if (e.key === "Escape") { e.preventDefault(); hidePop(); }
    else if (e.key === "ArrowDown" && e.target.tagName !== "INPUT" || e.key === "ArrowDown" && i >= 0) { e.preventDefault(); items[Math.min(items.length - 1, i + 1)]?.focus(); }
    else if (e.key === "ArrowUp") { e.preventDefault(); items[Math.max(0, i - 1)]?.focus(); }
  };
  (pop.querySelector("button") || $("#otherName")).focus();
}
let popOpener = null;
function hidePop() {
  const pop = $("#pop"); if (pop.hidden) return;
  pop.hidden = true;
  if (popOpener && pop.contains(document.activeElement) || document.activeElement === document.body) {
    const id = popOpener?.closest(".line")?.dataset.id;
    (id && document.querySelector(`.line[data-id="${CSS.escape(id)}"] [data-who]`) || popOpener)?.focus();
  }
  popOpener = null;
}

// ---------- settings ----------
// a label, so clicking anywhere on the switch toggles its checkbox
const sw = (id, on) => `<label class="switch"><input type="checkbox" id="${id}" ${on ? "checked" : ""}><span></span></label>`;

// Settings: categories on the left, a search box above them. All sections are in the page; the search shows
// matching rows from every section, otherwise only the chosen section shows.
const SET_CATS = [
  ["general", "⚙️", "General"],
  ["meetings", "🔔", "Meetings & alerts"],
  ["telling", "💬", "Telling people"],
  ["look", "🎨", "Appearance"],
  ["storage", "🗂️", "Storage & Drive"],
  ["ai", "✨", "AI clean-up"],
  ["assistants", "🌼", "AI assistants"],
  ["access", "♿️", "Accessibility"],
];
const ALL_PARTY = "California, Florida, Illinois, Maryland, Massachusetts, Montana, New Hampshire, Pennsylvania and Washington";

function settingsHTML() {
  const s = ui.state.settings, a = s.alert, p = ui.state.permissions;
  ui.setCat = ui.setCat || "general";
  const radio = (name, cur, k, t, d) => `<label class="radio ${cur === k ? "on" : ""}"><input type="radio" name="${name}" value="${k}" ${cur === k ? "checked" : ""}><span><b>${t}</b><small>${d}</small></span></label>`;
  const perm = (k, n) => `<div class="perm"><span class="${p[k] ? "ok" : "bad"}">${p[k] ? "✔︎" : "✘"}</span><span style="flex:1">${n}</span>${p[k] ? "" : `<button class="btn small" data-perm="${k}">Allow…</button>`}</div>`;
  const sec = (cat, body) => { const c = SET_CATS.find(x => x[0] === cat); return `<section data-cat="${cat}" id="sec-${cat}" role="tabpanel" aria-labelledby="tab-${cat}"><h1>${c[2]}</h1>${body}</section>`; };
  const nm = s.noticeMode;
  return `<div class="wrap settings"><div class="setgrid">
  <nav class="setnav">
    <input id="setq" type="search" placeholder="Search settings" autocomplete="off">
    <div role="tablist" aria-orientation="vertical" aria-label="Settings categories" class="setcats">${SET_CATS.map(([k, i, n]) => `<button role="tab" id="tab-${k}" aria-controls="sec-${k}" data-cat-pick="${k}" class="${ui.setCat === k ? "on" : ""}" aria-selected="${ui.setCat === k}" tabindex="${ui.setCat === k ? 0 : -1}"><span aria-hidden="true">${i}</span>${n}</button>`).join("")}</div>
    <p class="setkeys">↑↓ categories · ↩ or → into the settings · ⌘F search</p>
  </nav>
  <div class="setbody">

  ${sec("general", `
  <div class="card"><h2>Permissions</h2><p class="hint">macOS asks once for each. Switch on <b>Muriflora</b> in System Settings when it opens.</p>
    ${perm("accessibility", "Accessibility: read names and chat from Zoom")}${perm("screen", "Screen & System Audio Recording: hear Zoom")}${perm("microphone", "Microphone: hear you")}</div>
  <div class="card"><h2>Startup and updates</h2>
    <div class="field"><label>Open Muriflora when I log in (and restart it if it crashes)</label>${sw("atLogin", s.atLogin)}</div>
    <div class="field"><label>Keep Muriflora up to date automatically<br><span class="pron">Off: you're told about new versions and choose when to install (Muriflora → About).</span></label>${sw("autoUpdate", ui.state.app.autoUpdate)}</div>
    <div class="field"><label>Get early releases<br><span class="pron">New features as soon as they're ready, before everyone else. They're less tested, so something is more likely to break. Switch this off any time to go back to the regular release.</span></label>${sw("earlyReleases", ui.state.app.channel === "early")}</div>
  </div>`)}

  ${sec("meetings", `
  <div class="card"><h2>When a Zoom meeting starts</h2><p class="hint">Muriflora notices Zoom meetings by itself, and stops and writes the transcript when the meeting window closes.</p>
    <div class="radios">
      ${radio("mode", s.startMode, "ask", "Flash and beep until I start recording", "The menu-bar icon flashes, then beeps. Click it to start, or choose “Not this meeting”.")}
      ${radio("mode", s.startMode, "auto", "Start recording automatically", "Every Zoom meeting is recorded from the moment it starts.")}
      ${radio("mode", s.startMode, "off", "Do nothing", "Start recordings yourself.")}
    </div>
    <div class="field" style="margin-top:8px"><label>Open Zoom's chat panel when recording starts (needed to capture chat and post the note)</label>${sw("openChatPanel", s.openChatPanel)}</div>
    <div class="field"><label>Leave my mic out while I'm muted in Zoom<br><span class="pron">What you say while muted stays out of the transcript. Other meeting apps (Teams, Google Meet) always keep your mic.</span></label>${sw("micOffWhenZoomMuted", s.micOffWhenZoomMuted ?? true)}</div>
    <div class="field"><label>Stop recording after this many minutes with no sound (0 = never)<br><span class="pron">For a recording left running after the meeting. Paused time counts as no sound.</span></label><input type="number" id="silenceStopMinutes" min="0" max="600" value="${s.silenceStopMinutes ?? 30}"></div>
  </div>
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
  </div>`)}

  ${sec("telling", `
  <div class="card"><h2>Let people know they're being transcribed</h2><p class="hint">Some places require everyone in a conversation to agree to it being recorded or transcribed. A short note in Zoom's chat tells everyone, and the chat keeps it for people who join later.</p>
    <div class="radios">
      ${radio("notice", nm, "ifMissing", "Post a note in Zoom's chat, unless it's already there", "Looks back through recent chat for an earlier note, from you or anyone else using Muriflora, so a meeting gets it once.")}
      ${radio("notice", nm, "always", "Always post a note in Zoom's chat", "Every time you start transcribing.")}
      ${radio("notice", nm, "ask", "Remind me, and let me choose", "When transcribing starts, Muriflora asks: post the note, or you'll tell people yourself. No reminder if the note is already in the chat.")}
      ${radio("notice", nm, "off", "Don't post anything or remind me", "Muriflora won't mention it. You can still post the note from the menu-bar icon.")}
    </div>
    <div class="banner warn offwarn" ${nm === "off" ? "" : "hidden"} style="margin:12px 0 0"><div class="grow"><b>Only turn this off if no one needs to be told.</b> In the US, ${ALL_PARTY} require everyone's agreement, and Connecticut, Michigan, Nevada and Oregon do for some conversations; so do many other countries. What matters is where each person in the meeting is, not just where you are. This isn't legal advice: ask your company if you're unsure.</div></div>
  </div>
  <div class="card"><h2>The note</h2>
    <div class="field"><label>Look back through this many chat messages for an earlier note</label><input type="number" id="noticeLookback" min="1" max="1000" value="${s.noticeLookback}"></div>
    <div class="field"><label>Note</label><input type="text" id="noticeText" value="${esc(s.noticeText)}" placeholder="${esc(s.noticeDefault)}" style="min-width:340px"></div>
    <p class="hint" style="margin:6px 0 0">Posted as “<span id="noticePreview">${esc(s.noticeText || s.noticeDefault)}</span>”, with the word Muriflora linked to <a href="#" data-url="${esc(s.noticeLink)}">a short page about it</a>. Any chat message that mentions Muriflora counts as an earlier note.</p>
  </div>`)}

  ${sec("look", `
  <div class="card"><h2>Light or dark</h2><p class="hint">Follows your Mac unless you pick one here. Every color scheme has both.</p>
    <div class="seg" id="appearance">${[["system", "Match System"], ["light", "Light"], ["dark", "Dark"]].map(([k, n]) => `<button data-appearance="${k}" class="${s.appearance === k ? "on" : ""}">${n}</button>`).join("")}</div></div>
  <div class="card"><h2>Color scheme</h2>
    <div class="themes">${s.themes.map(t => `<button class="theme ${s.theme === t.id ? "on" : ""}" data-theme-pick="${t.id}"><div class="sw" data-theme="${t.id}"></div><div class="nm">${esc(t.name)}</div></button>`).join("")}</div></div>`)}

  ${sec("storage", `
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
  </div>`)}

  ${sec("ai", `
  <div class="card"><h2>Clean up transcripts with AI</h2><p class="hint">When a meeting ends, an AI assistant you already use fixes words speech-to-text misheard (“Ford” for “forward”), then writes short notes: what it was about, decisions, action items and open questions. Assistants that read your meetings get the notes too. Off by default.</p>
    <div class="field"><label>Clean up transcripts and write notes with AI</label>${sw("aiEnabled", s.aiEnabled)}</div>
    <div class="banner warn aiwarn" ${s.aiEnabled ? "hidden" : ""} style="margin:12px 0 0"><div class="grow"><b>Off: transcript quality may suffer.</b> Misheard words stay as they were heard, and meetings get no notes. Recording, names, chat and search all still work, and AI assistants get a short excerpt of each transcript instead of notes.</div></div>
  </div>
  <div class="card"><h2>What turning it on means</h2>
    <p class="hint"><b>It uses your tokens.</b> Each meeting is two requests to the assistant, counted against your plan's usage: about 1,200–1,500 tokens per minute of meeting (a 40-minute standup used 45,000–55,000). Each meeting shows what it used and when.</p>
    <p class="hint"><b>The AI gets the whole transcript.</b> Everything everyone said, their names and the meeting chat go to the assistant's company under your account's terms, along with your words to know. Check that's allowed where you work and for the people in your meetings.</p>
    <details><summary>How it works</summary><ul class="hint" style="margin:8px 0 0 18px;padding:0">
      <li>Muriflora runs the assistant's own command-line tool on this Mac (<code>claude</code>, <code>codex</code> or <code>gemini</code>), signed in with your own account. It never sees a password or key.</li>
      <li>The transcript goes to the tool through a pipe, not its command line, from an empty folder, so no project's instructions get mixed in.</li>
      <li>Claude gets no tools at all: text in, text out. Codex and Gemini are run read-only, so they can't change anything; they're coding tools and could still read files on this Mac.</li>
      <li>Fixes are kept apart from what was heard: fixed words are underlined in the transcript (hover to see what was heard), and your own edits always win.</li>
      <li>You can still rewrite a meeting's notes by hand from its page.</li></ul></details>
  </div>
  <div class="card"><h2>Which assistant</h2><p class="hint">Only assistants installed on this Mac are offered.</p>
    <div class="radios" id="aiProviders"></div>
  </div>
  <div class="card"><h2>Words to know</h2><p class="hint">Product names, customers, people and jargon your meetings use, one per line, with what each means if it helps: the clean-up uses them to spot misheard words and spell them right.</p>
    <textarea id="vocabulary" rows="7" spellcheck="false" placeholder="Lead Docket — our intake CRM, often heard as “lead pocket”&#10;LOIS — Filevine's AI assistant (say “Lois”)&#10;Call Capture — the service that saves call recordings">${esc(s.vocabulary)}</textarea>
    <h3 style="margin:14px 0 4px;font-size:14px">Remembered corrections</h3>
    <p class="hint">When you fix a word in a transcript, Muriflora offers to remember it for future clean-ups.</p>
    <div class="nicks" id="learnedList"></div>
  </div>`)}

  ${sec("assistants", `
  <div class="card"><h2>Meetings for AI assistants</h2><p class="hint">Muriflora includes a read-only MCP server, so Claude or any other assistant that uses MCP can list, search and read your meetings and notes. It only reads your Muriflora folder: it can't record, change or send anything.</p>
    <div class="field"><label>Let AI assistants read my meetings<br><span class="pron">Switched off, assistants get no meetings from their next question on. Nothing to uninstall.</span></label>${sw("assistantAccess", s.assistantAccess)}</div>
  </div>
  <div class="card"><h2>Names</h2><p class="hint">What you can call Muriflora when you ask an assistant, as in “check my Flora notes” or “what did Muri hear in standup?”. Muriflora always works too.</p>
    <div class="nicks" id="nicks"></div>
    <div class="row" style="gap:8px;margin-top:10px"><input id="nickAdd" type="text" placeholder="Add a nickname" maxlength="40" style="flex:1"><button class="btn small" id="nickAddBtn">Add</button></div>
    <p class="hint" style="margin-top:8px">Assistants learn new names when you start a new chat or session.</p>
  </div>
  <div class="card" id="claudeCard"><h2>Connect to Claude</h2>
    <div id="claudeRows"></div>
    <details><summary>Set it up by hand instead</summary>
      <p class="hint" style="margin-top:8px">Claude Code, in Terminal: <button class="btn small" data-copy="${esc(ui.state.app.mcpAdd)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpAdd)}</code>
      <p class="hint" style="margin-top:8px">Claude Desktop: Settings → Developer → Edit Config, under <code>mcpServers</code>: <button class="btn small" data-copy="${esc(ui.state.app.mcpDesktop)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpDesktop)}</code>
    </details>
    <p class="hint" style="margin-top:10px">Then ask Claude things like “what did we decide in yesterday's planning meeting?” or “find where Ana talked about the budget”.</p>
  </div>
  <div class="card" id="chatgptCard"><h2>Connect to ChatGPT</h2>
    <p class="hint">ChatGPT's Mac app runs Muriflora through Codex, which shares its settings with the Codex command line, so this connects both. Use it in a <b>Codex</b> conversation: ChatGPT's ordinary chats don't show local tools reliably yet. ChatGPT on the web or a phone can't reach it, because your meetings stay on this Mac.</p>
    <div id="chatgptRows"></div>
    <details><summary>Set it up by hand instead</summary>
      <p class="hint" style="margin-top:8px">In ChatGPT: Settings (⌘,) → MCP servers → Add server. Name <code>muriflora</code>, type <b>STDIO</b>, command and argument: <button class="btn small" data-copy="${esc(ui.state.app.mcpCommand)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpCommand)}</code>
      <p class="hint" style="margin-top:8px">Or in Terminal, with the Codex command line: <button class="btn small" data-copy="${esc(ui.state.claude.codexAdd)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.claude.codexAdd)}</code>
      <p class="hint" style="margin-top:8px">Or add this to <code>${esc(ui.state.claude.codexConfig)}</code>: <button class="btn small" data-copy="${esc(ui.state.claude.chatgptToml)}">Copy</button></p>
      <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.claude.chatgptToml)}</code>
      <p class="hint" style="margin-top:8px">Then save and restart ChatGPT, and start a new Codex conversation. If Settings has no “MCP servers”, update ChatGPT and switch it to Codex.</p>
    </details>
  </div>
  <div class="card" id="otherMcpCard"><h2>Other assistants (MCP)</h2>
    <p class="hint">Any app that can start a local MCP server can read your meetings. Look in its settings for MCP servers, tools or connectors, and add a local (stdio) server:</p>
    <div class="kv"><span>Name</span><code>muriflora</code><span>Type</span><code>stdio (local command)</code><span>Command</span><code>${esc(ui.state.app.cliPath || "")}</code><span>Arguments</span><code>mcp</code></div>
    <p class="hint" style="margin-top:8px">Many apps take it as JSON, under <code>mcpServers</code>: <button class="btn small" data-copy="${esc(ui.state.app.mcpDesktop)}">Copy</button></p>
    <code style="display:block;white-space:pre-wrap;padding:8px 10px">${esc(ui.state.app.mcpDesktop)}</code>
    <p class="hint" style="margin-top:8px">There's no web address to connect to, on purpose: Muriflora only answers the app that started it on this Mac, never a connection from the network, so assistants that only run in the cloud can't use it. Restart the app after adding it; if its tools don't show, check the app's MCP log for the command above.</p>
  </div>`)}

  ${sec("access", `
  <div class="card"><h2>Text size</h2><p class="hint">Makes everything in this window bigger or smaller. Also ⌘+ and ⌘− (View menu).</p>
    <div class="field"><label for="x-textSize">Size <span id="textSizeVal">${Math.round((A().textSize || 1) * 100)}%</span></label>
      <button class="btn small" data-text-step="-0.1" aria-label="Smaller text">A−</button>
      <input type="range" id="x-textSize" min="0.8" max="2" step="0.05" value="${A().textSize || 1}" aria-valuetext="${Math.round((A().textSize || 1) * 100)} percent">
      <button class="btn small" data-text-step="0.1" aria-label="Bigger text">A+</button>
      <button class="btn ghost small" data-text-step="0">Reset</button></div>
  </div>
  <div class="card"><h2>Seeing</h2>
    <div class="field"><label>More contrast<br><span class="pron">Darker text and borders. Also follows Increase Contrast in macOS.</span></label>${sw("x-contrast", A().contrast === "more")}</div>
    <div class="field"><label>Easier reading<br><span class="pron">More space between letters, words and lines, and no italics. Can help with dyslexia and low vision.</span></label>${sw("x-spacing", A().spacing)}</div>
    <div class="field"><label for="x-font">Font</label><select id="x-font">${[["default", "Standard"], ["verdana", "Verdana (wide, clear letters)"], ["mono", "Fixed-width"]].map(([k, n]) => `<option value="${k}" ${A().font === k ? "selected" : ""}>${n}</option>`).join("")}</select></div>
    <div class="field"><label>Larger buttons and rows<br><span class="pron">Bigger targets to click, for tremors or a trackpad that's hard to aim.</span></label>${sw("x-bigTargets", A().bigTargets)}</div>
  </div>
  <div class="card"><h2>Hearing</h2>
    <div class="field"><label>Large live captions<br><span class="pron">While a meeting is being transcribed, the words being said right now show big and bold at the bottom, so you can follow along.</span></label>${sw("x-captions", A().captions)}</div>
  </div>
  <div class="card"><h2>Movement</h2>
    <div class="field"><label>Reduce motion<br><span class="pron">No pulsing, blinking or smooth scrolling. Also follows Reduce Motion in macOS.</span></label>${sw("x-motion", A().motion === "reduce")}</div>
    <div class="field"><label>Always show edit and delete buttons on transcript lines<br><span class="pron">Instead of only when the pointer is over a line.</span></label>${sw("x-showTools", A().showTools)}</div>
  </div>
  <div class="card"><h2>VoiceOver</h2><p class="hint">Turn VoiceOver on or off with ⌘F5.</p>
    <div class="field"><label>Say when recording starts, pauses, resumes and stops</label>${sw("x-announceStatus", A().announceStatus)}</div>
    <div class="field"><label>Read new transcript lines aloud as they're written<br><span class="pron">Only for the meeting that's open. Best with headphones, so Zoom doesn't hear it.</span></label>${sw("x-announceLines", A().announceLines)}</div>
  </div>
  <div class="card"><h2>Using the keyboard</h2><p class="hint">Everything in Muriflora works without a mouse.</p>
    <ul class="keys">
      <li><kbd>⌘P</kbd> find any command by typing · <kbd>⌘/</kbd> all shortcuts</li>
      <li><kbd>Tab</kbd> moves between areas; in a transcript <kbd>↑</kbd><kbd>↓</kbd> move between lines, <kbd>↩</kbd> edits, <kbd>S</kbd> changes who said it, <kbd>⌫</kbd> deletes</li>
      <li>In Settings: <kbd>↑</kbd><kbd>↓</kbd> pick a category, <kbd>→</kbd> or <kbd>↩</kbd> go into it, <kbd>Esc</kbd> back to the categories, <kbd>⌘F</kbd> search</li>
      <li>Turn on <b>Keyboard navigation</b> in System Settings → Keyboard so Tab reaches every button.</li>
    </ul>
  </div>`)}
  <p class="hint nohits" hidden>No settings match.</p>
  </div></div></div>`;
}

/// Shows the chosen section, or, while searching, every row that matches.
function filterSettings() {
  const q = ($("#setq")?.value || "").trim().toLowerCase(), words = q.split(/\s+/).filter(Boolean);
  const hit = el => { const t = el.textContent.toLowerCase(); return words.every(w => t.includes(w)); };
  let any = false;
  document.querySelectorAll(".setnav [data-cat-pick]").forEach(b => {
    const on = b.dataset.catPick === ui.setCat;
    b.classList.toggle("on", !q && on); b.setAttribute("aria-selected", on); b.tabIndex = on ? 0 : -1;
  });
  document.querySelectorAll(".setbody section").forEach(sec => {
    if (!q) {
      sec.hidden = sec.dataset.cat !== ui.setCat;
      sec.querySelectorAll("[data-fhide]").forEach(el => { el.hidden = false; delete el.dataset.fhide; });
      return;
    }
    let secHit = false;
    sec.querySelectorAll(".card").forEach(card => {
      const whole = hit(card.querySelector("h2") || card);
      let cardHit = whole;
      const parts = [...card.children].flatMap(c => c.classList.contains("radios") ? [...c.children] : [c]);
      for (const c of parts) {
        if (c.tagName === "H2" || c.classList.contains("offwarn")) continue;
        const show = whole || hit(c);
        if (show) cardHit = true;
        if (show) { if (c.dataset.fhide) { c.hidden = false; delete c.dataset.fhide; } }
        else if (!c.hidden) { c.hidden = true; c.dataset.fhide = "1"; }
      }
      if (cardHit) { if (card.dataset.fhide) { card.hidden = false; delete card.dataset.fhide; } }
      else if (!card.hidden) { card.hidden = true; card.dataset.fhide = "1"; }
      secHit = secHit || cardHit;
    });
    sec.hidden = !secHit; any = any || secHit;
  });
  const nh = $(".setbody .nohits"); if (nh) nh.hidden = !q || any;
}

function syncSettings() {
  const s = ui.state.settings, page = $("#page");
  if (page.dataset.wired) {
    const st = $("#driveState"); if (st) st.innerHTML = (s.driveConnected ? '<span class="ok">✔︎ Connected</span>' : "Not connected") + (ui.state.driveStatus ? " · " + esc(ui.state.driveStatus) : "");
    renderSnooze(); renderClaude(); renderNicks(); renderAI();
    const ts = $("#x-textSize"); if (ts && document.activeElement !== ts) { ts.value = A().textSize || 1; showTextSize(Number(ts.value)); }
    return;
  }
  page.dataset.wired = "1";
  const send = values => post("settings", { values });
  page.addEventListener("change", e => {
    const t = e.target, id = t.id;
    if (t.name === "aiprov") { send({ aiProvider: t.value }); return; }
    if (id === "aiEnabled") $(".aiwarn").hidden = t.checked;
    if (id === "vocabulary") { send({ vocabulary: t.value }); return; }
    if (t.name === "mode" || t.name === "notice") {
      send(t.name === "mode" ? { startMode: t.value } : { noticeMode: t.value });
      document.querySelectorAll(`input[name=${t.name}]`).forEach(i => i.closest(".radio").classList.toggle("on", i === t));
      if (t.name === "notice") $(".offwarn").hidden = t.value !== "off";
      return;
    }
    if (id.startsWith("x-")) {
      const k = id.slice(2);
      const v = k === "contrast" ? (t.checked ? "more" : "system") : k === "motion" ? (t.checked ? "reduce" : "system")
        : t.type === "checkbox" ? t.checked : t.type === "range" ? Number(t.value) : t.value;
      setA11y({ [k]: v }); return;
    }
    if (id.startsWith("a-")) {
      const k = id.slice(2), v = t.type === "checkbox" ? t.checked : t.type === "range" || t.type === "number" ? Number(t.value) : t.value;
      send({ alert: { [k]: v } }); return;
    }
    if (["openChatPanel", "micOffWhenZoomMuted", "atLogin", "archiveDeletesDrive", "driveEnabled", "autoUpdate", "assistantAccess", "earlyReleases", "aiEnabled"].includes(id)) send({ [id]: t.checked });
    if (["audioDays", "transcriptDays", "soundDelay", "noticeLookback", "silenceStopMinutes"].includes(id)) send({ [id]: Number(t.value) });
    if (id === "noticeText") send({ noticeText: t.value });
    if (["driveFolder", "googleClientID"].includes(id)) send({ [id]: t.value });
  });
  page.addEventListener("input", e => { if (e.target.id === "x-textSize") showTextSize(Number(e.target.value)); });
  page.addEventListener("click", e => { const b = e.target.closest("[data-text-step]"); if (b) post("textStep", { by: Number(b.dataset.textStep) }); });
  page.addEventListener("keydown", e => {
    if (e.target.id === "nickAdd" && e.key === "Enter") { e.preventDefault(); addNick(); return; }
    const tab = e.target.closest?.("[data-cat-pick]");
    if (tab) {
      const tabs = [...document.querySelectorAll(".setnav [data-cat-pick]")], i = tabs.indexOf(tab);
      const pick = j => { const t = tabs[(j + tabs.length) % tabs.length]; ui.setCat = t.dataset.catPick; $("#setq").value = ""; filterSettings(); t.focus(); };
      if (e.key === "ArrowDown") { e.preventDefault(); pick(i + 1); }
      else if (e.key === "ArrowUp") { e.preventDefault(); pick(i - 1); }
      else if (e.key === "Home") { e.preventDefault(); pick(0); }
      else if (e.key === "End") { e.preventDefault(); pick(tabs.length - 1); }
      else if (e.key === "ArrowRight" || e.key === "Enter") { e.preventDefault(); firstControl(document.querySelector(`.setbody section[data-cat="${ui.setCat}"]`))?.focus(); }
      return;
    }
    if (e.target.id === "setq" && (e.key === "ArrowDown" || e.key === "Enter")) {
      e.preventDefault();
      if ($("#setq").value.trim()) firstControl(document.querySelector(".setbody"))?.focus();
      else document.querySelector(`.setnav [data-cat-pick="${ui.setCat}"]`)?.focus();
      return;
    }
    // from inside a section, ← (outside text boxes) or esc goes back to the categories
    if ((e.key === "Escape" || (e.key === "ArrowLeft" && !e.target.closest("input[type=text], input[type=number], input[type=search], input[type=password], textarea, select, input[type=range]")))
        && e.target.closest(".setbody") && !e.target.closest(".radios")) {
      e.preventDefault(); document.querySelector(`.setnav [data-cat-pick="${ui.setCat}"]`)?.focus();
    }
  });
  page.addEventListener("input", e => {
    if (e.target.id === "setq") filterSettings();
    if (e.target.id === "noticeText") $("#noticePreview").textContent = e.target.value.trim() || s.noticeDefault;
  });
  page.addEventListener("click", e => {
    const cat = e.target.closest("[data-cat-pick]");
    if (cat) { ui.setCat = cat.dataset.catPick; $("#setq").value = ""; filterSettings(); $("#page").scrollTop = 0; }
    const th = e.target.closest("[data-theme-pick]");
    if (th) { document.documentElement.dataset.theme = th.dataset.themePick; send({ theme: th.dataset.themePick }); document.querySelectorAll(".theme").forEach(x => x.classList.toggle("on", x === th)); renderList(); }
    const ap = e.target.closest("[data-appearance]");
    if (ap) { send({ appearance: ap.dataset.appearance }); document.querySelectorAll("[data-appearance]").forEach(x => x.classList.toggle("on", x === ap)); }
    const pm = e.target.closest("[data-perm]"); if (pm) post("permission", { kind: pm.dataset.perm });
    if (e.target.id === "aiDetect") { post("aiDetect"); e.target.textContent = "Looking…"; }
    const fg = e.target.closest("[data-forget-from]"); if (fg) post("forget", { from: fg.dataset.forgetFrom, to: fg.dataset.forgetTo });
    if (e.target.id === "prevSound") post("previewSound");
    if (e.target.id === "prevVoice") post("previewVoice");
    if (e.target.id === "connect") post("connectDrive", { clientID: $("#googleClientID").value, secret: $("#secret").value });
    if (e.target.id === "disconnect") post("disconnectDrive");
    if (e.target.id === "uploadPending") post("uploadPending");
    const cp = e.target.closest("[data-copy]"); if (cp) { post("copy", { text: cp.dataset.copy }); cp.textContent = "Copied ✓"; }
    const cl = e.target.closest("[data-claude]"); if (cl) { cl.disabled = true; cl.textContent = "Setting up…"; post("claudeSetup", { which: cl.dataset.claude }); }
    if (e.target.closest("[data-claude-restart]")) post("claudeRestartDesktop");
    if (e.target.closest("[data-chatgpt-restart]")) post("chatgptRestart");
    const nx = e.target.closest("[data-nick-del]"); if (nx) setNicks(s.nicknames.filter(n => n !== nx.dataset.nickDel));
    if (e.target.id === "nickAddBtn") addNick();
    if (e.target.id === "nickDefaults") setNicks([...s.nicknames, ...s.defaultNicknames]);
    const sn = e.target.closest("[data-snooze]"); if (sn) post("snooze", { minutes: Number(sn.dataset.snooze) });
  });
  renderSnooze(); renderClaude(); renderNicks(); renderAI(); filterSettings();
}
function setNicks(list) { ui.state.settings.nicknames = list; renderNicks(); post("settings", { values: { nicknames: list } }); }
function addNick() {
  const box = $("#nickAdd"), n = box.value.trim().replace(/"/g, ""); if (!n) return;
  const have = ["muriflora", ...ui.state.settings.nicknames.map(x => x.toLowerCase())];
  if (!have.includes(n.toLowerCase())) setNicks([...ui.state.settings.nicknames, n]);
  box.value = ""; box.focus();
}
// Which assistants are installed (looked for when the app opens), and the remembered corrections.
function renderAI() {
  const s = ui.state.settings, box = $("#aiProviders");
  if (box && !box.contains(document.activeElement)) {
    const ps = s.aiProviders || [], looking = ps.some(p => p.found === null);
    const found = ps.filter(p => p.found), missing = ps.filter(p => p.found === false);
    const cur = found.some(p => p.id === s.aiProvider) ? s.aiProvider : found[0]?.id;
    box.innerHTML = looking ? `<p class="hint">Looking for assistants on this Mac…</p>`
      : (found.map(p => `<label class="radio ${cur === p.id ? "on" : ""}"><input type="radio" name="aiprov" value="${p.id}" ${cur === p.id ? "checked" : ""}><span><b>${esc(p.name)}</b><small>The transcript goes to ${esc(p.company)}. Signed in with your ${esc(p.name.split(" ")[0])} account.</small></span></label>`).join("")
        || `<p class="hint"><b>No AI assistant found on this Mac.</b> Install one of these and sign in once, then come back here:</p>`)
        + missing.map(p => `<p class="hint" style="margin:6px 0 0">✘ ${esc(p.name)}: ${esc(p.install)}</p>`).join("")
        + `<p style="margin-top:8px"><button class="btn ghost small" id="aiDetect">Look again</button></p>`;
    if (cur && cur !== s.aiProvider && !looking) post("settings", { values: { aiProvider: cur } });
  }
  const ll = $("#learnedList");
  if (ll) ll.innerHTML = (s.learned || []).map(f => `<span class="nick">“${esc(f.from)}” → ${esc(f.to)}<button class="icon" data-forget-from="${esc(f.from)}" data-forget-to="${esc(f.to)}" title="Forget this">×</button></span>`).join("")
    || `<span class="hint">None yet.</span>`;
}
function renderNicks() {
  const el = $("#nicks"), s = ui.state.settings; if (!el) return;
  const missing = s.defaultNicknames.filter(d => !s.nicknames.some(n => n.toLowerCase() === d.toLowerCase()));
  el.innerHTML = `<span class="nick fixed" title="Always understood">Muriflora</span>`
    + s.nicknames.map(n => `<span class="nick">${esc(n)}<button class="icon" data-nick-del="${esc(n)}" title="Remove ${esc(n)}">×</button></span>`).join("")
    + (missing.length ? ` <button class="btn ghost small" id="nickDefaults">Add back ${esc(missing.join(" and "))}</button>` : "");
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
  const g = $("#chatgptRows"); if (!g) return;
  const [t, b] = CLAUDE_TEXT[c.chatgpt] || ["", ""];
  g.innerHTML = `<div class="field"><label><b>ChatGPT and Codex</b> · ${c.chatgpt === "notInstalled" ? "ChatGPT isn't installed" : t}</label>${b ? `<button class="btn primary small" data-claude="chatgpt">${b}</button>` : ""}</div>`
    + (c.chatgptMessage ? `<p class="hint">${esc(c.chatgptMessage)}${c.chatgpt === "ready" && c.chatgptRunning && /restart/i.test(c.chatgptMessage) && !/Restarting/.test(c.chatgptMessage) ? ` <button class="btn small" data-chatgpt-restart>Restart ChatGPT now</button>` : ""}</p>` : "");
}
function renderSnooze() {
  const box = $("#snoozeBox"); if (!box) return;
  const until = ui.state.settings.snoozedUntil;
  box.innerHTML = until
    ? `Snoozed until ${esc(new Date(until).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }))} <button class="btn small" data-snooze="0">Resume</button>`
    : [[30, "30 min"], [60, "1 hour"], [180, "3 hours"]].map(([m, n]) => `<button class="btn ghost small" data-snooze="${m}">${n}</button>`).join(" ");
}

// ---------- feedback ----------
function feedbackHTML() {
  const kind = (k, t) => `<label class="radio ${k === "broken" ? "on" : ""}"><input type="radio" name="fbKind" value="${k}" ${k === "broken" ? "checked" : ""}><span><b>${t}</b></span></label>`;
  return `<div class="wrap settings feedback"><h1>Report a problem or idea</h1>
  <div class="card"><p class="hint">This opens Muriflora's feedback form in your browser, filled in with what you write here. You'll need to sign in to Google, and only the Muriflora maintainer sees what you send. Check it there, then click Submit.</p>
    <div class="radios">${kind("broken", "Something isn't working")}${kind("idea", "An idea or request")}${kind("other", "Something else")}</div>
    <p style="margin:14px 0 6px"><b>What happened, or what would you like?</b></p>
    <textarea id="fbText" rows="6" placeholder="What you did, what you expected, and what happened instead." style="width:100%;padding:10px;border-radius:12px;border:1px solid var(--line);background:var(--bg)"></textarea>
    <div class="field" style="margin-top:8px"><label>Include diagnostics<br><span class="pron">Versions, permissions, settings and the last recording's status messages. Never what anyone said or typed, meeting names, people or passwords.</span></label>${sw("fbDiag", true)}</div>
    <details id="fbDetails"><summary>Show exactly what's included</summary><pre id="fbDiagText" class="notes-pre" style="white-space:pre-wrap;font-size:12px">Loading…</pre></details>
    <p style="margin-top:14px"><button class="btn primary" id="fbSend">Open the form</button></p>
  </div></div>`;
}
function wireFeedback() {
  post("feedbackDiag");
  document.querySelectorAll("input[name=fbKind]").forEach(i => i.addEventListener("change", () =>
    document.querySelectorAll("input[name=fbKind]").forEach(j => j.closest(".radio").classList.toggle("on", j.checked))));
  $("#fbDiag").addEventListener("change", e => { $("#fbDetails").hidden = !e.target.checked; });
  $("#fbSend").addEventListener("click", () => {
    post("feedbackOpen", { kind: $("input[name=fbKind]:checked").value, text: $("#fbText").value.trim(), diag: $("#fbDiag").checked });
    $("#fbSend").textContent = "Opened in your browser ✓";
  });
}

// ---------- about ----------
function aboutHTML() {
  const a = ui.state?.app || {};
  const built = [a.build && "build " + esc(a.build), a.commit && "commit " + esc(a.commit)].filter(Boolean).join(" · ");
  const day = d => d ? new Date(d).toLocaleDateString(undefined, { dateStyle: "medium" }) : "";
  const news = a.whatsNew?.length ? a.whatsNew : a.update?.notes ? [{ version: a.update.version, notes: a.update.notes }] : [];
  const relNotes = rs => `<div class="relnotes notes">${rs.map(r => `<h3>${esc(r.version)}${r.early ? ' <span class="beta">early</span>' : ""}${r.date ? ` <span class="pron">${esc(day(r.date))}</span>` : ""}</h3>${mdHTML(r.notes || "No notes for this release.")}`).join("")}</div>`;
  const upd = a.update
    ? `<p><b>${esc(a.updateStatus || `Muriflora ${a.update.version} is available.`)}</b> You have ${esc(a.version)}.${news.length > 1 ? ` What's changed in the ${news.length} releases since yours:` : ""}</p>
       ${news.length ? relNotes(news) : ""}
       <p>${a.installing ? `<b>Installing ${esc(a.installing)}…</b> This takes a few minutes; Muriflora reopens by itself when it's done.`
          : a.relaunchWaiting ? `<b>The update is installed.</b> Muriflora reopens with it once this recording finishes.`
          : a.installWaiting ? `<b>${esc(a.installWaiting)} installs when this recording finishes.</b> Updating mid-meeting would stop the recorder. <a href="#" id="cancelInstall">Don't install it</a>`
          : a.canInstall ? `<button class="btn primary" id="installUpd">${a.updateVerb === "Switch to" ? "Switch to" : "Install"} ${esc(a.update.version)} now</button> <a href="#" data-url="${esc(a.update.url)}" style="margin-left:8px">What's new</a>`
          : `<button class="btn primary" data-url="${esc(a.update.url)}">Get version ${esc(a.update.version)} on GitHub</button>`}</p>`
    : `<p>${esc(a.updateStatus || "")}${a.lastChecked ? ` <span class="pron">Last checked ${esc(new Date(a.lastChecked).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" }))}.</span>` : ""}</p>`;
  return `<div class="wrap about">
  <div class="top">${LOGO()}<h1>Muriflora</h1><div class="ver">Version ${esc(a.version || "")} <span class="beta">${a.earlyBuild ? "early release" : "beta"}</span>${built ? " (" + built + ")" : ""}</div>
    <p class="tagline">Meeting transcripts with real names, made on your Mac.</p></div>

  <div class="card"><h2>This is a beta</h2>
    <p>Muriflora is new and still changing. Transcripts can miss or mishear words, put a line under the wrong name, or miss chat messages, and a Zoom update can break how it reads the meeting. Check the transcript before you quote someone or rely on a number or decision, and keep your own notes for anything important.</p>
    <p><button class="btn" data-route="feedback">Report a problem or idea</button></p></div>

  <div class="card"><h2>Updates</h2>${upd}
    <p><button class="btn" id="checkUpd" ${a.checking ? "disabled" : ""}>${a.checking ? "Checking…" : "Check for Updates"}</button>
    ${a.repo ? `<a href="#" data-url="https://github.com/${esc(a.repo)}" style="margin-left:10px">github.com/${esc(a.repo)}</a>` : ""}</p>
    ${!a.update && a.relaunchWaiting ? `<p><b>The update is installed.</b> Muriflora reopens with it once this recording finishes.</p>`
      : !a.update && a.installWaiting ? `<p><b>${esc(a.installWaiting)} installs when this recording finishes.</b> Updating mid-meeting would stop the recorder. <a href="#" id="cancelInstall">Don't install it</a></p>` : ""}
    ${a.installError ? `<p class="bad">${esc(a.installError)}</p>` : ""}
    <div class="field"><label>Keep Muriflora up to date automatically<br><span class="pron">Off: Muriflora tells you about new versions and you choose when to install. On: it installs them by itself when nothing is being recorded.</span></label>${sw("autoUpdateAbout", a.autoUpdate)}</div>
    <div class="field"><label>Get early releases<br><span class="pron">New features as soon as they're ready, before everyone else. They're less tested, so something is more likely to break. Switch this off any time to go back to the regular release.</span></label>${sw("earlyReleasesAbout", a.channel === "early")}</div>
    <p class="pron">${a.canInstall ? "Updates are built from the copy of the code this app was installed from." : "This copy wasn't installed from a git checkout, so updates are only announced."} Checking sends nothing about you or your meetings.</p></div>
  ${otherVersions(a, relNotes, day)}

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
/// Every recent release on your channel, so you can go back to one that worked if a new one breaks something.
function otherVersions(a, relNotes, day) {
  const rs = (a.releases || []).filter(r => r.version !== a.version);
  if (!rs.length || !a.canInstall) return "";
  const pick = rs.find(r => r.version === ui.pickRelease) || rs.find(r => !a.update || r.version !== a.update.version) || rs[0];
  return `<div class="card" id="versions"><h2>Install a different version</h2>
    <p class="hint">If a release breaks something for you, go back to one that worked. Your meetings and settings stay as they are.</p>
    <div class="field"><label>Version</label><select id="relPick">${rs.map(r => `<option value="${esc(r.version)}" ${r === pick ? "selected" : ""}>${esc(r.version)}${r.early ? " (early)" : ""}${r.date ? " · " + esc(day(r.date)) : ""}${r === rs[0] ? " · newest" : ""}</option>`).join("")}</select>
      <button class="btn small" id="installRel" ${a.installing || a.relaunchWaiting ? "disabled" : ""}>Install ${esc(pick.version)}</button></div>
    ${relNotes([pick])}
    <p class="pron">Muriflora closes and reopens on that version, which takes a few minutes. ${a.autoUpdate ? "Automatic updates won't put back a version you went back from; the next new release installs as usual." : ""}</p>
    ${a.skipThrough && a.autoUpdate ? `<p class="pron">Automatic updates are skipping ${esc(a.skipThrough)} and earlier.</p>` : ""}</div>`;
}

document.addEventListener("change", e => {
  if (e.target.id === "relPick") { ui.pickRelease = e.target.value; renderPage(true); }
  if (e.target.id === "autoUpdateAbout") post("settings", { values: { autoUpdate: e.target.checked } });
  if (e.target.id === "earlyReleasesAbout") post("settings", { values: { earlyReleases: e.target.checked } });
});
document.addEventListener("click", e => {
  if (e.target.id === "cancelInstall") { e.preventDefault(); post("cancelInstall"); }
  if (e.target.id === "installUpd") { e.target.disabled = true; e.target.textContent = "Installing…"; post("installUpdate"); }
  if (e.target.id === "installRel") { const v = document.querySelector("#relPick")?.value; if (v) { e.target.disabled = true; e.target.textContent = "Installing…"; post("installRelease", { version: v }); } }
  const u = e.target.closest("[data-url]"); if (u) { e.preventDefault(); post("openURL", { url: u.dataset.url }); }
  if (e.target.id === "checkUpd") post("checkUpdates");
});

post("ready");

// ---------- command palette (⌘P) ----------
// One box for everything: type to find a command or a meeting, ↑↓ to choose, ↩ to run, esc to close. Each command
// shows its own shortcut on the right, so next time you can skip the palette. ⌘/ opens it listing every shortcut.
const isLive = () => ui.state && (ui.state.phase === "recording" || ui.state.phase === "starting");
const inMeeting = () => ui.page === "meeting" && ui.meeting;
const setView = v => { if (!inMeeting()) return; ui.view = v; ui.editing = null; renderMeeting(true); };
function commands(all = false) {
  const s = ui.state || {}, st = s.settings || {};
  const cmds = [
    ["Recording", "Start recording", "⌘R", () => !isLive() && s.phase !== "finishing", () => post("start")],
    ["Recording", "Pause transcribing", "⌥⌘P", () => s.phase === "recording" && !s.paused, () => post("pause")],
    ["Recording", "Resume transcribing", "⌥⌘P", () => s.phase === "recording" && s.paused, () => post("resume")],
    ["Recording", "Stop and write transcript", "⌘.", isLive, () => post("stop")],
    ["Recording", "Open the live transcript", "⌘L", () => isLive() && s.session, () => go("meeting", s.session)],
    ["Recording", "Post the note in Zoom's chat", "", isLive, () => post("noticePost")],
    ["Meetings", "All meetings", "⌘0", null, () => go("home")],
    ["Meetings", "Search meetings", "⇧⌘F", null, () => { go("home"); const q = $("#q"); q.focus(); q.select(); }],
    ["Meetings", "Newer meeting", "⌘[", null, () => navMeeting("newer")],
    ["Meetings", "Older meeting", "⌘]", null, () => navMeeting("older")],
    ["Meetings", "Show today's meetings", "", null, () => pickRange("today")],
    ["Meetings", "Show this week's meetings", "", null, () => pickRange("week")],
    ["Meetings", "Show every meeting", "", null, () => pickRange("all")],
    ["This meeting", "Find in this meeting", "⌘F", inMeeting, () => { const f = $("#filter"); if (f) { f.focus(); f.select(); } }],
    ["This meeting", "Transcript", "⌘1", inMeeting, () => setView("transcript")],
    ["This meeting", "Transcript + chat", "⌘2", inMeeting, () => setView("withChat")],
    ["This meeting", "Chat", "⌘3", inMeeting, () => setView("chat")],
    ["This meeting", "Notes (summary)", "⌘4", inMeeting, () => setView("notes")],
    ["This meeting", "Copy the transcript", "", inMeeting, copyTranscript],
    ["This meeting", "Undo the last fix", "⌘Z", () => inMeeting() && ui.meeting.canUndo, () => post("undo")],
    ["This meeting", "Rewrite notes with Claude", "", () => inMeeting() && !ui.meeting.live, () => post("rewriteNotes")],
    ["This meeting", "Show in Finder", "", inMeeting, () => post("folder")],
    ["This meeting", "Open in Google Drive", "", () => inMeeting() && ui.meeting.drive, () => post("driveOpen", { url: ui.meeting.drive })],
    ["Muriflora", "Command palette", "⌘P", () => all, () => setTimeout(() => openPalette(), 0), "commands"],
    ["Muriflora", "Settings", "⌘,", null, () => go("settings"), "preferences options"],
    ["Muriflora", "Connect an AI assistant", "", null, () => { ui.setCat = "assistants"; go("settings"); }, "claude chatgpt codex mcp nickname"],
    ["Muriflora", "Accessibility options", "", null, () => { ui.setCat = "access"; go("settings"); }, "a11y voiceover contrast motion dyslexia captions bigger text font"],
    ["Text", "Bigger text", "⌘+", null, () => post("textStep", { by: 0.1 }), "zoom larger font size"],
    ["Text", "Smaller text", "⌘−", null, () => post("textStep", { by: -0.1 }), "zoom font size"],
    ["Text", "Actual text size", "", () => (A().textSize || 1) !== 1, () => post("textStep", { by: 0 }), "zoom reset font size"],
    ["Muriflora", "Keyboard shortcuts", "⌘/", null, () => setTimeout(() => openPalette("keys"), 0)],
    ["Muriflora", "Report a problem or idea", "", null, () => go("feedback")],
    ["Muriflora", "About Muriflora", "", null, () => go("about")],
    ["Muriflora", "Check for updates", "", null, () => { go("about"); post("checkUpdates"); }, "update version early release beta"],
    ...(st.themes || []).map(t => ["Color scheme", t.name, "", () => st.theme !== t.id, () => { document.documentElement.dataset.theme = t.id; post("settings", { values: { theme: t.id } }); }, "theme colors"]),
    ...[["system", "Match system"], ["light", "Light"], ["dark", "Dark"]].map(([k, n]) => ["Appearance", n, "", () => st.appearance !== k, () => post("settings", { values: { appearance: k } }), "theme mode dark light"]),
  ];
  return cmds.map(c => ({ c, on: !c[3] || !!c[3]() })).filter(x => x.on || all)
    .map(({ c: [group, title, keys, , run, words], on }) => ({ group, title, keys, run, off: !on, hay: `${title} ${group} ${words || ""}` }))
    // one row per shortcut in the cheat sheet (Pause and Resume share ⌥⌘P)
    .filter((x, i, a) => !all || !x.off || !a.some((y, j) => j !== i && y.keys === x.keys && !y.off));
}
function pickRange(r) { go("home"); const b = document.querySelector(`#ranges [data-range="${r}"]`); if (b) b.click(); }
function copyTranscript() {
  const m = ui.meeting; if (!m) return;
  const text = m.entries.filter(e => e.kind === "speech").map(e => `[${fmtTime(e.t)}] ${e.who || "Unknown speaker"}: ${e.text}`).join("\n\n");
  post("copy", { text: `${m.title}\n\n${text}` });
}

// "sp tr" matches "Stop and write transcript": every typed word must appear, in order of letters; earlier = better
function fuzzy(q, text) {
  if (!q) return 1;
  const t = text.toLowerCase(); let score = 0;
  for (const w of q.toLowerCase().split(/\s+/).filter(Boolean)) {
    const at = t.indexOf(w);
    if (at >= 0) { score += 100 - Math.min(at, 60) + (at === 0 || t[at - 1] === " " ? 30 : 0); continue; }
    // letters in order, each close to the last ("stp" in "stop", "tcr" in "transcript"), starting at a word
    let best = 0;
    for (let start = t.indexOf(w[0]); start >= 0; start = t.indexOf(w[0], start + 1)) {
      if (start > 0 && t[start - 1] !== " ") continue;
      let i = start + 1, gaps = 0, ok = true;
      for (const ch of w.slice(1)) { const j = t.indexOf(ch, i); if (j < 0 || j - i > 3) { ok = false; break; } gaps += j - i; i = j + 1; }
      if (ok) best = Math.max(best, 40 - gaps * 4);
    }
    if (best <= 0) return 0;
    score += best;
  }
  return score;
}

const pal = { open: false, mode: "all", sel: 0, items: [] };
function openPalette(mode = "all") {
  hidePop?.();
  let el = $("#palette");
  if (!el) {
    el = document.createElement("div"); el.id = "palette";
    el.innerHTML = `<div class="pal-box" role="dialog" aria-label="Command palette"><input id="palQ" autocomplete="off" spellcheck="false"><div id="palList" role="listbox"></div><div class="pal-foot"><span><kbd>↑</kbd><kbd>↓</kbd> choose</span><span><kbd>↩</kbd> run</span><span><kbd>esc</kbd> close</span><span><kbd>⌘/</kbd> all shortcuts</span></div></div>`;
    document.body.appendChild(el);
    el.addEventListener("mousedown", e => { if (e.target === el) closePalette(); });
    $("#palQ").addEventListener("input", () => { pal.sel = 0; renderPalette(); });
    $("#palQ").addEventListener("keydown", paletteKey);
    $("#palList").addEventListener("click", e => { const r = e.target.closest("[data-i]"); if (r) runPalette(Number(r.dataset.i)); });
  }
  pal.open = true; pal.mode = mode; pal.sel = 0;
  el.hidden = false;
  const q = $("#palQ"); q.value = ""; q.placeholder = mode === "keys" ? "Keyboard shortcuts: type to filter" : "Type a command or a meeting…";
  renderPalette(); q.focus();
}
function closePalette() { pal.open = false; const el = $("#palette"); if (el) el.hidden = true; }
function renderPalette() {
  const q = $("#palQ").value.trim();
  let items = commands(pal.mode === "keys").map(c => ({ ...c, kind: "cmd" }));
  if (pal.mode === "keys") items = items.filter(c => c.keys).filter((x, i, a) => a.findIndex(y => y.keys === x.keys) === i);
  else {
    // meetings, newest first; with nothing typed only the latest few
    const ms = (ui.state?.meetings || []).map(m => ({ kind: "meeting", group: "Meeting", title: m.title,
      sub: `${day(new Date(m.start))} · ${timeOf(new Date(m.start))} · ${(m.people || []).slice(0, 3).join(", ")}`,
      hay: `${m.title} ${(m.people || []).join(" ")} ${day(new Date(m.start))}`, keys: "", run: () => go("meeting", m.id) }));
    items = q ? items.concat(ms) : items.concat(ms.slice(0, 5));
  }
  pal.items = items.map(it => ({ it, s: (f => f && f + (it.kind === "cmd" ? 5 : 0))(fuzzy(q, it.hay || `${it.title} ${it.group}`)) }))
    .filter(x => x.s > 0).sort((a, b) => q ? b.s - a.s : 0);
  const top = pal.items[0]?.s || 0;
  pal.items = pal.items.filter(x => !q || x.s >= top * 0.4).map(x => x.it).slice(0, 60);
  pal.sel = Math.min(pal.sel, Math.max(0, pal.items.length - 1));
  const keys = k => k ? `<span class="pal-keys">${[...k.matchAll(/[⌘⌥⇧⌃]|[^⌘⌥⇧⌃]+/g)].map(x => `<kbd>${esc(x[0])}</kbd>`).join("")}</span>` : "";
  $("#palList").innerHTML = pal.items.map((it, i) => `<div class="pal-row ${i === pal.sel ? "on" : ""} ${it.off ? "off" : ""}" data-i="${i}" role="option" ${it.off ? 'title="Not available right now"' : ""}>
      <span class="pal-g">${esc(it.group)}</span><span class="pal-t">${esc(it.title)}${it.sub ? `<small>${esc(it.sub)}</small>` : ""}</span>${keys(it.keys)}</div>`).join("")
    || `<div class="pal-empty">Nothing matches.</div>`;
  $("#palList .pal-row.on")?.scrollIntoView({ block: "nearest" });
}
function paletteKey(e) {
  if (e.key === "Escape") { e.preventDefault(); closePalette(); return; }
  if (e.key === "ArrowDown" || (e.ctrlKey && e.key === "n")) { e.preventDefault(); pal.sel = Math.min(pal.items.length - 1, pal.sel + 1); renderPalette(); }
  if (e.key === "ArrowUp" || (e.ctrlKey && e.key === "p")) { e.preventDefault(); pal.sel = Math.max(0, pal.sel - 1); renderPalette(); }
  if (e.key === "Enter") { e.preventDefault(); runPalette(pal.sel); }
}
function runPalette(i) { const it = pal.items[i]; if (!it || it.off) return; closePalette(); it.run(); }

// keys that work anywhere in the window (the menus own the ⌘ shortcuts; these are the ones menus can't do)
document.addEventListener("keydown", e => {
  if (pal.open) return;
  const typing = e.target.closest("textarea, input, [contenteditable]");
  if (e.metaKey && !e.altKey && (e.key === "p" || e.key === "P" || e.key === "k")) { e.preventDefault(); openPalette(); return; }
  if (e.metaKey && e.key === "/") { e.preventDefault(); openPalette("keys"); return; }
  if (e.metaKey && e.key === "+") { e.preventDefault(); post("textStep", { by: 0.1 }); return; }   // ⌘= is the menu's
  // in the sidebar search: ↓ goes to the list, ↩ opens the first match
  if (e.target.id === "q" && (e.key === "ArrowDown" || e.key === "Enter")) {
    e.preventDefault(); const first = document.querySelector("#list .item"); if (!first) return;
    if (e.key === "Enter") go("meeting", first.dataset.open); else first.focus();
    return;
  }
  // in the meeting list: ↑↓ move, ↩ opens
  const item = e.target.closest?.("#list .item");
  if (item && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
    e.preventDefault(); const all = [...document.querySelectorAll("#list .item")], i = all.indexOf(item);
    const next = all[i + (e.key === "ArrowDown" ? 1 : -1)]; if (next) next.focus(); else if (e.key === "ArrowUp") $("#q").focus();
    return;
  }
  if (item && e.key === "Enter") { e.preventDefault(); go("meeting", item.dataset.open); return; }
  if (e.key === "Escape" && !typing && ui.page === "meeting" && ui.filter) { ui.filter = ""; renderMeeting(); }
});
