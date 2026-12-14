/*
 * app.js - the home screen: greeting, then תחום -> משרד -> נושא.
 */
(function () {
  "use strict";

  var cfg = window.LI_CONFIG;
  var $ = function (id) { return document.getElementById(id); };

  var state = { user: null, domain: "", office: "", topic: "" };

  // ---- Date and greeting ------------------------------------------------------
  // 06:00-11:59 בוקר טוב, 12:00-17:59 צהריים טובים, 18:00-05:59 ערב טוב.
  function greetingFor(hour) {
    if (hour >= 6 && hour < 12) return "בוקר טוב";
    if (hour >= 12 && hour < 18) return "צהריים טובים";
    return "ערב טוב";
  }

  // Always from the clock of the user's own computer (new Date() is local time).
  var DAYS = ["יום ראשון", "יום שני", "יום שלישי", "יום רביעי", "יום חמישי", "יום שישי", "שבת"];

  function showToday() {
    var now = new Date();
    $("today-day").textContent = DAYS[now.getDay()];
    $("today-date").textContent = now.getDate() + "." + (now.getMonth() + 1) + "." + now.getFullYear();
    $("today-date").setAttribute("datetime", now.getFullYear() + "-" + (now.getMonth() + 1) + "-" + now.getDate());
  }

  // Day, date and greeting stay right while the page is left open: checked every
  // 20 seconds, exactly at midnight, and whenever the user returns to the page
  // (after sleep, or after the computer's clock was changed).
  function refreshClock() { showToday(); showGreeting(); }
  function scheduleMidnight() {
    var now = new Date();
    var next = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 0, 0, 1);
    setTimeout(function () { refreshClock(); scheduleMidnight(); }, Math.max(1000, next - now));
  }
  function watchClock() {
    setInterval(refreshClock, 20 * 1000);
    scheduleMidnight();
    document.addEventListener("visibilitychange", function () { if (!document.hidden) refreshClock(); });
    window.addEventListener("focus", refreshClock);
  }

  function showGreeting() {
    var hello = greetingFor(new Date().getHours());
    var first = state.user && state.user.first;
    $("greeting").textContent = hello + (first ? " " + first : "") + ", איך אפשר לסייע?";
    if (state.user && state.user.full) $("greeting").title = "מחובר בתור " + state.user.full;
  }

  // ---- Building the controls ----------------------------------------------------
  function fillSelect(select, items) {
    select.innerHTML = "";
    var blank = document.createElement("option");
    blank.value = "";
    blank.textContent = "-ריק-";
    select.appendChild(blank);
    items.forEach(function (text) {
      var opt = document.createElement("option");
      opt.value = text;
      opt.textContent = text;
      select.appendChild(opt);
    });
  }

  function markFilled(select) {
    select.closest(".field").classList.toggle("is-filled", !!select.value);
  }

  function officesFor(domain) {
    var own = cfg.officesByDomain && cfg.officesByDomain[domain];
    return Array.isArray(own) && own.length ? own : cfg.defaultOffices;
  }

  function topicsFor(domain) {
    var own = cfg.topicsByDomain && cfg.topicsByDomain[domain];
    return Array.isArray(own) && own.length ? own : cfg.topics;
  }

  function renderOffices() {
    var box = $("offices");
    box.innerHTML = "";
    officesFor(state.domain).forEach(function (name) {
      var chip = document.createElement("button");
      chip.type = "button";
      chip.className = "chip";
      chip.textContent = name;
      chip.setAttribute("role", "radio");
      chip.setAttribute("aria-checked", "false");
      chip.addEventListener("click", function () { chooseOffice(name); });
      box.appendChild(chip);
    });
  }

  function reveal(el, show) {
    if (show && el.hidden) {
      el.hidden = false;
      el.classList.remove("is-in");
      void el.offsetWidth;
      el.classList.add("is-in");
    } else if (!show) {
      el.hidden = true;
    }
  }

  // ---- The flow --------------------------------------------------------------------
  function chooseDomain(domain) {
    state.domain = domain;
    state.office = "";
    state.topic = "";
    // The topics follow the domain, like the offices.
    fillSelect($("topic"), topicsFor(domain));
    markFilled($("topic"));
    if (domain) renderOffices();
    reveal($("step-office"), !!domain);
    reveal($("step-topic"), false);
    reveal($("step-request"), false);
  }

  function chooseOffice(office) {
    state.office = office;
    Array.prototype.forEach.call($("offices").children, function (chip) {
      var on = chip.textContent === office;
      chip.classList.toggle("is-selected", on);
      chip.setAttribute("aria-checked", on ? "true" : "false");
    });
    reveal($("step-topic"), true);
    showRequestStep();
  }

  function chooseTopic(topic) {
    state.topic = topic;
    showRequestStep();
  }

  function showRequestStep() {
    var ready = !!(state.domain && state.office && state.topic);
    reveal($("step-request"), ready);
    if (ready) showError("");
  }

  function showError(text) {
    $("form-error").textContent = text;
    $("form-error").hidden = !text;
  }

  // ---- Sending -----------------------------------------------------------------------
  // Best-effort: email the requester + the system's local managers via Outlook.
  // Never blocks or fails the saved request (no address / no Outlook / offline AD).
  function notifyRequest(req, who) {
    if (!window.matrixStorage || !window.matrixStorage.system) return;
    var system = window.matrixStorage.system;
    var base = location.origin + location.pathname + location.search;
    var payload = {
      system: system,
      number: req.number,
      account: req.account || "",
      name: req.name || "",
      first: (who && who.first) || "",
      email: (who && who.email) || "",
      domain: req.domain || "",
      office: req.office || "",
      topic: req.topic || "",
      text: req.text || "",
      link: base + "#my-requests",
      managerLink: location.origin + "/api/manager-side/" + encodeURIComponent(system)
    };
    try {
      fetch("/api/notify-managers", {
        method: "POST",
        headers: { "Content-Type": "application/json; charset=utf-8" },
        credentials: "same-origin",
        body: JSON.stringify(payload)
      }).catch(function () {});
    } catch (e) {}
  }

  function send(e) {
    e.preventDefault();
    var text = $("request-text").value.trim();
    if (!state.domain || !state.office || !state.topic) { showError("יש לבחור תחום, משרד ונושא."); return; }
    if (!text) { showError("יש לכתוב את הבקשה לפני השליחה."); $("request-text").focus(); return; }
    $("send-btn").disabled = true;
    // Wait until we know who is sending, so the request is listed under "הפניות שלי" of that account.
    window.liIdentity().then(function (who) {
      state.user = who;
      var saved = window.liStore.addRequest({
        account: who.account,
        name: who.full,
        domain: state.domain,
        office: state.office,
        topic: state.topic,
        text: text
      });
      $("send-btn").disabled = false;
      if (!saved) { showError("לא הצלחנו לשמור את הבקשה. נסו שוב."); return; }
      notifyRequest(saved, who);
      resetForm();
      showView("sent");
      $("sent-title").focus();
      showToast("נוספה משימה בהצלחה");
    });
  }

  function resetForm() {
    $("domain").value = "";
    markFilled($("domain"));
    $("request-text").value = "";
    showError("");
    chooseDomain("");
  }

  // ---- "הפניות שלי": the list view ------------------------------------------------
  // The card switches between the new-request form and the user's requests.
  // The address ends in #my-requests on the list, so the browser's Back button returns to the form.
  function formatDate(value) {
    var d = new Date(value);
    if (isNaN(d.getTime())) return "";
    return d.getDate() + "/" + (d.getMonth() + 1) + "/" + d.getFullYear();
  }

  function cell(row, text, cls) {
    var td = document.createElement("td");
    td.className = cls;
    td.textContent = text == null ? "" : String(text);
    row.appendChild(td);
    return td;
  }

  function renderRequests() {
    var rows = $("req-rows");
    rows.innerHTML = "";
    // Until the account is known the list waits (it is drawn again once it is).
    if (!state.user || loading) { $("req-empty").hidden = true; return; }
    var mine = window.liStore.requestsOf(state.user.account).filter(function (r) { return !r.cancelled; });
    // The numbers restart at 1 and follow the requests that are open right now
    // (oldest = 1), so cancelling a request renumbers the rest. Only the display changes.
    mine.sort(function (a, b) { return String(a.created || "").localeCompare(String(b.created || "")); });
    mine.forEach(function (r, i) { r.number = i + 1; });
    // Newest first.
    mine.slice().reverse().forEach(function (r) {
      var tr = document.createElement("tr");
      tr.title = [r.domain, r.office].filter(Boolean).join(" · ");
      var num = cell(tr, "", "col-num");
      var n = document.createElement("span");
      n.className = "num";
      n.textContent = r.number;
      num.appendChild(n);
      // "בטל" appears on the right of the row when the mouse is over it.
      var cancel = document.createElement("button");
      cancel.type = "button";
      cancel.className = "cancel-btn";
      cancel.textContent = "בטל";
      cancel.setAttribute("aria-label", "ביטול בקשה מספר " + r.number);
      cancel.addEventListener("click", function () { cancelRequest(r); });
      num.appendChild(cancel);
      cell(tr, formatDate(r.created), "col-date");
      cell(tr, r.text, "col-text");
      cell(tr, r.topic, "col-topic");
      cell(tr, r.status || "טרם התחיל", "col-status");
      rows.appendChild(tr);
    });
    $("req-empty").hidden = mine.length > 0;
  }

  // Deleting: the request is marked cancelled (kept in the data, so nothing is lost - the manager
  // side still sees it) and leaves the list at once. Then the list shows "טוען נתונים..." for a
  // moment, is drawn again, and the message "הבקשה נמחקה" pops up.
  var LOADING_MS = 1000;
  var loading = false;
  function cancelRequest(r) {
    if (loading) return;
    if (!window.liStore.cancelRequest(r.id)) return;
    loading = true;
    $("req-rows").innerHTML = "";
    $("req-empty").hidden = true;
    $("req-loading").hidden = false;
    setTimeout(function () {
      loading = false;
      $("req-loading").hidden = true;
      renderRequests();
      showToast("הבקשה נמחקה");
    }, LOADING_MS);
  }

  // ---- Pop-up message ------------------------------------------------------------------
  // White card in the bottom corner with a green check; it fades away by itself.
  var TOAST_MS = 3000;
  var toastTimer = 0;
  var toastOutTimer = 0;
  function showToast(text) {
    var box = $("toast");
    clearTimeout(toastTimer);
    clearTimeout(toastOutTimer);
    box.innerHTML = "";
    var span = document.createElement("span");
    span.textContent = text;
    box.appendChild(span);
    var icon = document.createElement("span");
    icon.className = "toast-icon";
    icon.setAttribute("aria-hidden", "true");
    icon.innerHTML = '<svg viewBox="0 0 12 12" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 6.4l2.3 2.3 4.7-5"></path></svg>';
    box.appendChild(icon);
    box.classList.remove("is-out");
    box.hidden = false;
    toastTimer = setTimeout(hideToast, TOAST_MS);
  }

  function hideToast() {
    var box = $("toast");
    clearTimeout(toastTimer);
    if (box.hidden) return;
    box.classList.add("is-out");
    toastOutTimer = setTimeout(function () { box.hidden = true; box.classList.remove("is-out"); }, 260);
  }
  // which: "form", "requests" or "sent".
  function showView(which) {
    var list = which === "requests";
    if (list) renderRequests();
    $("view-requests").hidden = !list;
    $("view-form").hidden = which !== "form";
    $("view-sent").hidden = which !== "sent";
    // Beside the card, the support picture gives way to the flying rocket once the request is sent.
    var sent = which === "sent";
    var art = $("side-art-img");
    $("side-art").classList.toggle("is-rocket", sent);
    if (sent) { art.src = "assets/img/RocketAnimation.svg"; art.width = 1024; art.height = 512; }
    else { art.src = "assets/img/support.webp"; art.width = 512; art.height = 512; }
    $("my-requests-btn").classList.toggle("is-back", list);
    $("my-requests-label").textContent = list ? "חזרה ליצירת בקשה" : "הפניות שלי";
  }

  function viewFromAddress() { showView(location.hash === "#my-requests" ? "requests" : "form"); }

  function toggleView() {
    try {
      if (location.hash === "#my-requests") {
        // Came here from the form: going back keeps the browser history tidy.
        if (history.length > 1 && history.state && history.state.liFromForm) history.back();
        else { history.replaceState(null, "", location.pathname + location.search); viewFromAddress(); }
      } else {
        history.pushState({ liFromForm: true }, "", "#my-requests");
        viewFromAddress();
      }
    } catch (e) {
      // A page opened straight from a file may refuse history changes: switch the view anyway.
      showView($("view-requests").hidden ? "requests" : "form");
    }
  }

  // The domains and offices a manager saved from the manager side ("תחומים ומשרדים") are kept in the
  // shared data under "li-catalog" and replace the lists of config.js. Nothing saved: config.js applies.
  function applySavedCatalog() {
    var c = null;
    try { c = JSON.parse(window.localStorage.getItem("li-catalog")); } catch (e) { c = null; }
    if (!c || !Array.isArray(c.domains)) return;
    var names = function (list) {
      return (Array.isArray(list) ? list : []).map(function (v) { return String(v == null ? "" : v).trim(); }).filter(Boolean);
    };
    var domains = names(c.domains);
    if (!domains.length) return;
    var offices = {};
    domains.forEach(function (d) {
      var own = c.offices && Array.isArray(c.offices[d]) ? names(c.offices[d]) : [];
      if (own.length) offices[d] = own;
    });
    cfg.domains = domains;
    cfg.officesByDomain = offices;
  }

  // ---- Start ---------------------------------------------------------------------------
  function start() {
    document.title = cfg.appName;
    applySavedCatalog();
    showToday();
    showGreeting();

    fillSelect($("domain"), cfg.domains);
    fillSelect($("topic"), topicsFor(""));

    $("domain").addEventListener("change", function () { markFilled(this); chooseDomain(this.value); });
    $("topic").addEventListener("change", function () { markFilled(this); chooseTopic(this.value); });
    $("flow").addEventListener("submit", send);
    $("request-text").addEventListener("input", function () { if (this.value.trim()) showError(""); });
    $("new-request-btn").addEventListener("click", function () { showView("form"); $("domain").focus(); });

    $("my-requests-btn").addEventListener("click", toggleView);
    window.addEventListener("popstate", viewFromAddress);
    window.addEventListener("hashchange", viewFromAddress);
    viewFromAddress();

    window.liIdentity().then(function (who) {
      state.user = who;
      showGreeting();
      if (!$("view-requests").hidden) renderRequests();   // the list depends on who is signed in
    });

    watchClock();
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
