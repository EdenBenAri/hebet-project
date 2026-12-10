// The name of the Windows account working in the Matrix, shown in a system's top bar
// (<span id="user-chip">). The local server runs under the account signed in to this
// computer, so api/whoami answers with exactly that account. Each call also notes the
// visit for the admin's user list; it is repeated every few minutes while the page is open.
(function () {
  var place = "";
  var started = false;

  function show(me) {
    var chip = document.getElementById("user-chip");
    var label = document.getElementById("user-name");
    if (!chip || !label || !me || !me.account) return;
    // The short name in the bar; the full name from the Windows sign-in (with the unit) on hover.
    label.textContent = me.name || me.user || me.account;
    chip.title = "מחובר בתור " + (me.full || me.name || me.user) +
      (me.title && (me.full || "").indexOf(me.title) < 0 ? "\nתפקיד: " + me.title : "") +
      "\nמספר אישי: " + (me.personalNumber || me.user) +
      "\nמשתמש Windows: " + me.account + "\nמחשב: " + me.computer;
    chip.setAttribute("aria-label", "המשתמש המחובר: " + (me.name || me.user));
    chip.hidden = false;
  }

  function ask() {
    if (location.protocol !== "http:") return Promise.resolve();
    var url = "api/whoami" + (place ? "?place=" + encodeURIComponent(place) : "");
    return fetch(url, { cache: "no-store" }).then(function (res) {
      return res.ok ? res.json() : null;
    }).then(show).catch(function () {});
  }

  // where: the screen being used (for example the system's name).
  // Resolves once the name chip is filled, so a loading screen can wait for it.
  window.matrixUser = function (where) {
    place = String(where || "").slice(0, 60);
    var pending = ask();
    if (!started) {
      started = true;
      setInterval(ask, 4 * 60 * 1000);
    }
    return pending;
  };

  // "כל המערכות" leaves a system for the Matrix home. Cover this page at once,
  // so the trip is a loading screen until portal.html takes over with its own.
  var leavingHome = false;
  document.addEventListener("click", function (e) {
    if (leavingHome) { e.preventDefault(); return; }
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    var link = e.target && e.target.closest ? e.target.closest("a[href]") : null;
    if (!link || (link.target && link.target !== "_self")) return;
    var path = (link.getAttribute("href") || "").split("#")[0].split("?")[0];
    if (!/(^|\/)portal\.html$/i.test(path)) return;
    if (/\/portal\.html$/i.test(location.pathname)) return;
    var screen = document.getElementById("boot-screen");
    if (!screen) return;
    e.preventDefault();
    leavingHome = true;
    var dest = link.href;
    screen.hidden = false;
    screen.style.transition = "none";
    screen.classList.remove("is-done");
    document.body.classList.add("boot-open");
    void screen.offsetWidth;
    window.requestAnimationFrame(function () {
      window.setTimeout(function () { location.href = dest; }, 40);
    });
  });
})();
