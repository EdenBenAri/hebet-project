/*
 * identity.js - who is using the system.
 *
 * Inside the Matrix the local server knows the Windows account signed in to the
 * computer and its Active Directory display name (api/whoami). SharePoint shows
 * the same name, because it copies it from Active Directory, for example
 *   "עדן בן ארי - ז"י/חטיבה/מחלקה/יחידה/תפקיד"
 * When the page is opened from a SharePoint site instead, SharePoint is asked
 * (_api/web/currentuser). Either way the result has the same shape:
 *   { account, name, first, full, unit, email, source }
 *
 * window.liIdentity() resolves once (later calls reuse the answer). It never
 * rejects: with no answer at all it resolves to a guest.
 */
(function () {
  "use strict";

  var cfg = (window.LI_CONFIG && window.LI_CONFIG.identity) || {};
  var order = Array.isArray(cfg.order) && cfg.order.length ? cfg.order : ["matrix", "sharepoint"];
  var cached = null;

  function withTimeout(promise, ms) {
    return Promise.race([
      promise,
      new Promise(function (resolve) { setTimeout(function () { resolve(null); }, ms); })
    ]).catch(function () { return null; });
  }

  // "Name - unit/path" -> name and unit (the same split the Matrix server makes).
  function splitDisplayName(full) {
    full = String(full || "").replace(/\s+/g, " ").trim();
    var m = /^(.+?)\s+[-–—]\s+(.+)$/.exec(full);
    return m ? { name: m[1].trim(), unit: m[2].trim(), full: full } : { name: full, unit: "", full: full };
  }

  function firstName(name) {
    var first = String(name || "").trim().split(/\s+/)[0] || "";
    // A Windows user name such as "mitkan" or "s1234567" is not a first name.
    return /[֐-׿]/.test(first) || /^[A-Z][a-z]+$/.test(first) ? first : "";
  }

  function make(source, account, displayName, email) {
    var parts = splitDisplayName(displayName || account);
    return {
      source: source,
      account: String(account || ""),
      name: parts.name,
      full: parts.full,
      unit: parts.unit,
      first: firstName(parts.name),
      email: String(email || "")
    };
  }

  // ---- Matrix (local server) -------------------------------------------------
  function fromMatrix() {
    if (location.protocol !== "http:" && location.protocol !== "https:") return Promise.resolve(null);
    var place = (window.LI_CONFIG && window.LI_CONFIG.appName) || "";
    var url = "/api/whoami" + (place ? "?place=" + encodeURIComponent(place) : "");
    return withTimeout(fetch(url, { cache: "no-store", credentials: "same-origin" }).then(function (res) {
      if (!res.ok) return null;
      var type = res.headers.get("Content-Type") || "";
      if (type.indexOf("json") < 0) return null;
      return res.json();
    }).then(function (me) {
      if (!me || !me.account) return null;
      // Org mail from the Windows account: ARMY\s5309913 -> s5309913@army.idf.il
      var mail = "";
      var raw = String(me.account || "").trim();
      if (raw.indexOf("@") >= 0) mail = raw.toLowerCase();
      else {
        var user = raw.indexOf("\\") >= 0 ? raw.split("\\").pop() : raw;
        user = String(user || "").trim();
        if (user && /^[A-Za-z0-9._-]+$/.test(user)) mail = user.toLowerCase() + "@army.idf.il";
      }
      // The server already split "full" into name and unit.
      var who = make("matrix", me.account, me.full || me.name || me.user, mail);
      if (me.name) { who.name = me.name; who.first = firstName(me.name) || who.first; }
      if (me.unit) who.unit = me.unit;
      who.title = me.title || "";
      who.computer = me.computer || "";
      return who;
    }), 5000);
  }

  // ---- SharePoint -------------------------------------------------------------
  function sharePointSite() {
    var sp = cfg.sharePoint || {};
    if (sp.siteUrl) return String(sp.siteUrl).replace(/\/+$/, "");
    var ctx = window._spPageContextInfo;
    if (ctx && ctx.webAbsoluteUrl) return ctx.webAbsoluteUrl;
    // A page in a site library: https://host/sites/<name>/...
    var m = /^(\/(?:sites|teams)\/[^/]+)/i.exec(location.pathname);
    return m ? location.origin + m[1] : "";
  }

  function fromSharePoint() {
    var ctx = window._spPageContextInfo;
    if (ctx && ctx.userDisplayName) {
      return Promise.resolve(make("sharepoint", ctx.userLoginName || ctx.userEmail, ctx.userDisplayName, ctx.userEmail));
    }
    var site = sharePointSite();
    if (!site) return Promise.resolve(null);
    return withTimeout(fetch(site + "/_api/web/currentuser", {
      credentials: "include",
      cache: "no-store",
      headers: { Accept: "application/json;odata=verbose" }
    }).then(function (res) {
      return res.ok ? res.json() : null;
    }).then(function (json) {
      var u = json && (json.d || json);
      if (!u || !u.Title) return null;
      // LoginName looks like "i:0#.w|domain\user"; keep the account part.
      var login = String(u.LoginName || "").split("|").pop();
      return make("sharepoint", login, u.Title, u.Email);
    }), 6000);
  }

  var providers = { matrix: fromMatrix, sharepoint: fromSharePoint };

  function tryNext(i) {
    if (i >= order.length) return Promise.resolve(make("guest", "", "", ""));
    var fn = providers[order[i]];
    if (!fn) return tryNext(i + 1);
    return fn().then(function (who) { return who || tryNext(i + 1); }, function () { return tryNext(i + 1); });
  }

  window.liIdentity = function () {
    if (!cached) cached = tryNext(0);
    return cached;
  };
  window.liIdentity.splitDisplayName = splitDisplayName;
})();
