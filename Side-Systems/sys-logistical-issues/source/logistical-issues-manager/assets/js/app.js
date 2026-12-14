/*
 * app.js - the manager side: every request in a table, and the means to handle them.
 *
 * The requests come from the user side through liBridge (bridge.js). Whatever a manager changes
 * here is saved to the same record, so the sender sees the new status in "הפניות שלי".
 *
 * Fields this side adds to a request (all optional, the user side ignores and keeps them):
 *   status       one of config.statuses ("טרם התחיל" until someone changes it)
 *   priority     one of config.priorities
 *   eta          "yyyy-mm-dd", the expected finish date
 *   assignee     who handles it
 *   managerNote  internal note
 *   closedAt     ISO time the request was completed
 *   updated, updatedBy   the last change
 *   log          [{ at, by, account, text }] the history, newest last
 */
(function () {
  "use strict";

  var cfg = window.LI_CONFIG;
  var bridge = window.liBridge;
  var $ = function (id) { return document.getElementById(id); };

  var VIEWS = { open: "בקשות פתוחות", closed: "בקשות סגורות", all: "כל הבקשות", catalog: "תחומים ומשרדים" };
  var DAY = 86400000;
  var LOG_MAX = 60;

  var state = {
    me: null,
    view: "open",
    q: "",
    filters: { status: "", priority: "", topic: "", office: "", domain: "" },
    sort: null,            // { key, dir } or null for the view's default
    shown: Number(cfg.pageSize) || 100,
    openId: "",
    draft: null            // { id, domain, office, topic }: a change of classification not saved yet
  };

  // ---- Small helpers --------------------------------------------------------------------
  function el(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }
  function html(tag, cls, markup) { var n = el(tag, cls); n.innerHTML = markup; return n; }   // static markup only

  var PIN = '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 21s7-6.2 7-11.5A7 7 0 0 0 5 9.5C5 14.8 12 21 12 21z"></path><circle cx="12" cy="9.5" r="2.6"></circle></svg>';

  function dayStart(d) { return new Date(d.getFullYear(), d.getMonth(), d.getDate()); }
  function parseTime(v) { if (!v) return null; var d = new Date(v); return isNaN(d.getTime()) ? null : d; }
  function etaDate(v) {
    var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(v || ""));
    return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : null;
  }
  function fmtDate(d) { return d ? d.getDate() + "/" + (d.getMonth() + 1) + "/" + d.getFullYear() : ""; }
  function two(n) { return n < 10 ? "0" + n : String(n); }
  // A no-break space (not a plain one) keeps date and time in reading order inside right-to-left text.
  function fmtDateTime(d) { return d ? fmtDate(d) + "\u00a0" + two(d.getHours()) + ":" + two(d.getMinutes()) : ""; }
  function daysBetween(a, b) { return Math.max(0, Math.round((dayStart(b) - dayStart(a)) / DAY)); }

  // ---- What a request is (statuses, open or closed) ---------------------------------------
  var statusByName = {};
  cfg.statuses.forEach(function (s) { statusByName[s.name] = s; });
  var priorityByName = {};
  cfg.priorities.forEach(function (p, i) { p.rank = i + 1; priorityByName[p.name] = p; });

  function statusOf(r) {
    if (r.cancelled) return cfg.cancelled.name;
    var s = String(r.status || "").trim();
    if (!s) return cfg.statuses[0].name;
    if (cfg.legacyStatuses && cfg.legacyStatuses[s]) s = cfg.legacyStatuses[s];
    return s;
  }
  function toneOf(status) {
    if (status === cfg.cancelled.name) return cfg.cancelled.tone;
    return statusByName[status] ? statusByName[status].tone : "idle";
  }
  function isClosed(r, status) {
    if (r.cancelled || status === cfg.cancelled.name) return true;
    return !!(statusByName[status] && statusByName[status].closes);
  }

  function personOf(r) {
    var raw = String(r.name || "").trim();
    var parts = window.liIdentity && window.liIdentity.splitDisplayName ? window.liIdentity.splitDisplayName(raw) : { name: raw, unit: "" };
    return { name: parts.name || String(r.account || "") || "לא מזוהה", unit: parts.unit || "", full: raw || String(r.account || "") };
  }

  var today = dayStart(new Date());

  // One request as the table needs it.
  function model(r) {
    var status = statusOf(r);
    var closed = isClosed(r, status);
    var created = parseTime(r.created);
    var ended = null;
    if (closed) ended = parseTime(r.cancelled) || parseTime(r.closedAt) || parseTime(r.updated);
    var eta = etaDate(r.eta);
    var who = personOf(r);
    var m = {
      r: r,
      num: Number(r.number) || 0,
      status: status,
      tone: toneOf(status),
      closed: closed,
      cancelled: !!r.cancelled,
      who: who,
      prio: priorityByName[r.priority] ? r.priority : "",
      created: created,
      ended: ended,
      days: created ? daysBetween(created, ended || new Date()) : 0,
      eta: eta,
      late: !!(eta && !closed && eta < today)
    };
    m.hay = [m.num, who.full, r.account, r.domain, r.office, r.topic, r.text, status, r.assignee, r.managerNote]
      .join(" ").toLowerCase();
    return m;
  }

  // ---- Sorting ---------------------------------------------------------------------------
  var COLUMNS = [
    { key: "num", label: "#", cls: "c-num" },
    { key: "name", label: "מבקש", cls: "c-name" },
    { key: "prio", label: "דחיפות", cls: "c-prio" },
    { key: "created", label: "תאריך פתיחה", cls: "c-created" },
    { key: "days", label: "ימים פתוחים", cls: "c-days" },
    { key: "eta", label: "תאריך סיום משוער", cls: "c-eta" },
    { key: "status", label: "סטטוס", cls: "c-status" },
    { key: "topic", label: "נושא", cls: "c-topic" },
    { key: "text", label: "תוכן הבקשה", cls: "c-text" }
  ];

  function cmpText(a, b) { return String(a || "").localeCompare(String(b || ""), "he"); }
  function sortValue(m, key) {
    switch (key) {
      case "num": return m.num;
      case "name": return m.who.name;
      case "prio": return m.prio ? priorityByName[m.prio].rank : 0;
      case "created": return m.created ? m.created.getTime() : 0;
      case "days": return m.days;
      case "eta": return m.eta ? m.eta.getTime() : null;
      case "status": return m.closed ? 100 + (m.cancelled ? 1 : 0) : cfg.statuses.map(function (s) { return s.name; }).indexOf(m.status);
      case "topic": return m.r.topic || "";
      case "text": return m.r.text || "";
    }
    return 0;
  }
  function currentSort() { return state.sort || { key: "num", dir: state.view === "open" ? "asc" : "desc" }; }
  function sortModels(list) {
    var s = currentSort(), sign = s.dir === "asc" ? 1 : -1;
    list.sort(function (a, b) {
      var x = sortValue(a, s.key), y = sortValue(b, s.key), c;
      // Requests with no value (for example no finish date) always go last.
      if (x === null || y === null) { if (x === y) return b.num - a.num; return x === null ? 1 : -1; }
      c = typeof x === "number" && typeof y === "number" ? x - y : cmpText(x, y);
      return c ? c * sign : b.num - a.num;
    });
  }

  // ---- The list to show ------------------------------------------------------------------
  var all = [];                // every request as a model, rebuilt when the data changes

  function rebuild() {
    today = dayStart(new Date());
    all = bridge.all().map(model);
  }
  function inView(m) { return state.view === "all" || (state.view === "open" ? !m.closed : m.closed); }

  function matches(m) {
    var f = state.filters;
    if (f.status && m.status !== f.status) return false;
    if (f.priority) { if (f.priority === "__none" ? m.prio : m.prio !== f.priority) return false; }
    if (f.topic && m.r.topic !== f.topic) return false;
    if (f.office && m.r.office !== f.office) return false;
    if (f.domain && m.r.domain !== f.domain) return false;
    if (state.q) {
      var words = state.q.toLowerCase().split(/\s+/).filter(Boolean);
      for (var i = 0; i < words.length; i++) if (m.hay.indexOf(words[i]) < 0) return false;
    }
    return true;
  }

  function filtersActive() {
    var f = state.filters;
    return !!(state.q || f.status || f.priority || f.topic || f.office || f.domain);
  }

  // ---- Drawing: the side, the top, the filters ----------------------------------------------
  var DAYS = ["יום ראשון", "יום שני", "יום שלישי", "יום רביעי", "יום חמישי", "יום שישי", "שבת"];
  function showToday() {
    var now = new Date();
    $("today-day").textContent = DAYS[now.getDay()];
    $("today-date").textContent = fmtDate(now);
    $("today-date").setAttribute("datetime", now.getFullYear() + "-" + two(now.getMonth() + 1) + "-" + two(now.getDate()));
  }

  function showWho() {
    var me = state.me;
    var box = $("who");
    if (!me || me.source === "guest") { box.hidden = true; return; }
    $("who-name").textContent = me.name || me.account;
    box.title = "מחובר בתור " + (me.full || me.name || me.account) + (me.account ? "\nמשתמש: " + me.account : "") +
      (me.source === "sharepoint" ? "\nזוהה דרך SharePoint" : "");
    box.hidden = false;
  }

  function showConnection() {
    var info = bridge.info();
    var box = $("conn"), text = $("conn-text"), banner = $("banner"), retry = $("banner-retry");
    var tone = "idle", line = "מתחבר…", note = "", canRetry = false;
    switch (info.state) {
      case "live":
        if (info.mode === "local") { tone = "warn"; line = "מצב בדיקה: הנתונים רק בדפדפן הזה"; }
        else { tone = "ok"; line = "מסונכרן עם מערכת הפניות"; }
        break;
      case "offline":
        tone = "bad"; line = "אין חיבור לנתונים";
        note = "אין חיבור לתיקיית המטריקס. הרשימה שמוצגת עשויה להיות לא עדכנית ושינויים לא יישמרו. מנסים שוב אוטומטית.";
        break;
      case "denied":
        tone = "bad"; line = "אין הרשאה לנתונים";
        note = "אין לך הרשאה לנתוני מערכת הפניות. פנו למנהל המטריקס.";
        canRetry = true;
        break;
      case "corrupt":
        tone = "bad"; line = "קובץ הנתונים פגום";
        note = "קובץ הנתונים של מערכת הפניות בתיקיית המטריקס פגום. כדי לא לדרוס אותו, הצד הזה לא עורך נתונים. פנו לתמיכה.";
        canRetry = true;
        break;
      case "missing":
        tone = "bad"; line = "מערכת הפניות לא נמצאה";
        note = "לא נמצאה במטריקס המערכת \"" + cfg.userApp + "\". הוסיפו אותה מהמסך הראשי, ואז פתחו את צד המנהל מהכרטיס שלה.";
        canRetry = true;
        break;
    }
    box.className = "conn is-" + tone;
    text.textContent = line;
    banner.hidden = !note;
    $("banner-text").textContent = note;
    retry.hidden = !canRetry;
    if (info.state === "live" && info.mode === "local") {
      banner.hidden = false;
      banner.className = "banner is-warn";
      $("banner-text").textContent = "המסך הזה פתוח מחוץ למטריקס, ולכן הוא רואה רק בקשות שנשלחו מאותו דפדפן ולאותה כתובת. בתוך המטריקס הוא מסונכרן עם מערכת הפניות.";
    } else {
      banner.className = "banner";
    }
    box.title = info.mode === "matrix" ? "מחובר לנתוני המערכת " + info.systemId : "";
  }

  function renderNav() {
    var open = 0, closed = 0;
    all.forEach(function (m) { if (m.closed) closed++; else open++; });
    $("count-open").textContent = open;
    $("count-closed").textContent = closed;
    $("count-all").textContent = all.length;
    Array.prototype.forEach.call($("nav").children, function (b) {
      var on = b.getAttribute("data-view") === state.view;
      b.classList.toggle("is-on", on);
      if (on) b.setAttribute("aria-current", "page"); else b.removeAttribute("aria-current");
    });
    $("title").textContent = VIEWS[state.view];
  }

  function distinct(list, pick) {
    var seen = {}, out = [];
    list.forEach(function (m) { var v = pick(m); if (v && !seen[v]) { seen[v] = 1; out.push(v); } });
    return out.sort(cmpText);
  }

  var filterSig = "";
  function renderFilters(base) {
    var defs = [];
    var statuses = cfg.statuses.map(function (s) { return s.name; });
    if (state.view !== "open") statuses.push(cfg.cancelled.name);
    defs.push({ key: "status", all: "כל הסטטוסים", options: statuses.map(function (s) { return [s, s]; }) });
    defs.push({ key: "priority", all: "כל רמות הדחיפות", options: cfg.priorities.map(function (p) { return [p.name, p.name]; }).concat([["__none", "ללא דחיפות"]]) });
    defs.push({ key: "topic", all: "כל הנושאים", options: distinct(base, function (m) { return m.r.topic; }).map(function (v) { return [v, v]; }) });
    defs.push({ key: "office", all: "כל המשרדים", options: distinct(base, function (m) { return m.r.office; }).map(function (v) { return [v, v]; }) });
    defs.push({ key: "domain", all: "כל התחומים", options: distinct(base, function (m) { return m.r.domain; }).map(function (v) { return [v, v]; }) });

    var sig = state.view + "|" + JSON.stringify(defs) + "|" + JSON.stringify(state.filters);
    if (sig === filterSig) return;
    filterSig = sig;
    var box = $("filters");
    var focusKey = document.activeElement && document.activeElement.getAttribute ? document.activeElement.getAttribute("data-filter") : "";
    box.innerHTML = "";
    defs.forEach(function (d) {
      // A filter that no longer has the chosen value (the last such request left) is dropped.
      if (state.filters[d.key] && !d.options.some(function (o) { return o[0] === state.filters[d.key]; })) state.filters[d.key] = "";
      var sel = el("select", "filter" + (state.filters[d.key] ? " is-set" : ""));
      sel.setAttribute("data-filter", d.key);
      sel.setAttribute("aria-label", d.all);
      var first = el("option", "", d.all); first.value = ""; sel.appendChild(first);
      d.options.forEach(function (o) { var op = el("option", "", o[1]); op.value = o[0]; sel.appendChild(op); });
      sel.value = state.filters[d.key];
      sel.addEventListener("change", function () { state.filters[d.key] = sel.value; state.shown = pageSize(); render(); });
      box.appendChild(sel);
    });
    var clear = el("button", "ghost-btn", "ניקוי סינון");
    clear.type = "button";
    clear.hidden = !filtersActive();
    clear.id = "clear-filters";
    clear.addEventListener("click", clearFilters);
    box.appendChild(clear);
    if (focusKey) { var back = box.querySelector('[data-filter="' + focusKey + '"]'); if (back) back.focus(); }
  }

  function clearFilters() {
    state.q = ""; $("q").value = "";
    Object.keys(state.filters).forEach(function (k) { state.filters[k] = ""; });
    state.shown = pageSize();
    render();
  }
  function pageSize() { return Number(cfg.pageSize) || 100; }

  function renderHead() {
    var row = $("head-row");
    row.innerHTML = "";
    var s = currentSort();
    COLUMNS.forEach(function (c) {
      var th = el("th", c.cls);
      th.scope = "col";
      var on = s.key === c.key;
      th.setAttribute("aria-sort", on ? (s.dir === "asc" ? "ascending" : "descending") : "none");
      var b = el("button", "sort" + (on ? " is-on" : ""));
      b.type = "button";
      b.appendChild(el("span", "", c.label));
      b.appendChild(el("i", "arrow", on ? (s.dir === "asc" ? "▲" : "▼") : ""));
      b.addEventListener("click", function () {
        var cur = currentSort();
        state.sort = { key: c.key, dir: cur.key === c.key && cur.dir === "asc" ? "desc" : "asc" };
        render();
      });
      th.appendChild(b);
      row.appendChild(th);
    });
  }

  // ---- Drawing the table ------------------------------------------------------------------------
  function block(cls, text, act, label, disabled) {
    var b = el("button", "block " + cls, text);
    b.type = "button";
    b.setAttribute("data-act", act);
    if (label) b.setAttribute("aria-label", label);
    if (disabled) b.disabled = true;
    return b;
  }

  function buildRow(m) {
    var r = m.r;
    var tr = el("tr", "row" + (m.closed ? " is-closed" : "") + (m.late ? " is-late" : ""));
    tr.setAttribute("data-id", r.id);
    tr.tabIndex = 0;
    tr.title = "";

    var td = el("td", "c-num");
    td.appendChild(el("span", "num", m.num || ""));
    var kebab = el("button", "kebab", "⋮");
    kebab.type = "button";
    kebab.setAttribute("data-act", "menu");
    kebab.setAttribute("aria-label", "פעולות לבקשה " + m.num);
    td.appendChild(kebab);
    tr.appendChild(td);

    td = el("td", "c-name");
    var pin = html("span", "pin", PIN);
    pin.title = [r.domain, r.office].filter(Boolean).join(" · ");
    td.appendChild(pin);
    var who = el("div", "who-cell");
    var nm = el("strong", "", m.who.name);
    nm.title = m.who.full + (r.account ? "\n" + r.account : "");
    who.appendChild(nm);
    var sub = [r.office, r.domain].filter(Boolean).join(" · ");
    if (sub) who.appendChild(el("small", "", sub));
    td.appendChild(who);
    tr.appendChild(td);

    td = el("td", "c-prio");
    var pr = m.prio ? priorityByName[m.prio] : null;
    td.appendChild(block(pr ? "tone-" + pr.tone : "is-empty", pr ? pr.name : "", "prio", "דחיפות בקשה " + m.num, m.cancelled));
    tr.appendChild(td);

    tr.appendChild(el("td", "c-created", fmtDate(m.created)));
    tr.appendChild(el("td", "c-days", m.created ? m.days : ""));

    td = el("td", "c-eta");
    var eb = el("button", "eta-btn" + (m.late ? " is-late" : ""), m.eta ? fmtDate(m.eta) : "–");
    eb.type = "button";
    eb.setAttribute("data-act", "eta");
    eb.setAttribute("aria-label", "תאריך סיום משוער לבקשה " + m.num);
    if (m.late) eb.title = "עבר תאריך הסיום המשוער";
    if (m.cancelled) eb.disabled = true;
    td.appendChild(eb);
    tr.appendChild(td);

    td = el("td", "c-status");
    td.appendChild(block("tone-" + m.tone, m.status, "status", "סטטוס בקשה " + m.num, m.cancelled));
    tr.appendChild(td);

    tr.appendChild(el("td", "c-topic", r.topic || ""));
    td = el("td", "c-text");
    td.appendChild(el("div", "clamp", r.text || ""));
    tr.appendChild(td);
    return tr;
  }

  function summaryText(base, list) {
    var parts = [];
    if (filtersActive()) parts.push(list.length + " מתוך " + base.length + " בקשות");
    else parts.push(base.length + (base.length === 1 ? " בקשה" : " בקשות"));
    if (state.view === "open") {
      var working = 0, late = 0, urgent = 0;
      base.forEach(function (m) {
        if (m.tone === "work") working++;
        if (m.late) late++;
        if (m.prio && priorityByName[m.prio].tone === "high") urgent++;
      });
      if (working) parts.push(working + " בעבודה");
      if (urgent) parts.push(urgent + " בדחיפות גבוהה");
      if (late) parts.push(late + " באיחור");
    }
    return parts.join(" · ");
  }

  function render() {
    rebuild();
    window.liCatalog.sync();      // the domains and offices a manager saved replace those of config.js
    renderNav();
    var onCatalog = state.view === "catalog";
    $("catalog-view").hidden = !onCatalog;
    document.querySelector(".main").classList.toggle("is-catalog", onCatalog);
    if (onCatalog) {
      window.liCatalog.render();
      showConnection();
      return;
    }
    var base = all.filter(inView);
    renderFilters(base);
    var clear = $("clear-filters");
    if (clear) clear.hidden = !filtersActive();
    renderHead();

    var list = base.filter(matches);
    sortModels(list);
    $("summary").textContent = summaryText(base, list);
    $("export-btn").disabled = !list.length;

    var rows = $("rows");
    rows.innerHTML = "";
    var frag = document.createDocumentFragment();
    list.slice(0, state.shown).forEach(function (m) { frag.appendChild(buildRow(m)); });
    rows.appendChild(frag);

    var more = $("more");
    more.hidden = list.length <= state.shown;
    more.textContent = "הצג עוד (" + (list.length - state.shown) + ")";

    var empty = $("empty"), info = bridge.info();
    var blocked = info.state === "denied" || info.state === "missing" || info.state === "corrupt" || info.state === "connecting";
    var msg = "";
    if (!list.length && !blocked) {
      if (filtersActive()) msg = "לא נמצאו בקשות שמתאימות לסינון";
      else if (!all.length) msg = "עדיין לא התקבלו בקשות";
      else msg = state.view === "open" ? "אין בקשות פתוחות" : "אין בקשות להצגה";
    }
    empty.textContent = msg;
    empty.hidden = !msg;

    showConnection();
    if (state.openId) fillDrawer();
  }

  // Redraw soon, but not underneath someone who is in the middle of choosing something.
  var renderTimer = 0, renderWaiting = false;
  function scheduleRender() {
    if (popOpen()) { renderWaiting = true; return; }
    if (renderTimer) return;
    renderTimer = setTimeout(function () { renderTimer = 0; render(); }, 30);
  }

  // ---- Small menus (status, urgency, date, row actions) -----------------------------------------
  var pop = { anchor: null };
  function popOpen() { return !$("pop").hidden; }

  function closePop() {
    var box = $("pop");
    if (box.hidden) return;
    box.hidden = true;
    box.innerHTML = "";
    if (pop.anchor && pop.anchor.classList) pop.anchor.classList.remove("is-open");
    pop.anchor = null;
    if (renderWaiting) { renderWaiting = false; scheduleRender(); }
  }

  function openPop(anchor, build) {
    if (pop.anchor === anchor) { closePop(); return; }
    closePop();
    var box = $("pop");
    box.innerHTML = "";
    build(box);
    box.hidden = false;
    pop.anchor = anchor;
    anchor.classList.add("is-open");
    var a = anchor.getBoundingClientRect();
    var w = box.offsetWidth, h = box.offsetHeight;
    var left = Math.min(Math.max(8, a.left + a.width / 2 - w / 2), window.innerWidth - w - 8);
    var top = a.bottom + 6;
    if (top + h > window.innerHeight - 8) top = Math.max(8, a.top - h - 6);
    box.style.left = left + "px";
    box.style.top = top + "px";
    var first = box.querySelector("button, input");
    if (first) first.focus();
  }

  function choices(anchor, items, current, pick) {
    openPop(anchor, function (box) {
      box.className = "pop pop-list";
      items.forEach(function (it) {
        var b = el("button", "opt" + (it.value === current ? " is-current" : ""));
        b.type = "button";
        if (it.tone) b.appendChild(el("i", "dot tone-" + it.tone));
        b.appendChild(el("span", "", it.label));
        b.addEventListener("click", function () { closePop(); if (it.value !== current) pick(it.value); });
        box.appendChild(b);
      });
    });
  }

  function statusChoices() {
    return cfg.statuses.map(function (s) { return { value: s.name, label: s.name, tone: s.tone }; });
  }
  function priorityChoices() {
    return cfg.priorities.map(function (p) { return { value: p.name, label: p.name, tone: p.tone }; })
      .concat([{ value: "", label: "ללא דחיפות" }]);
  }

  function datePop(anchor, id, current) {
    openPop(anchor, function (box) {
      box.className = "pop pop-date";
      var input = el("input");
      input.type = "date";
      input.value = current || "";
      input.setAttribute("aria-label", "תאריך סיום משוער");
      input.addEventListener("change", function () { closePop(); apply(id, { eta: input.value }); });
      box.appendChild(input);
      var clear = el("button", "ghost-btn", "ניקוי");
      clear.type = "button";
      clear.addEventListener("click", function () { closePop(); apply(id, { eta: "" }); });
      box.appendChild(clear);
    });
  }

  function rowMenu(anchor, id) {
    var m = byId(id);
    if (!m) return;
    var items = [{ label: "פתיחת פרטים", run: function () { openDrawer(id); } }];
    if (!m.cancelled) {
      var first = cfg.statuses[0].name, working = cfg.statuses.filter(function (s) { return s.tone === "work"; })[0];
      var done = cfg.statuses.filter(function (s) { return s.closes; })[0];
      if (working && m.status !== working.name && !m.closed) items.push({ label: "התחלת טיפול", run: function () { apply(id, { status: working.name }); } });
      if (done && !m.closed) items.push({ label: "סימון כהושלם", run: function () { apply(id, { status: done.name }); } });
      if (m.closed) items.push({ label: "פתיחה מחדש", run: function () { apply(id, { status: working ? working.name : first }); } });
    }
    items.push({ label: "מחיקת בקשה", danger: true, run: function () { removeRequest(id); } });
    openPop(anchor, function (box) {
      box.className = "pop pop-list";
      items.forEach(function (it) {
        var b = el("button", "opt" + (it.danger ? " is-danger" : ""), it.label);
        b.type = "button";
        b.addEventListener("click", function () { closePop(); it.run(); });
        box.appendChild(b);
      });
    });
  }

  // ---- Changing a request --------------------------------------------------------------------------
  function byId(id) { for (var i = 0; i < all.length; i++) if (all[i].r.id === id) return all[i]; return null; }

  function actor() {
    var me = state.me;
    return { by: (me && (me.name || me.full || me.account)) || "מנהל", account: (me && me.account) || "" };
  }

  var FIELD_LABEL = {
    status: "סטטוס", priority: "דחיפות", eta: "תאריך סיום משוער", assignee: "מטפל", managerNote: "הערת מנהל",
    domain: "תחום", office: "משרד", topic: "נושא"
  };
  // What the sender filled in. A manager may correct these, but never leave one empty.
  var SENT_FIELDS = { domain: 1, office: 1, topic: 1, text: 1 };
  var TEXT_MAX = 2000;

  function logText(key, before, after) {
    if (key === "managerNote") return after ? (before ? "הערת מנהל עודכנה" : "נוספה הערת מנהל") : "הערת מנהל נמחקה";
    if (key === "text") return "תוכן הבקשה תוקן";
    var show = function (v) {
      if (!v) return "ללא";
      if (key === "eta") { var d = etaDate(v); return d ? fmtDate(d) : v; }
      return v;
    };
    return FIELD_LABEL[key] + ": " + show(before) + " ← " + show(after);
  }

  var toastTimer = 0;
  function toast(text, tone) {
    var box = $("toast");
    box.textContent = text;
    box.className = "toast" + (tone ? " is-" + tone : "");
    box.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { box.hidden = true; }, tone === "bad" ? 7000 : 2600);
  }

  // Deletes the request for good (from the shared data). Confirm first; unlike a user cancel, nothing is kept.
  function removeRequest(id) {
    var m = byId(id);
    if (!m) { toast("הבקשה לא נמצאה. ייתכן שהיא כבר נמחקה.", "bad"); return Promise.resolve(false); }
    var label = m.num ? ("בקשה מספר " + m.num) : "הבקשה";
    if (!window.confirm("למחוק את " + label + " לצמיתות?\nלא ניתן לשחזר אותה.")) return Promise.resolve(false);
    return bridge.remove(id).then(function (done) {
      if (!done) { toast("הבקשה לא נמצאה. ייתכן שהיא כבר נמחקה.", "bad"); return false; }
      if (state.openId === id) closeDrawer();
      toast("הבקשה נמחקה");
      return true;
    }, function () {
      toast("המחיקה לא נשמרה. בדקו את החיבור ונסו שוב.", "bad");
      return false;
    });
  }

  // patch: { status, priority, eta, assignee, managerNote, domain, office, topic, text } - only the
  // fields to change. Several fields in one patch are saved together (domain with its office and topic).
  function apply(id, patch) {
    var who = actor(), skipped = "";
    // The sent fields must never be emptied, and the text keeps the sender's limit.
    for (var k in patch) {
      if (SENT_FIELDS[k] && !String(patch[k] == null ? "" : patch[k]).trim()) { toast("אי אפשר להשאיר שדה ריק.", "bad"); return Promise.resolve(false); }
    }
    if (patch.text != null && String(patch.text).length > TEXT_MAX) { toast("תוכן הבקשה ארוך מדי.", "bad"); return Promise.resolve(false); }
    return bridge.update(id, function (r) {
      // Checked on the newest data: the sender may have cancelled the request meanwhile.
      if (r.cancelled) { skipped = "cancelled"; return false; }
      var now = new Date().toISOString(), entries = [];
      Object.keys(patch).forEach(function (key) {
        var next = patch[key] == null ? "" : String(patch[key]).trim();
        var prev = key === "status" ? statusOf(r) : (r[key] == null ? "" : String(r[key]).trim());
        if (key === "status" && !next) return;
        if (prev === next) return;
        if (key === "status") {
          r.status = next;
          var def = statusByName[next];
          if (def && def.closes) r.closedAt = now; else delete r.closedAt;
        } else if (SENT_FIELDS[key]) {
          // The sender's own words are kept the first time a manager corrects them.
          if (key === "text" && !r.originalText) r.originalText = r.text;
          r[key] = next;
        } else if (next) r[key] = next; else delete r[key];
        entries.push({ at: now, by: who.by, account: who.account, text: logText(key, prev, next) });
      });
      if (!entries.length) { skipped = "same"; return false; }
      r.updated = now;
      r.updatedBy = who.by;
      r.log = (Array.isArray(r.log) ? r.log : []).concat(entries).slice(-LOG_MAX);
      return true;
    }).then(function (done) {
      if (done) toast("נשמר");
      else if (skipped === "cancelled") toast("הבקשה בוטלה בינתיים על ידי המבקש, ולא ניתן לשנות אותה.", "bad");
      else if (skipped !== "same") toast("הבקשה לא נמצאה. ייתכן שהיא נמחקה.", "bad");
      return done;
    }, function (err) {
      var code = err && err.code;
      toast(code === "conflict" ? "מישהו אחר שינה את הבקשה באותו רגע. נסו שוב."
        : code === "denied" ? "אין הרשאה לשמור שינויים."
        : "השינוי לא נשמר. בדקו את החיבור ונסו שוב.", "bad");
      return false;
    });
  }

  // ---- The drawer: one request in full -------------------------------------------------------------
  function fact(dl, label, value, title) {
    if (!value) return;
    dl.appendChild(el("dt", "", label));
    var dd = el("dd", "", value);
    if (title) dd.title = title;
    dl.appendChild(dd);
  }

  function setIdle(input, value) {
    if (document.activeElement === input) return;     // not under the typing hand
    if (input.value !== value) input.value = value;
  }

  // ---- The lists, as the user side offers them ------------------------------------------------------
  function officesFor(domain) {
    var own = cfg.officesByDomain && cfg.officesByDomain[domain];
    return Array.isArray(own) && own.length ? own : cfg.defaultOffices;
  }
  function topicsFor(domain) {
    var own = cfg.topicsByDomain && cfg.topicsByDomain[domain];
    return Array.isArray(own) && own.length ? own : cfg.topics;
  }
  // Options for a select: the list, a first "choose" line while nothing is chosen, and the saved value
  // itself when it is no longer in the list (so an old request still shows what it really has).
  function catalogChoices(list, current, placeholder) {
    var out = list.map(function (v) { return { value: v, label: v }; });
    if (current && list.indexOf(current) < 0) out.push({ value: current, label: current });
    if (!current) out.unshift({ value: "", label: placeholder });
    return out;
  }
  // The domain, office and topic as the drawer shows them: the unsaved draft if there is one.
  function classification(r) {
    var d = state.draft && state.draft.id === r.id ? state.draft : null;
    return { domain: d ? d.domain : (r.domain || ""), office: d ? d.office : (r.office || ""), topic: d ? d.topic : (r.topic || "") };
  }

  function fillSelect(sel, items, value) {
    var sig = JSON.stringify(items);
    if (sel.getAttribute("data-sig") !== sig) {
      sel.innerHTML = "";
      items.forEach(function (it) { var o = el("option", "", it.label); o.value = it.value; sel.appendChild(o); });
      sel.setAttribute("data-sig", sig);
    }
    if (document.activeElement !== sel) sel.value = value;
  }

  function fillDrawer() {
    var m = byId(state.openId);
    if (!m) { closeDrawer(); toast("הבקשה כבר לא קיימת.", "bad"); return; }
    var r = m.r;
    $("dr-title").textContent = "בקשה מספר " + m.num;

    var dl = $("dr-facts");
    dl.innerHTML = "";
    fact(dl, "מבקש", m.who.name, m.who.full);
    fact(dl, "יחידה", m.who.unit);
    fact(dl, "משתמש", r.account);
    fact(dl, "נפתחה", fmtDateTime(m.created));
    fact(dl, m.closed ? "ימים שהייתה פתוחה" : "ימים פתוחים", m.created ? String(m.days) : "");
    if (m.closed && m.ended) fact(dl, m.cancelled ? "בוטלה" : "הושלמה", fmtDateTime(m.ended));
    if (r.updated) fact(dl, "עודכנה", fmtDateTime(parseTime(r.updated)) + (r.updatedBy ? " · " + r.updatedBy : ""));

    // What the sender filled in, which a manager may correct. The offices and topics offered
    // follow the domain, exactly as on the user side. A half-finished change (the domain was switched,
    // the office and topic are not chosen yet) is kept in state.draft until it can be saved whole.
    var c = classification(r);
    fillSelect($("dr-domain"), catalogChoices(cfg.domains, c.domain, "בחרו תחום"), c.domain);
    fillSelect($("dr-office"), catalogChoices(officesFor(c.domain), c.office, "בחרו משרד"), c.office);
    fillSelect($("dr-topic"), catalogChoices(topicsFor(c.domain), c.topic, "בחרו נושא"), c.topic);
    var hint = $("dr-class-hint");
    var pendingChange = !!(state.draft && state.draft.id === r.id && !(c.domain && c.office && c.topic));
    hint.hidden = !pendingChange;
    hint.className = "hint wide" + (pendingChange ? " is-warn" : "");
    if (pendingChange) hint.textContent = "התחום הוחלף. בחרו משרד ונושא של התחום החדש, והשינוי יישמר.";
    setIdle($("dr-text"), r.text || "");
    var orig = $("dr-orig");
    orig.hidden = !(r.originalText && r.originalText !== r.text);
    if (!orig.hidden) orig.textContent = "הנוסח המקורי של המבקש: " + r.originalText;

    var note = $("dr-cancelled");
    note.hidden = !m.cancelled;
    if (m.cancelled) note.textContent = "הבקשה בוטלה על ידי המבקש" + (m.ended ? " ב-" + fmtDate(m.ended) : "") + ". אי אפשר לשנות אותה.";

    var statuses = statusChoices();
    if (m.cancelled) statuses.push({ value: m.status, label: m.status });
    else if (!statusByName[m.status]) statuses.push({ value: m.status, label: m.status });
    fillSelect($("dr-status"), statuses, m.status);
    fillSelect($("dr-priority"), [{ value: "", label: "לא נקבעה" }].concat(cfg.priorities.map(function (p) { return { value: p.name, label: p.name }; })), m.prio);
    setIdle($("dr-eta"), r.eta || "");
    setIdle($("dr-assignee"), r.assignee || "");
    setIdle($("dr-note"), r.managerNote || "");
    ["dr-domain", "dr-office", "dr-topic", "dr-text", "dr-status", "dr-priority", "dr-eta", "dr-assignee", "dr-note", "dr-me"].forEach(function (id) { $(id).disabled = m.cancelled; });

    var log = $("dr-log");
    log.innerHTML = "";
    var entries = Array.isArray(r.log) ? r.log.slice().reverse() : [];
    entries.forEach(function (e) {
      var li = el("li");
      li.appendChild(el("b", "", e.text || ""));
      li.appendChild(el("span", "", fmtDateTime(parseTime(e.at)) + (e.by ? " · " + e.by : "")));
      if (e.account) li.title = e.account;
      log.appendChild(li);
    });
    var open = el("li", "is-first");
    open.appendChild(el("b", "", "הבקשה נפתחה"));
    open.appendChild(el("span", "", fmtDateTime(m.created) + " · " + m.who.name));
    log.appendChild(open);
  }

  var lastFocus = null;
  function openDrawer(id) {
    closePop();
    lastFocus = document.activeElement;
    state.openId = id;
    state.draft = null;
    fillDrawer();
    if (!state.openId) return;
    $("scrim").hidden = false;
    $("drawer").hidden = false;
    $("dr-close").focus();
  }
  function closeDrawer() {
    state.openId = "";
    state.draft = null;
    $("drawer").hidden = true;
    $("scrim").hidden = true;
    if (lastFocus && lastFocus.focus && document.body.contains(lastFocus)) lastFocus.focus();
    lastFocus = null;
  }

  // A change to the domain, office or topic. The three belong together (the offices and topics are the
  // ones of the domain), so they are saved together, as soon as all three are chosen.
  function changeClassification(field, value) {
    var m = byId(state.openId);
    if (!m || m.cancelled) return;
    var id = m.r.id, c = classification(m.r);
    c[field] = value;
    if (field === "domain") {
      if (c.office && officesFor(c.domain).indexOf(c.office) < 0) c.office = "";
      if (c.topic && topicsFor(c.domain).indexOf(c.topic) < 0) c.topic = "";
    }
    state.draft = { id: id, domain: c.domain, office: c.office, topic: c.topic };
    if (!(c.domain && c.office && c.topic)) { fillDrawer(); return; }
    apply(id, { domain: c.domain, office: c.office, topic: c.topic }).then(function () {
      if (state.draft && state.draft.id === id) state.draft = null;
      if (state.openId === id) fillDrawer();
    });
  }

  function wireDrawer() {
    $("dr-close").addEventListener("click", closeDrawer);
    $("scrim").addEventListener("click", closeDrawer);
    $("dr-delete").addEventListener("click", function () {
      if (state.openId) removeRequest(state.openId);
    });
    $("dr-domain").addEventListener("change", function () { changeClassification("domain", this.value); });
    $("dr-office").addEventListener("change", function () { changeClassification("office", this.value); });
    $("dr-topic").addEventListener("change", function () { changeClassification("topic", this.value); });
    $("dr-text").addEventListener("change", function () {
      var id = state.openId;
      apply(id, { text: this.value }).then(function () { if (state.openId === id) fillDrawer(); });
    });
    $("dr-status").addEventListener("change", function () { apply(state.openId, { status: this.value }); });
    $("dr-priority").addEventListener("change", function () { apply(state.openId, { priority: this.value }); });
    $("dr-eta").addEventListener("change", function () { apply(state.openId, { eta: this.value }); });
    $("dr-assignee").addEventListener("change", function () { apply(state.openId, { assignee: this.value }); });
    $("dr-note").addEventListener("change", function () { apply(state.openId, { managerNote: this.value }); });
    $("dr-me").addEventListener("click", function () {
      var name = actor().by;
      $("dr-assignee").value = name;
      apply(state.openId, { assignee: name });
    });
  }

  // ---- Export --------------------------------------------------------------------------------------
  function csvCell(v) {
    var s = v == null ? "" : String(v);
    if (/^[=+\-@\t\r]/.test(s)) s = "'" + s;          // a cell must never run as a formula in Excel
    return '"' + s.replace(/"/g, '""') + '"';
  }
  function exportCsv() {
    var list = all.filter(inView).filter(matches);
    sortModels(list);
    var head = ["מספר", "מבקש", "משתמש", "תחום", "משרד", "נושא", "תוכן הבקשה", "תאריך פתיחה", "דחיפות", "סטטוס", "תאריך סיום משוער", "ימים פתוחים", "מטפל", "הערת מנהל"];
    var lines = [head.map(csvCell).join(",")];
    list.forEach(function (m) {
      var r = m.r;
      lines.push([m.num, m.who.full, r.account, r.domain, r.office, r.topic, r.text, fmtDate(m.created), m.prio, m.status,
        m.eta ? fmtDate(m.eta) : "", m.days, r.assignee, r.managerNote].map(csvCell).join(","));
    });
    var blob = new Blob(["\ufeff" + lines.join("\r\n")], { type: "text/csv;charset=utf-8" });
    var a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = "פניות-לוגיסטיות-" + new Date().getFullYear() + two(new Date().getMonth() + 1) + two(new Date().getDate()) + ".csv";
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(function () { URL.revokeObjectURL(a.href); }, 2000);
  }

  // ---- Events --------------------------------------------------------------------------------------
  function wire() {
    $("nav").addEventListener("click", function (e) {
      var b = e.target.closest("[data-view]");
      if (!b) return;
      state.view = b.getAttribute("data-view");
      if (state.view === "catalog" && state.openId) closeDrawer();
      state.sort = null;
      state.shown = pageSize();
      closePop();
      render();
    });

    var typing = 0;
    $("q").addEventListener("input", function () {
      clearTimeout(typing);
      var v = this.value;
      typing = setTimeout(function () { state.q = v.trim(); state.shown = pageSize(); render(); }, 120);
    });

    $("more").addEventListener("click", function () { state.shown += pageSize(); render(); });
    $("export-btn").addEventListener("click", exportCsv);
    $("banner-retry").addEventListener("click", function () { bridge.retry().then(render); });

    var rows = $("rows");
    rows.addEventListener("click", function (e) {
      var tr = e.target.closest("tr");
      if (!tr) return;
      var id = tr.getAttribute("data-id");
      var act = e.target.closest("[data-act]");
      var m = byId(id);
      if (!m) return;
      if (act) {
        if (act.disabled) return;
        var kind = act.getAttribute("data-act");
        if (kind === "status") choices(act, statusChoices(), m.status, function (v) { apply(id, { status: v }); });
        else if (kind === "prio") choices(act, priorityChoices(), m.prio, function (v) { apply(id, { priority: v }); });
        else if (kind === "eta") datePop(act, id, m.r.eta || "");
        else if (kind === "menu") rowMenu(act, id);
        return;
      }
      openDrawer(id);
    });
    rows.addEventListener("keydown", function (e) {
      if (e.key === "Enter" && e.target.tagName === "TR") openDrawer(e.target.getAttribute("data-id"));
    });

    document.addEventListener("mousedown", function (e) {
      if (!popOpen()) return;
      var box = $("pop");
      if (box.contains(e.target) || (pop.anchor && pop.anchor.contains(e.target))) return;
      closePop();
    });
    document.addEventListener("keydown", function (e) {
      if (e.key !== "Escape") return;
      if (popOpen()) closePop();
      else if (state.openId) closeDrawer();
    });
    $("table-wrap").addEventListener("scroll", closePop);
    window.addEventListener("resize", closePop);

    wireDrawer();
  }

  // ---- Start ---------------------------------------------------------------------------------------
  function start() {
    document.title = cfg.appName;
    // Inside the Matrix the frame above already shows who is signed in and the date.
    var framed = false;
    try { framed = window.self !== window.top; } catch (e) { framed = true; }
    if (framed) document.documentElement.classList.add("is-framed");
    var v = document.querySelector('meta[name="matrix-version"]');
    $("ver").textContent = v ? "גרסה " + v.getAttribute("content") : "";
    showToday();
    window.liCatalog.init({ toast: toast, actor: function () { return actor().by; }, changed: scheduleRender });
    wire();
    renderHead();
    render();

    bridge.onChange(scheduleRender);
    bridge.onState(function () { scheduleRender(); });

    window.liIdentity().then(function (who) {
      state.me = who;
      showWho();
    });
    bridge.start().then(function () { render(); });

    // The day changes while the page stays open: "ימים פתוחים" and "באיחור" follow it.
    setInterval(function () {
      if (dayStart(new Date()).getTime() !== today.getTime()) { showToday(); scheduleRender(); }
    }, 60 * 1000);
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
