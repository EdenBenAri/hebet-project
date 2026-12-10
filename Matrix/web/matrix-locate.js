/*
 * matrix-locate.js - makes sure a page opened from a browser bookmark is the
 * right version of the Matrix.
 *
 * A bookmark (http://127.0.0.1:18765/...) reaches whichever local server is
 * running on the computer. That may be one started from an older copy of the
 * folder, or one started before the folder was updated. While the loading
 * screen is up, this asks the server (api/app-location/check) whether a newer
 * copy exists in the folders the admin set («תיקיית התוכנה»), or whether its
 * own folder was updated. If so, the server hands its address over to the right
 * copy, and the page reloads at the same address, now served from there.
 *
 * window.matrixLocate resolves when the page may go on (nothing to do, or the
 * check could not be made). While a switch is under way it does not resolve:
 * the page reloads instead.
 */
(function () {
  "use strict";
  if (window.matrixLocate) return;

  var FAIL_KEY = "matrix-locate-failed";

  function later(ms) { return new Promise(function (resolve) { window.setTimeout(resolve, ms); }); }

  function getJson(url, ms) {
    return Promise.race([
      fetch(url, { cache: "no-store" }).then(function (res) { return res.ok ? res.json() : null; }),
      later(ms).then(function () { return null; })
    ]).catch(function () { return null; });
  }

  // A cover of its own, so this works on every page (home, systems, the tekken page).
  function cover(text) {
    var el = document.getElementById("matrix-locate-cover");
    if (!el) {
      el = document.createElement("div");
      el.id = "matrix-locate-cover";
      el.setAttribute("role", "status");
      el.setAttribute("aria-live", "polite");
      el.setAttribute("dir", "rtl");
      el.style.cssText = "position:fixed;inset:0;z-index:2147483647;display:flex;flex-direction:column;" +
        "align-items:center;justify-content:center;gap:14px;text-align:center;padding:24px;" +
        "font-family:inherit;color:#fff;background:radial-gradient(ellipse 420px 320px at 50% 42%,rgba(0,100,224,.30),transparent 70%)," +
        "linear-gradient(180deg,#10284a 0%,#07111f 55%,#04101c 100%);";
      el.innerHTML =
        '<img src="Heber_Loader.gif" alt="" style="width:92px;height:92px;border-radius:18px;background:#2b3038">' +
        '<div style="font-size:23px;font-weight:700">מטריקס</div>' +
        '<div id="matrix-locate-text" style="font-size:15px;opacity:.85;max-width:420px;line-height:1.5"></div>' +
        '<div style="width:132px;height:3px;border-radius:99px;background:rgba(255,255,255,.14);overflow:hidden">' +
        '<span style="display:block;width:100%;height:100%;background:#4da3ff;opacity:.8"></span></div>';
      (document.body || document.documentElement).appendChild(el);
    }
    document.getElementById("matrix-locate-text").textContent = text;
  }

  function whenBody() {
    if (document.body) return Promise.resolve();
    return new Promise(function (resolve) { document.addEventListener("DOMContentLoaded", resolve); });
  }

  function recentlyFailed() {
    try {
      var at = Number(sessionStorage.getItem(FAIL_KEY) || 0);
      return at && Date.now() - at < 5 * 60 * 1000;
    } catch (e) { return false; }
  }
  function markFailed() { try { sessionStorage.setItem(FAIL_KEY, String(Date.now())); } catch (e) {} }

  // Waits until a different server process answers on this address.
  function waitForNewServer(oldPid) {
    var deadline = Date.now() + 30000;
    function poll() {
      return getJson("api/info?t=" + Date.now(), 1200).then(function (info) {
        if (info && info.pid && String(info.pid) !== String(oldPid)) return true;
        if (Date.now() > deadline) return false;
        return later(400).then(poll);
      });
    }
    return later(300).then(poll);
  }

  function run() {
    if (location.protocol !== "http:" || recentlyFailed()) return Promise.resolve();
    return getJson("api/app-location/check", 6000).then(function (plan) {
      // Old server (no such address), no answer, or nothing to do.
      if (!plan || !plan.action || plan.action === "stay") return;
      return getJson("api/info?t=" + Date.now(), 2000).then(function (info) {
        var oldPid = info && info.pid;
        return whenBody().then(function () {
          cover(plan.action === "restart"
            ? "המטריקס עודכן. טוען את הגרסה החדשה…"
            : "עובר לגרסה " + (plan.targetVersion || "החדשה") + "…");
          return fetch("api/app-location/switch", { method: "POST", cache: "no-store" });
        }).then(function (res) {
          if (!res.ok) throw new Error("switch " + res.status);
          return waitForNewServer(oldPid);
        }).then(function (up) {
          if (!up) throw new Error("no server");
          location.reload();
          return new Promise(function () {});   // the page is going away
        });
      }).catch(function () {
        markFailed();
        cover("לא הצלחנו לעבור לגרסה החדשה. טוען מחדש…");
        // The old copy starts again by itself if the new one did not come up.
        return later(2500).then(function () {
          location.reload();
          return new Promise(function () {});
        });
      });
    }).catch(function () {});
  }

  // Never hold a page for longer than this because of the check itself.
  var started = run();
  window.matrixLocate = Promise.race([
    started,
    later(8000).then(function () {
      return document.getElementById("matrix-locate-cover") ? new Promise(function () {}) : null;
    })
  ]);
})();
