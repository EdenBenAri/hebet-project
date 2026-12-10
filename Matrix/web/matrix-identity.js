/*
 * matrix-identity.js - who is working, for every system of the Matrix.
 *
 * The server puts this file in the head of every page of every added system
 * (together with matrix-storage.js and matrix-boot.js). The local server runs
 * under the Windows account signed in to this computer, so the answer is the
 * person at the keyboard: the magnetic-card sign-in, i.e. the personal number.
 * The display name, unit and title come from the Windows sign-in / the
 * organization directory (SharePoint / Active Directory).
 *
 *   Matrix.user            the person, or null until it is known:
 *       { personalNumber, account, user, domain, computer,
 *         name, full, unit, title, department, source }
 *   Matrix.personalNumber  the personal number ("" until known)
 *   Matrix.ready           a Promise that resolves with the person (or null when
 *                          the page is not served by the Matrix)
 *   Matrix.onUser(fn)      fn(person) now (if known) and again when the name changes
 *
 * Without any code: an element with data-matrix-user="name" (or full, unit,
 * title, department, personalNumber, account, computer) shows that detail.
 *   <span data-matrix-user="name"></span>
 *
 * The same event is also sent on document: "matrix:user" (detail = the person).
 * Visits are not counted here; the Matrix frame (system.html) does that.
 */
(function () {
  "use strict";
  if (window.Matrix && window.Matrix.__identity) return;

  var listeners = [];
  var user = null;
  var matrix = window.Matrix || {};
  matrix.__identity = true;
  matrix.user = null;
  matrix.personalNumber = "";

  function same(a, b) {
    return !!a && !!b && a.account === b.account && a.name === b.name && a.full === b.full &&
      a.title === b.title && a.unit === b.unit && a.department === b.department;
  }

  function fill() {
    var nodes = document.querySelectorAll ? document.querySelectorAll("[data-matrix-user]") : [];
    for (var i = 0; i < nodes.length; i++) {
      var key = nodes[i].getAttribute("data-matrix-user");
      var value = user && key && Object.prototype.hasOwnProperty.call(user, key) ? String(user[key] || "") : "";
      if (nodes[i].textContent !== value) nodes[i].textContent = value;
    }
  }

  function publish(next) {
    if (!next || !next.account) return;
    var changed = !same(user, next);
    user = next;
    if (!user.personalNumber) user.personalNumber = user.user || "";
    matrix.user = user;
    matrix.personalNumber = user.personalNumber;
    fill();
    if (!changed) return;
    for (var i = 0; i < listeners.length; i++) {
      try { listeners[i](user); } catch (e) {}
    }
    try { document.dispatchEvent(new CustomEvent("matrix:user", { detail: user })); } catch (e) {}
  }

  function ask() {
    if (location.protocol !== "http:") return Promise.resolve(null);
    return fetch("/api/me", { cache: "no-store" }).then(function (res) {
      return res.ok ? res.json() : null;
    }).then(function (me) {
      publish(me);
      return user;
    }).catch(function () { return user; });
  }

  matrix.onUser = function (fn) {
    if (typeof fn !== "function") return;
    listeners.push(fn);
    if (user) { try { fn(user); } catch (e) {} }
  };

  matrix.ready = ask();

  // The organization directory answers a little after start; ask again for the
  // full name, then keep it fresh.
  window.setTimeout(ask, 6000);
  window.setInterval(ask, 4 * 60 * 1000);
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", fill);

  window.Matrix = matrix;
})();
