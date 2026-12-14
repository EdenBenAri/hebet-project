/*
 * bridge.js - the manager side's connection to the user side's requests.
 *
 * The requests are the user side's saved data: one key per request, "li-req:<id>", holding a JSON
 * record. Where that data lives depends on where this page runs:
 *
 *  matrix - the page is the "צד מנהל" of the user system's card (address /api/manager-side/<id>),
 *           or the user system can be found on the Matrix home screen by its title. The data is
 *           read and written through the Matrix's own storage API
 *               /api/systems/<id>/storage            GET: everything, PUT: replace (needs the revision)
 *               /api/systems/<id>/storage/revision   GET: only the revision (cheap, used for polling)
 *           which is exactly what the user side's matrix-storage.js uses. So both sides see the same
 *           file (Data\system-data\<id>), with the Matrix's revision check, backups and crash safety.
 *  local  - opened outside the Matrix (development, dev\serve.ps1): the browser's localStorage, which
 *           the user side shares when both pages are served from the same address.
 *
 * Everything above this file only sees window.liBridge. When the two systems later become one
 * system inside the Matrix, nothing here changes: the id in the address is simply the shared one.
 *
 * Writing is a transaction: the change is computed from the newest data, sent together with the
 * revision it was based on, and if someone else saved in between (the Matrix answers "stale"),
 * it is computed again from the newer data and retried. Two people never overwrite each other,
 * and a change to one request never touches another request.
 *
 *   liBridge.start()            -> Promise, resolves (never rejects) once the first load is done
 *   liBridge.all()              -> the requests, each with its id
 *   liBridge.update(id, fn)     -> Promise<boolean>. fn(record) changes the record; return false to skip
 *   liBridge.remove(id)         -> Promise<boolean>. deletes the request key for good
 *   liBridge.refresh()          -> Promise, reads the newest data now
 *   liBridge.onChange(fn)       -> fn() after the data changed (also for this page's own changes)
 *   liBridge.onState(fn)        -> fn() after the connection state changed
 *   liBridge.info()             -> { mode, state, detail, systemId }
 *       state: connecting | live | offline | denied | corrupt | missing
 */
