/*
 * matrix-boot.js - tells the Matrix frame when an added system is really ready.
 *
 * The server puts this file in the head of every page of every added system,
 * after matrix-storage.js. system.html keeps its entry screen up until this
 * page says so, so a system added later gets the same wait as the ones that
 * exist today, without any change to system.html.
 *
 * "Ready" means the document and its images have loaded, fonts are in, and
 * fetches the page itself started (its own data) have finished. Saving and
 * polling of the Matrix folder are ignored, so a background sync never holds
 * the screen open. If something never answers, the screen is released anyway
 * so the entry cannot get stuck.
 */
(function () {
  "use strict";
  if (window.__matrixBoot) return;
  window.__matrixBoot = true;

  var pending = 0;
  var reported = false;
  var quiet = 0;

  function shouldTrack(url) {
    url = String(url || "");
    if (url.indexOf("/api/systems/") !== -1 && url.indexOf("/storage") !== -1) return false;
    return true;
  }

  if (typeof window.fetch === "function") {
    var origFetch = window.fetch;
    window.fetch = function (input) {
      var url = "";
      try { url = typeof input === "string" ? input : (input && input.url) || ""; } catch (e) {}
      if (!shouldTrack(url)) return origFetch.apply(this, arguments);
      pending++;
      var settled = false;
      function done() { if (settled) return; settled = true; pending--; }
      try {
        return Promise.resolve(origFetch.apply(this, arguments)).then(function (res) {
          done();
          return res;
        }, function (err) {
          done();
          throw err;
        });
      } catch (err) {
        done();
        throw err;
      }
    };
  }

  if (window.XMLHttpRequest) {
    var origOpen = XMLHttpRequest.prototype.open;
    var origSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
      try { this.__matrixBootUrl = String(url || ""); } catch (e) {}
      return origOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
      var tracked = shouldTrack(this.__matrixBootUrl || "");
      if (tracked) {
        pending++;
        this.addEventListener("loadend", function () { pending--; });
      }
      try {
        return origSend.apply(this, arguments);
      } catch (e) {
        if (tracked) pending--;
        throw e;
      }
    };
  }

  function imagesPending() {
    var imgs = document.images;
    for (var i = 0; i < imgs.length; i++) {
      if (!imgs[i].complete) return true;
    }
    return false;
  }

  function report() {
    if (reported) return;
    reported = true;
    window.clearTimeout(quiet);
    window.__matrixBootReady = true;
    try {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage({ type: "matrix-boot", ready: true }, location.origin);
      }
    } catch (e) {}
  }

  function afterFonts(done) {
    var ready = (document.fonts && document.fonts.ready) ? document.fonts.ready : Promise.resolve();
    var cap = new Promise(function (resolve) { window.setTimeout(resolve, 2500); });
    Promise.race([ready.catch(function () {}), cap]).then(done);
  }

  function consider() {
    if (reported || document.readyState !== "complete") return;
    if (pending > 0 || imagesPending()) {
      window.clearTimeout(quiet);
      quiet = window.setTimeout(consider, 100);
      return;
    }
    window.clearTimeout(quiet);
    quiet = window.setTimeout(function () {
      if (pending > 0 || imagesPending()) consider();
      else afterFonts(report);
    }, 400);
  }

  if (document.readyState === "complete") consider();
  else window.addEventListener("load", consider);
  window.setTimeout(report, 20000);
})();
