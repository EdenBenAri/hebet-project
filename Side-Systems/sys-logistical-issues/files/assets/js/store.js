/*
 * store.js - the system's saved data.
 *
 * The page writes to localStorage. Inside the Matrix that is not the browser's
 * storage: the server puts matrix-storage.js at the top of the page, and it keeps
 * every key in the Matrix folder (Data\system-data\<id>\hebet-data-storage.json),
 * shared by everyone, backed up, and kept when a new version is installed.
 *
 * Every request is a key of its own ("li-req:<id>"). The Matrix combines changes
 * to different keys, so two people sending at the same moment never clash.
 * Keys starting with "li-local:" stay in this browser only (see the
 * matrix-local-keys tag in index.html).
 *
 * Each request carries the data format number (schema), so a later version of
 * the system can recognise older requests and upgrade them in upgrade().
 */
(function () {
  "use strict";

  var PREFIX = "li-req:";
  var SCHEMA = 1;

  function storage() { try { return window.localStorage; } catch (e) { return null; } }

  function upgrade(r) {
    if (!r || typeof r !== "object") return null;
    // Add a step here for every SCHEMA change.
    r.schema = SCHEMA;
    return r;
  }

  function all() {
    var ls = storage();
    if (!ls) return [];
    var keys = [];
    try { for (var i = 0; i < ls.length; i++) { var k = ls.key(i); if (k && k.indexOf(PREFIX) === 0) keys.push(k); } } catch (e) { return []; }
    var out = [];
    keys.forEach(function (k) {
      try { var r = upgrade(JSON.parse(ls.getItem(k))); if (r) { r.id = k.slice(PREFIX.length); out.push(r); } } catch (e) {}
    });
    return out;
  }

  function update(id, change) {
    var ls = storage();
    if (!ls || !id) return false;
    try {
      var raw = ls.getItem(PREFIX + id);
      if (!raw) return false;
      var r = upgrade(JSON.parse(raw));
      if (!r) return false;
      delete r.id;
      change(r);
      ls.setItem(PREFIX + id, JSON.stringify(r));
      if (window.matrixStorage && window.matrixStorage.flush) window.matrixStorage.flush();
      return true;
    } catch (e) { return false; }
  }

  function accountPart(a) { return String(a || "").toLowerCase().split("\\").pop().split("@")[0]; }

  window.liStore = {
    schema: SCHEMA,
    // The statuses the manager side (logistical-issues-manager) sets. The list shown to the sender is
    // simply the status saved in the request, so a change there appears in "הפניות שלי" as is.
    statuses: ["טרם התחיל", "בעבודה", "הושלם"],
    inMatrix: function () { return !!(window.matrixStorage && window.matrixStorage.active); },
    all: all,

    // Requests opened by this account (the Windows / SharePoint account name).
    // With no account (the page could not tell who is signed in), the requests sent that way.
    requestsOf: function (account) {
      var who = accountPart(account);
      return all().filter(function (r) { return accountPart(r.account) === who; });
    },

    // Cancelling keeps the request in the data (marked cancelled, with when and why) - it only
    // leaves "הפניות שלי". restoreRequest undoes it.
    cancelRequest: function (id) { return update(id, function (r) { r.cancelled = new Date().toISOString(); r.status = "בוטל"; }); },
    restoreRequest: function (id) { return update(id, function (r) { delete r.cancelled; r.status = "טרם התחיל"; }); },

    // Saves a new request and returns it (with its running number), or null if it could not be saved.
    addRequest: function (fields) {
      var ls = storage();
      if (!ls) return null;
      var max = 0;
      all().forEach(function (r) { if (Number(r.number) > max) max = Number(r.number); });
      var now = new Date();
      var id = now.getTime().toString(36) + "-" + Math.random().toString(36).slice(2, 8);
      var r = {
        schema: SCHEMA,
        number: max + 1,
        created: now.toISOString(),
        status: "טרם התחיל",
        account: fields.account || "",
        name: fields.name || "",
        domain: fields.domain || "",
        office: fields.office || "",
        topic: fields.topic || "",
        text: fields.text || ""
      };
      try { ls.setItem(PREFIX + id, JSON.stringify(r)); } catch (e) { return null; }
      r.id = id;
      if (window.matrixStorage && window.matrixStorage.flush) window.matrixStorage.flush();
      return r;
    },

    getLocal: function (k) { var ls = storage(); try { return ls ? ls.getItem("li-local:" + k) : null; } catch (e) { return null; } },
    setLocal: function (k, v) { var ls = storage(); try { if (ls) ls.setItem("li-local:" + k, v); } catch (e) {} }
  };
})();