(function () {
  "use strict";

  var cfg = window.LI_CONFIG || {};
  var PREFIX = "li-req:";
  // The domains and offices a manager saved from "תחומים ומשרדים". One key, read by the user side
  // when its home screen opens; it replaces the lists in config.js.
  var CATALOG_KEY = "li-catalog";

  var store = { revision: 0, keys: {} };   // the newest data this page knows
  var adapter = null;
  var state = "connecting", detail = "", mode = "", systemId = "";
  var version = 0, cache = null, cacheVersion = -1;
  var listeners = [], stateListeners = [];
  var pending = 0;                         // changes on their way
  var queue = Promise.resolve();
  var failures = 0, timer = 0;

  function coded(code, message) { var e = new Error(message || code); e.code = code; return e; }
  function copy(obj) { var out = {}; for (var k in obj) if (Object.prototype.hasOwnProperty.call(obj, k)) out[k] = obj[k]; return out; }
  function safe(fn) { try { fn(); } catch (e) { /* a listener must never break the data layer */ } }

  function setState(next, why) {
    if (next === state && (why || "") === detail) return;
    state = next; detail = why || "";
    stateListeners.forEach(function (fn) { safe(fn); });
  }
  function emit() {
    version++; cache = null;
    listeners.forEach(function (fn) { safe(fn); });
  }

  // ---- The Matrix --------------------------------------------------------------------
  // The text the Matrix stores. "<" and the two Unicode line separators are written as escapes:
  // the server refuses "<" and places the text inside a page, exactly as matrix-storage.js does.
  var LINE_SEP = new RegExp(String.fromCharCode(0x2028), "g");
  var PARA_SEP = new RegExp(String.fromCharCode(0x2029), "g");
  function storeText(keys, revision) {
    var body = JSON.stringify(keys).replace(/</g, "\\u003c").replace(LINE_SEP, "\\u2028").replace(PARA_SEP, "\\u2029");
    return '{"format":"matrix-storage","revision":' + revision + ',"saved":"' + new Date().toISOString() + '","keys":' + body + "}";
  }

  function networkError() { return coded("offline", "network"); }

  function matrixAdapter(id) {
    var api = "/api/systems/" + encodeURIComponent(id) + "/storage";

    function denied(res) { return res.status === 403 ? coded("denied", "no-access") : null; }

    return {
      mode: "matrix",
      systemId: id,
      load: function () {
        return fetch(api, { cache: "no-store" }).then(function (res) {
          if (res.status === 404) return { revision: 0, keys: {} };     // nothing saved yet
          var no = denied(res);
          if (no) throw no;
          if (!res.ok) {
            return res.json().then(function (j) { return j; }, function () { return {}; }).then(function (j) {
              throw coded(j && j.reason === "corrupt" ? "corrupt" : "offline", "load " + res.status);
            });
          }
          return res.json().then(function (j) {
            var keys = {};
            if (j && j.keys && typeof j.keys === "object") {
              Object.keys(j.keys).forEach(function (k) { if (typeof j.keys[k] === "string") keys[k] = j.keys[k]; });
            }
            return { revision: Number(j && j.revision) || 0, keys: keys };
          });
        }, function () { throw networkError(); });
      },
      token: function () {
        return fetch(api + "/revision", { cache: "no-store" }).then(function (res) {
          var no = denied(res);
          if (no) throw no;
          if (!res.ok) throw coded("offline", "revision " + res.status);
          return res.json();
        }, function () { throw networkError(); }).then(function (j) { return j && typeof j.revision === "number" ? j.revision : 0; });
      },
      // Resolves { ok, revision } or { stale } (someone else saved first).
      save: function (keys, base) {
        return fetch(api, {
          method: "PUT",
          headers: { "Content-Type": "application/json; charset=utf-8", "X-Base-Revision": String(base) },
          body: storeText(keys, base),
          cache: "no-store"
        }).then(function (res) {
          return res.text().then(function (text) { return { code: res.status, text: text }; }, function () { return { code: res.status, text: "" }; });
        }, function () { throw networkError(); }).then(function (r) {
          var info = null;
          try { info = JSON.parse(r.text); } catch (e) { info = null; }
          if (r.code === 200) return { ok: true, revision: info && typeof info.revision === "number" ? info.revision : base + 1 };
          if (r.code === 409) {
            if (info && info.reason === "corrupt") throw coded("corrupt", "corrupt");
            return { stale: true };
          }
          if (r.code === 403) throw coded("denied", "no-access");
          if (r.code === 413) throw coded("server", "too-large");
          throw coded("server", "save " + r.code);
        });
      }
    };
  }

  // ---- The browser (development) -----------------------------------------------------
  function localAdapter() {
    var ls = null;
    try { ls = window.localStorage; ls.getItem("li-probe"); } catch (e) { ls = null; }

    function read() {
      var out = {};
      if (!ls) return out;
      for (var i = 0; i < ls.length; i++) {
        var k = ls.key(i);
        if (k && (k.indexOf(PREFIX) === 0 || k === CATALOG_KEY)) out[k] = ls.getItem(k);
      }
      return out;
    }
    // A short fingerprint of the data, in the place of the Matrix's revision number.
    function sign(keys) {
      var names = Object.keys(keys).sort(), h = 0, n = 0;
      names.forEach(function (k) {
        var v = String(keys[k]);
        n += v.length;
        for (var i = 0; i < v.length; i++) h = (h * 31 + v.charCodeAt(i)) | 0;
        for (var j = 0; j < k.length; j++) h = (h * 31 + k.charCodeAt(j)) | 0;
      });
      return names.length + ":" + n + ":" + h;
    }
    return {
      mode: "local",
      systemId: "",
      load: function () {
        if (!ls) return Promise.reject(coded("offline", "no storage"));
        var keys = read();
        return Promise.resolve({ revision: sign(keys), keys: keys });
      },
      token: function () { return Promise.resolve(sign(read())); },
      save: function (keys, base) {
        var now = read();
        if (sign(now) !== String(base)) return Promise.resolve({ stale: true });
        try {
          Object.keys(keys).forEach(function (k) { if (now[k] !== keys[k]) ls.setItem(k, keys[k]); });
          Object.keys(now).forEach(function (k) { if (!(k in keys)) ls.removeItem(k); });
        } catch (e) { return Promise.reject(coded("server", "storage full")); }
        return Promise.resolve({ ok: true, revision: sign(read()) });
      }
    };
  }

  // ---- Finding the user system -------------------------------------------------------
  function idFromAddress() {
    var m = /\/api\/manager-side\/(sys-[a-z0-9-]+)/i.exec(location.pathname);
    if (m) return m[1].toLowerCase();
    var q = /[?&]system=(sys-[a-z0-9-]+)/i.exec(location.search);
    if (q) return q[1].toLowerCase();
    return cfg.userSystemId ? String(cfg.userSystemId).toLowerCase() : "";
  }

  function detect() {
    var id = idFromAddress();
    if (id) return Promise.resolve(matrixAdapter(id));
    if (location.protocol !== "http:" && location.protocol !== "https:") return Promise.resolve(localAdapter());
    // Opened some other way, but from the Matrix: look the user system up by its title.
    var own = /\/systems\/(sys-[a-z0-9-]+)\//i.exec(location.pathname);
    var ownId = own ? own[1].toLowerCase() : "";
    return fetch("/api/systems", { cache: "no-store" }).then(function (res) {
      var type = res.headers.get("Content-Type") || "";
      if (!res.ok || type.indexOf("json") < 0) return localAdapter();   // not the Matrix: development
      return res.json().then(function (list) {
        var want = String(cfg.userApp || "").trim();
        var hit = (Array.isArray(list) ? list : []).filter(function (s) {
          return s && s.id && String(s.id).toLowerCase() !== ownId && String(s.title || "").trim() === want;
        })[0];
        if (!hit) throw coded("missing", "user system not found");
        return matrixAdapter(String(hit.id).toLowerCase());
      });
    }, function () { return localAdapter(); });
  }

  // ---- Reading -----------------------------------------------------------------------
  function reload() {
    return adapter.load().then(function (s) {
      store = { revision: s.revision, keys: s.keys };
      failures = 0;
      setState("live");
      emit();
    });
  }

  function records() {
    if (cache && cacheVersion === version) return cache;
    var out = [];
    Object.keys(store.keys).forEach(function (k) {
      if (k.indexOf(PREFIX) !== 0) return;
      var r = null;
      try { r = JSON.parse(store.keys[k]); } catch (e) { r = null; }
      if (!r || typeof r !== "object" || Array.isArray(r)) return;
      r.id = k.slice(PREFIX.length);
      out.push(r);
    });
    cache = out; cacheVersion = version;
    return out;
  }

  // ---- Writing -----------------------------------------------------------------------
  // compute(keys) changes the copy it is given and returns true when there is something to save.
  function attempt(compute, n) {
    var keys = copy(store.keys);
    if (!compute(keys)) return Promise.resolve(false);
    var base = store.revision;
    store.keys = keys;           // shown at once; undone below if saving fails
    emit();
    return adapter.save(keys, base).then(function (res) {
      if (res.ok) { store.revision = res.revision; failures = 0; setState("live"); return true; }
      if (n >= 6) throw coded("conflict", "too many clashes");
      // Someone else saved first: take their data and compute the change again on top of it.
      return reload().then(function () { return attempt(compute, n + 1); });
    });
  }

  function transact(compute) {
    var run = function () {
      pending++;
      return attempt(compute, 0).then(function (done) { pending--; return done; }, function (err) {
        pending--;
        if (err && (err.code === "offline" || err.code === "denied" || err.code === "corrupt")) setState(err.code, err.message);
        // Whatever was shown for this change is replaced by what is really saved.
        return reload().then(function () { throw err; }, function () { throw err; });
      });
    };
    var p = queue.then(run, run);
    queue = p.then(function () {}, function () {});
    return p;
  }

  // ---- Keeping up with the others ----------------------------------------------------
  function poll() {
    if (!adapter || pending || state === "connecting") return;
    if (document.hidden && state === "live") return;
    adapter.token().then(function (token) {
      if (pending) return null;
      if (state !== "live" || String(token) !== String(store.revision)) return reload();
      return null;
    }).then(function () { failures = 0; }, function (err) {
      failures++;
      if (failures >= 2 || (err && err.code === "denied")) setState(err && err.code === "denied" ? "denied" : "offline", err && err.message);
    });
  }

  function startPolling() {
    if (timer) return;
    var ms = Math.max(3, Number(cfg.refreshSeconds) || 10) * 1000;
    timer = setInterval(poll, ms);
    document.addEventListener("visibilitychange", function () { if (!document.hidden) poll(); });
    window.addEventListener("focus", poll);
    window.addEventListener("online", poll);
    // Two tabs of the same browser in development.
    window.addEventListener("storage", function () { if (mode === "local") poll(); });
  }

  window.liBridge = {
    start: function () {
      return detect().then(function (a) {
        adapter = a; mode = a.mode; systemId = a.systemId || "";
        return reload();
      }).then(function () {
        startPolling();
      }, function (err) {
        var code = err && err.code ? err.code : "offline";
        setState(code === "denied" || code === "corrupt" || code === "missing" ? code : "offline", err && err.message);
        if (adapter) startPolling();   // an unreachable Matrix is retried by itself
      }).then(function () { return window.liBridge.info(); });
    },
    all: records,
    update: function (id, fn) {
      var key = PREFIX + id;
      return transact(function (keys) {
        if (!(key in keys)) return false;
        var r = null;
        try { r = JSON.parse(keys[key]); } catch (e) { return false; }
        if (!r || typeof r !== "object") return false;
        delete r.id;
        if (fn(r) === false) return false;
        keys[key] = JSON.stringify(r);
        return true;
      });
    },
    // Removes the request from the shared data entirely (unlike a user cancel, which only marks it).
    remove: function (id) {
      var key = PREFIX + id;
      return transact(function (keys) {
        if (!(key in keys)) return false;
        delete keys[key];
        return true;
      });
    },
    // The saved domains and offices: { domains: [name], offices: { domain: [name] } }, or null when
    // nobody saved any (then the lists of config.js apply). catalogText() is the saved text itself.
    catalog: function () {
      var raw = store.keys[CATALOG_KEY];
      if (!raw) return null;
      var c = null;
      try { c = JSON.parse(raw); } catch (e) { return null; }
      if (!c || typeof c !== "object" || !Array.isArray(c.domains)) return null;
      return c;
    },
    catalogText: function () { return store.keys[CATALOG_KEY] || ""; },
    // Saves the lists and, in the same write, renames the domain / office of the requests already sent:
    //   renames = { domains: { oldName: newName }, offices: { oldDomain: { oldOffice: newOffice } } }
    // baseText is catalogText() as the editor started from it; when someone else saved the lists
    // meanwhile the answer is { stale: true } and nothing is written.
    // Resolves { saved: boolean, stale: boolean, moved: number of requests renamed }.
    saveCatalog: function (catalog, renames, baseText) {
      var stale = false, moved = 0;
      renames = renames || {};
      return transact(function (keys) {
        stale = false; moved = 0;
        if ((keys[CATALOG_KEY] || "") !== (baseText || "")) { stale = true; return false; }
        keys[CATALOG_KEY] = JSON.stringify(catalog);
        Object.keys(keys).forEach(function (k) {
          if (k.indexOf(PREFIX) !== 0) return;
          var r = null;
          try { r = JSON.parse(keys[k]); } catch (e) { return; }
          if (!r || typeof r !== "object" || Array.isArray(r)) return;
          var domain = r.domain, office = r.office, changed = false;
          var offs = renames.offices && renames.offices[domain];
          if (offs && Object.prototype.hasOwnProperty.call(offs, office) && offs[office] !== office) { r.office = offs[office]; changed = true; }
          var to = renames.domains && Object.prototype.hasOwnProperty.call(renames.domains, domain) ? renames.domains[domain] : null;
          if (to && to !== domain) { r.domain = to; changed = true; }
          if (changed) { keys[k] = JSON.stringify(r); moved++; }
        });
        return true;
      }).then(function (done) { return { saved: !!done, stale: stale, moved: moved }; });
    },
    refresh: function () { return adapter ? reload().catch(function () {}) : Promise.resolve(); },
    retry: function () { return window.liBridge.start(); },
    onChange: function (fn) { listeners.push(fn); },
    onState: function (fn) { stateListeners.push(fn); },
    info: function () { return { mode: mode, state: state, detail: detail, systemId: systemId }; },
    busy: function () { return pending > 0; }
  };
})();
