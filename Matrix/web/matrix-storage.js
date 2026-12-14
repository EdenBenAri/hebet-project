/*
 * matrix-storage.js - saving for the systems added to Matrix.
 *
 * Systems added from the home screen are web pages, and most of them keep their
 * data in the browser's localStorage. On its own that data stays inside one
 * browser on one computer, disappears when browsing data is cleared or the port
 * changes, and never reaches the Matrix folder, its backups or the other people
 * who work with it.
 *
 * The server puts this file at the very top of every page of an added system,
 * right after the system's saved data (window.__MATRIX_STORAGE__). It replaces
 * window.localStorage with a stand-in that has the same API, but keeps the data
 * in the Matrix folder: Side-Systems\<id>\data\hebet-data-storage.json.
 *
 *  - Every change is sent to the server a moment after it is made. The server
 *    keeps a revision number, writes the file safely and keeps backups.
 *  - Two windows or two computers working at the same time never overwrite
 *    each other silently. Changes to different keys are combined. When both
 *    changed the same key, the newer saved data wins, the page reloads to
 *    show it, and the change that could not go in is kept as a backup file.
 *  - If a save fails (the folder is unreachable, the server was closed), the
 *    change stays in the page, saving is retried, and a copy is kept in this
 *    browser so it comes back the next time the system is opened.
 *  - Keys listed by the system in <meta name="matrix-local-keys"> (personal
 *    settings such as a table layout) stay in this browser only.
 *  - Data the browser already had for the system (from before Matrix saved it
 *    in the folder) is moved into the folder the first time. The browser's own
 *    copy is left untouched.
 */
