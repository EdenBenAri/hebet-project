/*
 * catalog.js - "תחומים ומשרדים": the domains and the offices of each domain, as the user side offers them.
 *
 * What a manager saves here is one key of the shared data, "li-catalog":
 *     { domains: ["תחום", ...], offices: { "תחום": ["משרד", ...] }, updated, updatedBy }
 * The user side reads it when its home screen opens and uses it instead of the lists in config.js;
 * this side (the drawer of a request) uses it too. Until someone saves, config.js applies.
 *
 * Renaming a domain or an office also renames it in the requests already sent, in the same write, so
 * the table's filters keep showing one name. Deleting one leaves the requests that used it as they are.
 *
 *   liCatalog.sync()     copies the saved lists into window.LI_CONFIG (config.js's own when none saved)
 *   liCatalog.render()   draws the editor into #catalog-view
 */
(function () {
  "use strict";

  var cfg = window.LI_CONFIG;
  var bridge = window.liBridge;
  var NAME_MAX = 60;

  // config.js as it was loaded: what applies while nothing is saved.
  var defaults = {
    domains: (cfg.domains || []).slice(),
    defaultOffices: (cfg.defaultOffices || []).slice(),
    officesByDomain: JSON.parse(JSON.stringify(cfg.officesByDomain || {}))
  };

  function strings(list) {
    return (Array.isArray(list) ? list : []).map(function (v) { return String(v == null ? "" : v).trim(); }).filter(Boolean);
  }

  // ---- The lists in effect -------------------------------------------------------------------
  function sync() {
    var c = bridge.catalog();
    var domains = c ? strings(c.domains) : [];
    if (!domains.length) {
      cfg.domains = defaults.domains.slice();
      cfg.officesByDomain = JSON.parse(JSON.stringify(defaults.officesByDomain));
      return;
    }
    var offices = {};
    domains.forEach(function (d) {
      var own = c.offices && Array.isArray(c.offices[d]) ? strings(c.offices[d]) : [];
      if (own.length) offices[d] = own;
    });
    cfg.domains = domains;
    cfg.officesByDomain = offices;
  }

  function officesOf(domain) {
    var own = cfg.officesByDomain && cfg.officesByDomain[domain];
    return Array.isArray(own) && own.length ? own : cfg.defaultOffices;
  }

  // ---- The draft -----------------------------------------------------------------------------
  // [{ orig: the saved name or null for a new one, name, offices: [{ orig, name }] }]
  var draft = [];
  var seededFrom = null;      // the saved text the draft started from (the base of a save)
  var seededSig = "";
  var saving = false;

  function seed() {
    seededFrom = bridge.catalogText();
    draft = cfg.domains.map(function (d) {
      return { orig: d, name: d, offices: officesOf(d).map(function (o) { return { orig: o, name: o }; }) };
    });
    seededSig = signature();
  }
  function signature() {
    return JSON.stringify(draft.map(function (d) {
      return [d.orig, d.name, d.offices.map(function (o) { return [o.orig, o.name]; })];
    }));
  }
  function dirty() { return signature() !== seededSig; }

  function requestsOf(domain) {
    var n = 0;
    bridge.all().forEach(function (r) { if (r.domain === domain) n++; });
    return n;
  }

  // ---- Checking and saving -------------------------------------------------------------------
  function problem() {
    if (!draft.length) return "צריך להשאיר לפחות תחום אחד.";
    var seen = {};
    for (var i = 0; i < draft.length; i++) {
      var d = draft[i], name = d.name.trim();
      if (!name) return "יש תחום בלי שם.";
      if (name.length > NAME_MAX) return "שם התחום \"" + name.slice(0, 20) + "…\" ארוך מדי (עד " + NAME_MAX + " תווים).";
      if (seen[name]) return "התחום \"" + name + "\" מופיע פעמיים.";
      seen[name] = true;
      if (!d.offices.length) return "לתחום \"" + name + "\" אין משרדים. הוסיפו לפחות משרד אחד.";
      var inDomain = {};
      for (var j = 0; j < d.offices.length; j++) {
        var office = d.offices[j].name.trim();
        if (!office) return "בתחום \"" + name + "\" יש משרד בלי שם.";
        if (office.length > NAME_MAX) return "שם המשרד \"" + office.slice(0, 20) + "…\" ארוך מדי (עד " + NAME_MAX + " תווים).";
        if (inDomain[office]) return "בתחום \"" + name + "\" המשרד \"" + office + "\" מופיע פעמיים.";
        inDomain[office] = true;
      }
    }
    return "";
  }

  function build(actor) {
    var catalog = { domains: [], offices: {}, updated: new Date().toISOString(), updatedBy: actor };
    var renames = { domains: {}, offices: {} };
    draft.forEach(function (d) {
      var name = d.name.trim();
      catalog.domains.push(name);
      catalog.offices[name] = d.offices.map(function (o) { return o.name.trim(); });
      if (d.orig !== null && d.orig !== name) renames.domains[d.orig] = name;
      if (d.orig !== null) {
        d.offices.forEach(function (o) {
          var on = o.name.trim();
          if (o.orig !== null && o.orig !== on) {
            if (!renames.offices[d.orig]) renames.offices[d.orig] = {};
            renames.offices[d.orig][o.orig] = on;
          }
        });
      }
    });
    return { catalog: catalog, renames: renames };
  }

  var hooks = { toast: function () {}, actor: function () { return ""; } };

  function save() {
    if (saving || !dirty()) return;
    var why = problem();
    if (why) { hooks.toast(why, "bad"); return; }
    var built = build(hooks.actor());
    saving = true;
    draw();
    bridge.saveCatalog(built.catalog, built.renames, seededFrom).then(function (res) {
      saving = false;
      if (res.saved) {
        sync();
        seed();
        hooks.toast(res.moved ? "נשמר. " + (res.moved === 1 ? "עודכנה בקשה קיימת אחת." : "עודכנו " + res.moved + " בקשות קיימות.") : "נשמר");
      } else if (res.stale) {
        sync(); seed();
        hooks.toast("מישהו אחר עדכן את התחומים והמשרדים בינתיים. הרשימה רועננה, ואפשר לערוך שוב.", "bad");
      }
      draw();
      if (hooks.changed) hooks.changed();
    }, function (err) {
      saving = false;
      var code = err && err.code;
      hooks.toast(code === "conflict" ? "מישהו אחר שמר באותו רגע. נסו שוב."
        : code === "denied" ? "אין הרשאה לשמור שינויים."
        : "השינוי לא נשמר. בדקו את החיבור ונסו שוב.", "bad");
      draw();
    });
  }

  function cancel() {
    if (saving) return;
    sync(); seed(); draw();
  }

  // ---- Drawing -------------------------------------------------------------------------------
  function el(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }
  function button(cls, text, act, di, oi, label) {
    var b = el("button", cls, text);
    b.type = "button";
    b.setAttribute("data-act", act);
    if (di != null) b.setAttribute("data-d", di);
    if (oi != null) b.setAttribute("data-o", oi);
    if (label) { b.setAttribute("aria-label", label); b.title = label; }
    return b;
  }
  function input(cls, value, di, oi, label, placeholder) {
    var i = el("input", cls);
    i.type = "text";
    i.value = value;
    i.maxLength = NAME_MAX;
    i.autocomplete = "off";
    i.spellcheck = false;
    i.setAttribute("aria-label", label);
    if (placeholder) i.placeholder = placeholder;
    if (di != null) i.setAttribute("data-d", di);
    if (oi != null) i.setAttribute("data-o", oi);
    return i;
  }

  var root = null, bar = null, list = null;

  function frame() {
    if (root) return;
    root = document.getElementById("catalog-view");
    root.innerHTML = "";
    var head = el("div", "cat-head");
    head.appendChild(el("h1", "title", "תחומים ומשרדים"));
    head.appendChild(el("p", "cat-sub", "הרשימות שהמשתמשים רואים כשהם שולחים פנייה. שינוי שם מתעדכן גם בבקשות שכבר נשלחו; מחיקה לא נוגעת בבקשות קיימות. השינויים נכנסים לתוקף ברגע השמירה, ומשתמש שהמסך אצלו פתוח יראה אותם כשיפתח אותו מחדש."));
    root.appendChild(head);
    list = el("div", "cat-list");
    list.id = "cat-list";
    root.appendChild(list);
    root.appendChild(button("ghost-btn cat-add-domain", "+ הוספת תחום", "add-domain"));
    bar = el("div", "cat-bar");
    root.appendChild(bar);

    root.addEventListener("click", onClick);
    root.addEventListener("input", onInput);
    root.addEventListener("keydown", onKey);
  }

  function drawBar() {
    var isDirty = dirty(), live = bridge.info().state === "live";
    bar.innerHTML = "";
    var msg = el("span", "cat-msg");
    if (!live) msg.textContent = "אין חיבור תקין לנתונים. אי אפשר לשמור כרגע.";
    else if (isDirty) msg.textContent = "יש שינויים שלא נשמרו.";
    bar.classList.toggle("is-dirty", isDirty);
    bar.appendChild(msg);
    var cancelBtn = button("ghost-btn", "ביטול שינויים", "cancel");
    cancelBtn.disabled = !isDirty || saving;
    var saveBtn = button("primary-btn", saving ? "שומר…" : "שמירה", "save");
    saveBtn.disabled = !isDirty || saving || !live;
    bar.appendChild(cancelBtn);
    bar.appendChild(saveBtn);
  }

  function draw() {
    frame();
    var focus = document.activeElement, keep = null;
    if (focus && root.contains(focus) && focus.getAttribute) {
      keep = { act: focus.getAttribute("data-act"), cls: focus.className, d: focus.getAttribute("data-d"), o: focus.getAttribute("data-o") };
    }
    list.innerHTML = "";
    draft.forEach(function (d, di) {
      var card = el("article", "cat-card");
      var head = el("header", "cat-card-head");
      head.appendChild(input("cat-name", d.name, di, null, "שם התחום", "שם התחום"));
      var count = d.orig !== null ? requestsOf(d.orig) : 0;
      if (count) head.appendChild(el("small", "cat-count", count + (count === 1 ? " בקשה" : " בקשות")));
      var tools = el("div", "cat-tools");
      var up = button("icon-btn", "↑", "up", di, null, "העלאת התחום למעלה");
      var down = button("icon-btn", "↓", "down", di, null, "הורדת התחום למטה");
      up.disabled = di === 0; down.disabled = di === draft.length - 1;
      tools.appendChild(up); tools.appendChild(down);
      tools.appendChild(button("icon-btn is-danger", "מחיקת תחום", "del-domain", di, null, "מחיקת התחום"));
      head.appendChild(tools);
      card.appendChild(head);

      var offices = el("div", "cat-offices");
      offices.appendChild(el("span", "cat-label", "משרדים"));
      var pills = el("div", "cat-pills");
      d.offices.forEach(function (o, oi) {
        var pill = el("span", "cat-pill");
        pill.appendChild(input("cat-office", o.name, di, oi, "שם המשרד"));
        pill.appendChild(button("cat-x", "×", "del-office", di, oi, "מחיקת המשרד"));
        pills.appendChild(pill);
      });
      offices.appendChild(pills);
      var add = el("div", "cat-add");
      add.appendChild(input("cat-new", "", di, null, "משרד חדש", "משרד חדש"));
      add.appendChild(button("ghost-btn", "הוספה", "add-office", di));
      offices.appendChild(add);
      card.appendChild(offices);
      list.appendChild(card);
    });
    if (!draft.length) list.appendChild(el("p", "empty", "אין תחומים. הוסיפו תחום כדי שהמשתמשים יוכלו לשלוח פניות."));
    drawBar();

    // The same control stays under the cursor after a redraw.
    if (keep) {
      var sel = keep.act ? '[data-act="' + keep.act + '"]' : "." + String(keep.cls).split(" ")[0];
      if (keep.d != null) sel += '[data-d="' + keep.d + '"]';
      if (keep.o != null) sel += '[data-o="' + keep.o + '"]';
      var again = root.querySelector(sel);
      if (again && !again.disabled) again.focus();
    }
  }

  function onInput(e) {
    var t = e.target;
    if (t.tagName !== "INPUT") return;
    var di = t.getAttribute("data-d"), oi = t.getAttribute("data-o");
    if (t.classList.contains("cat-name") && draft[di]) draft[di].name = t.value;
    else if (t.classList.contains("cat-office") && draft[di] && draft[di].offices[oi]) draft[di].offices[oi].name = t.value;
    else return;
    drawBar();
  }

  function addOffice(di) {
    var box = root.querySelector('.cat-new[data-d="' + di + '"]');
    var name = box ? box.value.trim() : "";
    if (!name) { if (box) box.focus(); return; }
    var d = draft[di];
    if (d.offices.some(function (o) { return o.name.trim() === name; })) { hooks.toast("המשרד \"" + name + "\" כבר קיים בתחום הזה.", "bad"); box.focus(); return; }
    d.offices.push({ orig: null, name: name });
    draw();
    var next = root.querySelector('.cat-new[data-d="' + di + '"]');
    if (next) next.focus();
  }

  function onClick(e) {
    var b = e.target.closest("[data-act]");
    if (!b || b.disabled || saving) return;
    var act = b.getAttribute("data-act");
    var di = Number(b.getAttribute("data-d")), oi = Number(b.getAttribute("data-o"));
    if (act === "save") { save(); return; }
    if (act === "cancel") { cancel(); return; }
    if (act === "add-domain") {
      draft.push({ orig: null, name: "", offices: defaults.defaultOffices.map(function (o) { return { orig: null, name: o }; }) });
      draw();
      var names = root.querySelectorAll(".cat-name");
      if (names.length) names[names.length - 1].focus();
      return;
    }
    if (act === "add-office") { addOffice(di); return; }
    if (act === "del-office") { draft[di].offices.splice(oi, 1); draw(); return; }
    if (act === "del-domain") { draft.splice(di, 1); draw(); return; }
    if (act === "up" && di > 0) { draft.splice(di - 1, 0, draft.splice(di, 1)[0]); draw(); return; }
    if (act === "down" && di < draft.length - 1) { draft.splice(di + 1, 0, draft.splice(di, 1)[0]); draw(); return; }
  }

  function onKey(e) {
    if (e.key !== "Enter") return;
    var t = e.target;
    if (t.classList && t.classList.contains("cat-new")) { e.preventDefault(); addOffice(Number(t.getAttribute("data-d"))); }
    else if (t.tagName === "INPUT") { e.preventDefault(); t.blur(); }
  }

  // ---- Public --------------------------------------------------------------------------------
  window.liCatalog = {
    sync: sync,
    init: function (h) { hooks.toast = h.toast || hooks.toast; hooks.actor = h.actor || hooks.actor; hooks.changed = h.changed; },
    // Called whenever the data changed while this tab is showing.
    render: function () {
      // An editor nobody has touched follows what is saved; one with changes keeps them.
      if (!saving && (seededFrom === null || (!dirty() && seededFrom !== bridge.catalogText()))) seed();
      // Not underneath someone who is typing a name.
      var a = document.activeElement;
      if (root && a && a.tagName === "INPUT" && root.contains(a)) { drawBar(); return; }
      draw();
    }
  };
})();