(function () {
  'use strict';

  var BOOT = window.__MATRIX_STORAGE__;
  try { delete window.__MATRIX_STORAGE__; } catch (e) { window.__MATRIX_STORAGE__ = undefined; }
  if (!BOOT || typeof BOOT !== 'object' || !BOOT.system || window.matrixStorage) return;

  var SYSTEM = String(BOOT.system);
  var API = '/api/systems/' + encodeURIComponent(SYSTEM) + '/storage';
  var NS = 'matrix:' + SYSTEM + ':';
  var LOCAL_NS = NS + 'local:';
  var PENDING_NS = NS + 'pending:';
  var NOTICE_KEY = 'matrix-notice:' + SYSTEM;
  var TAB = Date.now().toString(36) + Math.random().toString(36).slice(2, 8);
  var SAVE_DELAY = 150;
  var POLL_MS = 15000;
  var IDLE_RELOAD_MS = 60000;

  var real = null;
  try { real = window.localStorage; real.getItem(NS); } catch (e) { real = null; }
  var session = null;
  try { session = window.sessionStorage; session.getItem(NS); } catch (e) { session = null; }

  // Windows PowerShell may emit a single local pattern as a string; treat it as a one-item list.
  var patterns = (Array.isArray(BOOT.local) ? BOOT.local : (BOOT.local ? [BOOT.local] : [])).map(function (p) { return String(p).trim(); }).filter(Boolean);
  function isLocal(key) {
    for (var i = 0; i < patterns.length; i++) {
      var p = patterns[i];
      if (p.charAt(p.length - 1) === '*' ? key.indexOf(p.slice(0, -1)) === 0 : key === p) return true;
    }
    return false;
  }

  function blank() { return Object.create(null); }
  function copy(obj) { var out = blank(); for (var k in obj) out[k] = obj[k]; return out; }
  function valueIn(obj, k) { return k in obj ? obj[k] : null; }
  function anyIn(obj) { for (var k in obj) return true; return false; }
  function parse(text) { try { return JSON.parse(text); } catch (e) { return null; } }
  function sessionGet(k) { try { return session ? session.getItem(k) : null; } catch (e) { return null; } }
  function sessionSet(k, v) { try { if (session) { if (v === null) session.removeItem(k); else session.setItem(k, v); } } catch (e) {} }

  // ---- State ------------------------------------------------------------------
  var data = blank();     // shared values, as the page sees them
  var base = blank();     // the same values as the server last confirmed them
  var revision = 0;       // revision of the file that "base" came from
  var dirty = blank();    // keys changed since the last confirmed save
  var sending = null;     // keys of the save that is on its way to the server
  var stale = blank();    // keys someone else changed after this page loaded them
  var reloading = false;
  var readOnly = false;
  var timer = 0;
  var failures = 0;
  var conflictBackup = false;
  var remoteNewer = false;
  var status = '';
  var lastActivity = Date.now();
  var migrated = 0;
  var restored = false;
  var rescueQueue = [];

  if (BOOT.state === 'ok' && BOOT.store && typeof BOOT.store === 'object' && BOOT.store.keys && typeof BOOT.store.keys === 'object') {
    revision = Number(BOOT.store.revision) || 0;
    Object.keys(BOOT.store.keys).forEach(function (k) {
      var v = BOOT.store.keys[k];
      if (typeof v === 'string') data[k] = v;
    });
    base = copy(data);
  } else if (BOOT.state === 'missing') {
    migrateFromBrowser();
  } else {
    readOnly = true;
  }
  if (!readOnly) recoverPending();

  // First time in Matrix: what this browser kept for the system goes into the folder.
  // Matrix's own keys stay out. The browser's copy is not removed.
  function migrateFromBrowser() {
    if (!real) return;
    var keys = [];
    try { for (var i = 0; i < real.length; i++) keys.push(real.key(i)); } catch (e) { return; }
    keys.forEach(function (k) {
      if (typeof k !== 'string' || k.indexOf('hebet-') === 0 || k.indexOf('matrix:') === 0 || k.indexOf('matrix-') === 0 || isLocal(k)) return;
      var v = null;
      try { v = real.getItem(k); } catch (e) {}
      if (typeof v !== 'string') return;
      data[k] = v;
      dirty[k] = 1;
      migrated++;
    });
  }

  // Changes that a page could not save before it was closed.
  function recoverPending() {
    if (!real) return;
    var found = [];
    try {
      for (var i = 0; i < real.length; i++) {
        var k = real.key(i);
        if (k && k.indexOf(PENDING_NS) === 0) found.push(k);
      }
    } catch (e) { return; }
    found.forEach(function (key) {
      var p = null;
      try { p = parse(real.getItem(key)); } catch (e) {}
      if (p && typeof p === 'object' && p.set && typeof p.set === 'object') {
        if (Number(p.base) === revision) {
          // Nothing changed in the folder since then: the changes go back in.
          Object.keys(p.set).forEach(function (k) {
            if (typeof p.set[k] === 'string' && data[k] !== p.set[k]) { data[k] = p.set[k]; dirty[k] = 1; restored = true; }
          });
          (Array.isArray(p.del) ? p.del : []).forEach(function (k) {
            k = String(k);
            if (k in data) { delete data[k]; dirty[k] = 1; restored = true; }
          });
        } else if (!alreadySaved(p)) {
          // The data was changed elsewhere meanwhile. Applying old changes now could
          // undo newer work, so they are kept as a backup file instead.
          p.reason = 'unsaved-from-earlier';
          rescueQueue.push({ key: key, body: p });
          return;
        }
      }
      try { real.removeItem(key); } catch (e) {}
    });
  }

  // The folder already has exactly these changes (the last save did arrive).
  function alreadySaved(p) {
    var k;
    for (k in p.set) { if (valueIn(data, k) !== p.set[k]) return false; }
    var del = Array.isArray(p.del) ? p.del : [];
    for (var i = 0; i < del.length; i++) { if (String(del[i]) in data) return false; }
    return true;
  }

  function writePending() {
    if (!real || readOnly) return;
    var keys = blank(), k;
    for (k in dirty) keys[k] = 1;
    if (sending) for (k in sending) keys[k] = 1;
    var set = {}, del = [], any = false;
    for (k in keys) {
      any = true;
      if (k in data) set[k] = data[k]; else del.push(k);
    }
    try {
      if (any) real.setItem(PENDING_NS + TAB, JSON.stringify({ base: revision, at: new Date().toISOString(), set: set, del: del }));
      else real.removeItem(PENDING_NS + TAB);
    } catch (e) { /* no room in the browser: the changes are still in this page */ }
  }

  function clearPending() {
    if (!real) return;
    try { real.removeItem(PENDING_NS + TAB); } catch (e) {}
  }

  // ---- Personal keys (stay in this browser) -------------------------------------
  // Stored as "1<value>", or "0" once removed, under a name that belongs to this system.
  var memLocal = blank();
  function localGet(k) {
    if (!real) return valueIn(memLocal, k);
    var v = null;
    try { v = real.getItem(LOCAL_NS + k); } catch (e) { return valueIn(memLocal, k); }
    if (v === null) {
      if (k in memLocal) return memLocal[k];
      var old = null;
      try { old = real.getItem(k); } catch (e) {}
      if (old === null) return null;
      try { real.setItem(LOCAL_NS + k, '1' + old); } catch (e) {}
      return old;
    }
    return v.charAt(0) === '1' ? v.slice(1) : null;
  }
  function localSet(k, v) {
    if (real) {
      try { real.setItem(LOCAL_NS + k, '1' + v); delete memLocal[k]; return; } catch (e) {}
    }
    memLocal[k] = v;
  }
  function localRemove(k) {
    delete memLocal[k];
    if (real) { try { real.setItem(LOCAL_NS + k, '0'); } catch (e) {} }
  }
  function localKeys() {
    var out = Object.keys(memLocal);
    if (!real) return out;
    try {
      for (var i = 0; i < real.length; i++) {
        var k = real.key(i);
        if (!k || k.indexOf(LOCAL_NS) !== 0) continue;
        var name = k.slice(LOCAL_NS.length);
        var v = real.getItem(k);
        if (v && v.charAt(0) === '1' && out.indexOf(name) < 0) out.push(name);
      }
    } catch (e) {}
    return out;
  }

  // ---- The localStorage stand-in --------------------------------------------------
  var api = Object.create(typeof Storage === 'function' ? Storage.prototype : Object.prototype);
  function define(name, fn) { Object.defineProperty(api, name, { value: fn, writable: true, configurable: true, enumerable: false }); }
  function allKeys() { return Object.keys(data).concat(localKeys()); }

  define('getItem', function (key) {
    key = String(key);
    if (isLocal(key)) return localGet(key);
    return valueIn(data, key);
  });
  define('setItem', function (key, value) {
    key = String(key);
    value = String(value);
    if (isLocal(key)) { localSet(key, value); return; }
    if (readOnly) return;
    if (key in data && data[key] === value) return;
    data[key] = value;
    dirty[key] = 1;
    schedule();
  });
  define('removeItem', function (key) {
    key = String(key);
    if (isLocal(key)) { localRemove(key); return; }
    if (readOnly || !(key in data)) return;
    delete data[key];
    dirty[key] = 1;
    schedule();
  });
  define('clear', function () {
    localKeys().forEach(localRemove);
    if (readOnly) return;
    var any = false;
    for (var k in data) { delete data[k]; dirty[k] = 1; any = true; }
    if (any) schedule();
  });
  define('key', function (index) {
    var all = allKeys();
    index = Number(index) || 0;
    return index >= 0 && index < all.length ? all[index] : null;
  });
  Object.defineProperty(api, 'length', { get: function () { return allKeys().length; }, configurable: true, enumerable: false });

  var RESERVED = { getItem: 1, setItem: 1, removeItem: 1, clear: 1, key: 1, length: 1 };
  var storage = typeof Proxy === 'function' ? new Proxy(api, {
    get: function (t, p) {
      if (typeof p === 'symbol' || p in t) return Reflect.get(t, p, t);
      var v = api.getItem(p);
      return v === null ? undefined : v;
    },
    set: function (t, p, v) {
      if (typeof p !== 'symbol' && !RESERVED[p]) api.setItem(p, v);
      return true;
    },
    has: function (t, p) {
      if (typeof p === 'symbol' || p in t) return p in t;
      return api.getItem(p) !== null;
    },
    deleteProperty: function (t, p) {
      if (typeof p !== 'symbol' && !RESERVED[p]) api.removeItem(p);
      return true;
    },
    ownKeys: function () { return allKeys(); },
    getOwnPropertyDescriptor: function (t, p) {
      if (typeof p === 'symbol' || p in t) return Reflect.getOwnPropertyDescriptor(t, p);
      var v = api.getItem(p);
      return v === null ? undefined : { value: v, writable: true, enumerable: true, configurable: true };
    }
  }) : api;

  var installed = false;
  try {
    Object.defineProperty(window, 'localStorage', { configurable: true, enumerable: true, get: function () { return storage; } });
    installed = window.localStorage === storage;
  } catch (e) { installed = false; }

  // ---- Saving ---------------------------------------------------------------------
  // The file text. "<" and the two Unicode line separators are written as escapes, so the
  // server can place the text inside the page safely.
  var LINE_SEP = new RegExp(String.fromCharCode(0x2028), 'g');
  var PARA_SEP = new RegExp(String.fromCharCode(0x2029), 'g');
  function storeText(values, rev) {
    var keys = JSON.stringify(values)
      .replace(/</g, '\\u003c')
      .replace(LINE_SEP, '\\u2028')
      .replace(PARA_SEP, '\\u2029');
    return '{"format":"matrix-storage","revision":' + rev + ',"saved":"' + new Date().toISOString() + '","keys":' + keys + '}';
  }

  function schedule(ms) {
    if (readOnly || reloading || !installed) return;
    if (timer) clearTimeout(timer);
    timer = setTimeout(function () { timer = 0; flush(); }, ms == null ? SAVE_DELAY : ms);
  }

  function dropUnchanged() {
    for (var k in dirty) {
      if (valueIn(data, k) === valueIn(base, k)) delete dirty[k];
    }
  }

  function flush() {
    if (readOnly || reloading || !installed || sending) return;
    dropUnchanged();
    if (!anyIn(dirty)) { if (!failures) setStatus('saved'); return; }
    // The page still holds the older version of data that changed elsewhere, so
    // saving it now would undo someone else's work.
    var clash = [];
    for (var s in dirty) { if (s in stale) clash.push(s); }
    if (clash.length) { keepAndReload(base, revision, clash); return; }
    var sent = dirty;
    var sentData = copy(data);
    var body = storeText(sentData, revision);
    var headers = { 'Content-Type': 'application/json; charset=utf-8', 'X-Base-Revision': String(revision) };
    if (conflictBackup) headers['X-Matrix-Conflict'] = '1';
    dirty = blank();
    sending = sent;
    setStatus('saving');
    fetch(API, { method: 'PUT', headers: headers, body: body, cache: 'no-store' }).then(function (res) {
      return res.text().then(function (text) { return { code: res.status, text: text }; }, function () { return { code: res.status, text: '' }; });
    }).then(function (r) {
      sending = null;
      if (r.code === 200) {
        var info = parse(r.text) || {};
        revision = typeof info.revision === 'number' ? info.revision : revision + 1;
        base = sentData;
        failures = 0;
        conflictBackup = false;
        hideBar('error');
        if (anyIn(dirty)) { writePending(); schedule(0); }
        else { clearPending(); setStatus('saved'); }
        return;
      }
      putBack(sent);
      if (r.code === 409) {
        var why = parse(r.text) || {};
        if (why.reason === 'corrupt') { lockPage('corrupt'); return; }
        onStale();
        return;
      }
      failed(r.code === 413 ? 'too-large' : 'server');
    }, function () {
      sending = null;
      putBack(sent);
      failed('offline');
    });
  }

  function putBack(sent) { for (var k in sent) dirty[k] = 1; }

  function failed(why) {
    failures++;
    writePending();
    setStatus('error');
    showBar('error', why === 'too-large'
      ? 'הנתונים של המערכת גדולים מדי לשמירה בתיקיית המטריקס. השינויים האחרונים עדיין לא נשמרו.'
      : 'השינויים האחרונים עדיין לא נשמרו בתיקיית המטריקס. מנסים שוב… כדאי להשאיר את החלון פתוח.');
    schedule(Math.min(30000, 1000 * Math.pow(2, Math.min(failures, 5))));
  }

  function loadStore() {
    return fetch(API, { cache: 'no-store' }).then(function (res) {
      if (res.status === 404) return null;
      if (!res.ok) throw new Error('load');
      return res.json();
    });
  }

  // The file was saved by someone else since this page loaded it.
  function onStale() {
    loadStore().then(function (store) {
      if (!store) {
        // The file is gone (moved or deleted by hand): write everything this page has.
        revision = 0;
        base = blank();
        for (var k0 in data) dirty[k0] = 1;
        conflictBackup = true;
        schedule(0);
        return;
      }
      var server = blank();
      if (store.keys && typeof store.keys === 'object') {
        Object.keys(store.keys).forEach(function (k) { if (typeof store.keys[k] === 'string') server[k] = store.keys[k]; });
      }
      var rev = Number(store.revision) || 0;
      var clash = [];
      for (var k in dirty) {
        var theirs = valueIn(server, k), before = valueIn(base, k), mine = valueIn(data, k);
        if (theirs !== mine && (theirs !== before || k in stale)) clash.push(k);
      }
      if (clash.length) { keepAndReload(server, rev, clash); return; }
      // Nobody else touched the keys this page changed: they go on top of the newer data.
      // Keys that others changed are remembered: this page shows them in their older
      // version, so a later save of one of them would undo the other person's change.
      var k3;
      for (k3 in server) { if (!(k3 in dirty) && valueIn(base, k3) !== server[k3]) stale[k3] = 1; }
      for (k3 in base) { if (!(k3 in dirty) && !(k3 in server)) stale[k3] = 1; }
      var merged = copy(server);
      for (var k2 in dirty) {
        if (k2 in data) merged[k2] = data[k2]; else delete merged[k2];
      }
      data = merged;
      base = server;
      revision = rev;
      conflictBackup = false;
      noticeNewer();
      schedule(0);
    }).catch(function () { failed('offline'); });
  }

  // This page and someone else changed the same data. The saved data wins, so no
  // one's work is overwritten: every change of this page is first kept as a backup
  // file, the changes that do not clash are still saved, and the page reloads to
  // show the current data.
  function keepAndReload(server, rev, clash) {
    if (reloading) return;
    reloading = true;
    if (timer) { clearTimeout(timer); timer = 0; }
    setStatus('saving');
    var set = {}, del = [], others = false, merged = copy(server), k;
    for (k in dirty) {
      if (k in data) set[k] = data[k]; else del.push(k);
      if (clash.indexOf(k) < 0) {
        others = true;
        if (k in data) merged[k] = data[k]; else delete merged[k];
      }
    }
    var finish = function () {
      dirty = blank();
      clearPending();
      sessionSet(NOTICE_KEY, 'conflict');
      location.reload();
    };
    rescue({ reason: 'conflict', base: revision, at: new Date().toISOString(), clash: clash, set: set, del: del }).then(function () {
      if (!others) return null;
      var body = storeText(merged, rev);
      return fetch(API, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json; charset=utf-8', 'X-Base-Revision': String(rev), 'X-Matrix-Conflict': '1' },
        body: body,
        cache: 'no-store'
      }).catch(function () {});
    }).then(finish, function () {
      // The backup could not be written either: keep everything in this page and try again later.
      reloading = false;
      failed('offline');
    });
  }

  function rescue(body) {
    return fetch(API + '/rescue', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=utf-8' },
      body: JSON.stringify(body),
      cache: 'no-store'
    }).then(function (res) { if (!res.ok) throw new Error('rescue'); });
  }

  function flushNow() {
    if (timer) { clearTimeout(timer); timer = 0; }
    flush();
  }

  // ---- Newer data elsewhere -------------------------------------------------------
  function noticeNewer() {
    if (remoteNewer) return;
    remoteNewer = true;
    showBar('remote', 'הנתונים עודכנו גם בחלון או במחשב אחר.', 'רענון להצגת הגרסה העדכנית', reloadWhenSaved);
  }

  function reloadWhenSaved() {
    if (anyIn(dirty) || sending) {
      flushNow();
      setTimeout(reloadWhenSaved, 300);
      return;
    }
    location.reload();
  }

  function poll() {
    if (readOnly || reloading || !installed || sending || (document.hidden && remoteNewer)) return;
    fetch(API + '/revision', { cache: 'no-store' }).then(function (res) {
      return res.ok ? res.json() : null;
    }).then(function (info) {
      if (!info || sending) return;
      if (info.state === 'ok' && typeof info.revision === 'number' && info.revision > revision) noticeNewer();
    }).catch(function () {});
  }

  // A page that shows older data reloads by itself once nobody is using it.
  function editingSomething() {
    var el = document.activeElement;
    if (!el) return false;
    var tag = (el.tagName || '').toLowerCase();
    return tag === 'input' || tag === 'textarea' || tag === 'select' || !!el.isContentEditable;
  }
  function idleCheck() {
    if (reloading || !remoteNewer || anyIn(dirty) || sending) return;
    if (Date.now() - lastActivity < IDLE_RELOAD_MS) return;
    if (editingSomething() && !document.hidden) return;
    location.reload();
  }
  ['pointerdown', 'keydown', 'wheel', 'touchstart'].forEach(function (type) {
    window.addEventListener(type, function () { lastActivity = Date.now(); }, { capture: true, passive: true });
  });

  // ---- Status for the Matrix frame, and messages inside the page ------------------
  function setStatus(next) {
    if (next === status) return;
    status = next;
    try {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage({ type: 'matrix-storage', system: SYSTEM, status: status }, location.origin);
      }
    } catch (e) {}
  }

  var bars = {};
  var COLORS = { error: '#c62828', remote: '#0064e0', notice: '#b26a00', ok: '#0a7c66' };

  function whenBody(fn) {
    if (document.body) fn();
    else document.addEventListener('DOMContentLoaded', fn);
  }

  function holder() {
    var box = document.getElementById('matrix-storage-bars');
    if (box) return box;
    box = document.createElement('div');
    box.id = 'matrix-storage-bars';
    box.setAttribute('dir', 'rtl');
    box.style.cssText = 'position:fixed;top:12px;left:50%;transform:translateX(-50%);z-index:2147483000;display:flex;flex-direction:column;gap:8px;width:min(680px,calc(100vw - 24px));pointer-events:none;';
    document.body.appendChild(box);
    return box;
  }

  function showBar(id, text, actionLabel, action, tone) {
    whenBody(function () {
      var bar = bars[id];
      if (!bar) {
        bar = document.createElement('div');
        bar.setAttribute('role', id === 'error' ? 'alert' : 'status');
        bar.style.cssText = 'pointer-events:auto;display:flex;align-items:center;gap:12px;padding:12px 16px;border-radius:12px;background:#fff;color:#1c1e21;' +
          'box-shadow:0 10px 30px rgba(16,24,40,.18),0 0 0 1px rgba(16,24,40,.06);font:500 14px/1.45 "Segoe UI",Arial,sans-serif;text-align:right;';
        bars[id] = bar;
        holder().appendChild(bar);
      }
      var color = COLORS[tone || (id === 'error' ? 'error' : id === 'remote' ? 'remote' : 'notice')];
      bar.style.borderRight = '5px solid ' + color;
      bar.innerHTML = '';
      var span = document.createElement('span');
      span.style.flex = '1';
      span.textContent = text;
      bar.appendChild(span);
      if (actionLabel && action) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = actionLabel;
        btn.style.cssText = 'flex:none;border:0;border-radius:8px;padding:7px 12px;background:' + color + ';color:#fff;font:700 13px "Segoe UI",Arial,sans-serif;cursor:pointer;';
        btn.addEventListener('click', action);
        bar.appendChild(btn);
      }
      if (id !== 'error') {
        var x = document.createElement('button');
        x.type = 'button';
        x.setAttribute('aria-label', 'סגירה');
        x.textContent = '×';
        x.style.cssText = 'flex:none;border:0;background:transparent;color:#65676b;font:400 22px/1 Arial,sans-serif;cursor:pointer;padding:0 2px;';
        x.addEventListener('click', function () { hideBar(id); });
        bar.appendChild(x);
      }
    });
  }

  function hideBar(id) {
    var bar = bars[id];
    if (!bar) return;
    if (bar.parentNode) bar.parentNode.removeChild(bar);
    delete bars[id];
  }

  function flashBar(id, text, tone, ms) {
    showBar(id, text, null, null, tone);
    setTimeout(function () { hideBar(id); }, ms || 9000);
  }

  // The data could not be read. Editing now would start from empty data and could
  // overwrite the real data, so the page is covered until it is opened again.
  function lockPage(why) {
    readOnly = true;
    if (timer) { clearTimeout(timer); timer = 0; }
    setStatus('readonly');
    whenBody(function () {
      if (document.getElementById('matrix-storage-lock')) return;
      var cover = document.createElement('div');
      cover.id = 'matrix-storage-lock';
      cover.setAttribute('dir', 'rtl');
      cover.setAttribute('role', 'alertdialog');
      cover.style.cssText = 'position:fixed;inset:0;z-index:2147483001;display:flex;align-items:center;justify-content:center;padding:24px;background:rgba(244,245,247,.94);font:500 15px/1.6 "Segoe UI",Arial,sans-serif;color:#1c1e21;';
      var card = document.createElement('div');
      card.style.cssText = 'max-width:520px;background:#fff;border-radius:16px;padding:28px 28px 24px;box-shadow:0 20px 50px rgba(16,24,40,.18);text-align:right;';
      var h = document.createElement('h2');
      h.style.cssText = 'margin:0 0 10px;font:800 20px "Segoe UI",Arial,sans-serif;';
      h.textContent = 'לא הצלחנו לקרוא את הנתונים של המערכת';
      var p = document.createElement('p');
      p.style.margin = '0 0 18px';
      p.textContent = why === 'corrupt'
        ? 'קובץ הנתונים של המערכת בתיקיית המטריקס פגום, ולא נמצא לו גיבוי תקין. כדי לא לדרוס אותו, המערכת נפתחה במצב חסום. פנו לתמיכה — הקובץ והגיבויים נמצאים בתיקיות Side-Systems\\<מזהה>\\data ו-Side-Systems\\<מזהה>\\backups.'
        : 'ייתכן שאין כרגע גישה לתיקיית המטריקס. כדי לא לדרוס את הנתונים, המערכת נפתחה במצב חסום. בדקו את הגישה לתיקייה ונסו שוב.';
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.textContent = 'נסו שוב';
      btn.style.cssText = 'border:0;border-radius:8px;padding:9px 18px;background:#0064e0;color:#fff;font:700 14px "Segoe UI",Arial,sans-serif;cursor:pointer;';
      btn.addEventListener('click', function () { location.reload(); });
      card.appendChild(h);
      card.appendChild(p);
      card.appendChild(btn);
      cover.appendChild(card);
      document.body.appendChild(cover);
    });
  }

  // ---- Start ------------------------------------------------------------------------
  window.matrixStorage = {
    system: SYSTEM,
    active: installed && !readOnly,
    flush: flushNow,
    status: function () { return status; }
  };

  if (!installed) {
    showBar('install', 'הדפדפן הזה לא מאפשר לשמור את המערכת בתיקיית המטריקס, והנתונים נשמרים רק בו. פתחו את המטריקס ב-Chrome או ב-Edge.', null, null, 'error');
    return;
  }

  if (readOnly) {
    lockPage(BOOT.reason === 'corrupt' ? 'corrupt' : 'read');
    return;
  }

  // Leaving the page (closing it, going back to the home screen, reloading):
  // the last change is sent right away, in a request the browser finishes even
  // after the page is gone, and a copy stays in this browser until the next open.
  var leftAt = 0;
  function sendOnLeave() {
    if (readOnly || reloading || !installed) return;
    if (!anyIn(dirty) && !sending) return;
    writePending();
    if (sending || Date.now() - leftAt < 2000) return;
    dropUnchanged();
    if (!anyIn(dirty)) return;
    for (var s in dirty) { if (s in stale) return; }
    leftAt = Date.now();
    var body = storeText(copy(data), revision);
    var opts = {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json; charset=utf-8', 'X-Base-Revision': String(revision) },
      body: body,
      cache: 'no-store'
    };
    if (body.length < 60000) opts.keepalive = true;
    try { fetch(API, opts).catch(function () {}); } catch (e) {}
  }
  window.addEventListener('beforeunload', function (e) {
    sendOnLeave();
    // Only when saving is failing right now is it worth stopping to ask.
    if (failures > 0 && (anyIn(dirty) || sending)) {
      e.preventDefault();
      e.returnValue = '';
      return '';
    }
  });
  window.addEventListener('pagehide', sendOnLeave);
  document.addEventListener('visibilitychange', function () {
    if (document.hidden) { if (anyIn(dirty)) { writePending(); flushNow(); } }
    else poll();
  });
  setInterval(poll, POLL_MS);
  setInterval(idleCheck, 5000);

  rescueQueue.forEach(function (item) {
    rescue(item.body).then(function () {
      try { real.removeItem(item.key); } catch (e) {}
    }, function () {});
  });

  var notice = sessionGet(NOTICE_KEY);
  sessionSet(NOTICE_KEY, null);
  if (notice === 'conflict') {
    showBar('conflict', 'מישהו אחר עדכן את אותם נתונים בדיוק באותו זמן, ולכן הדף נטען מחדש עם הגרסה העדכנית. השינוי האחרון שלכם לא נכנס — חזרו עליו בבקשה. עותק שלו נשמר בגיבוי של המטריקס.', null, null, 'notice');
  }
  if (BOOT.recovered) {
    showBar('recovered', 'קובץ הנתונים של המערכת נפגם, והנתונים שוחזרו מהגיבוי האחרון (' + String(BOOT.recovered) + '). כדאי לבדוק שהשינויים האחרונים נמצאים.', null, null, 'notice');
  }
  if (rescueQueue.length) {
    showBar('rescued', 'נמצאו שינויים מפעם קודמת שלא הספיקו להישמר, אבל בינתיים הנתונים עודכנו ממקום אחר. כדי לא לדרוס את הגרסה החדשה, השינויים הישנים נשמרו כגיבוי בתיקיית המטריקס ולא הוחלו.', null, null, 'notice');
  }
  if (restored) flashBar('restored', 'שינויים שלא הספיקו להישמר בפעם הקודמת הוחזרו ונשמרים עכשיו בתיקיית המטריקס.', 'ok', 12000);
  if (migrated) flashBar('migrated', 'הנתונים של המערכת הועברו מהדפדפן לתיקיית המטריקס, ומעכשיו נשמרים שם.', 'ok', 12000);

  if (anyIn(dirty)) schedule(0);
  else if (BOOT.state === 'ok' && anyIn(data)) setStatus('saved');
})();
