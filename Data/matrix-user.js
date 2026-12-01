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
      "\nמשתמש Windows: " + me.account + "\nמחשב: " + me.computer;
    chip.setAttribute("aria-label", "המשתמש המחובר: " + (me.name || me.user));
    chip.hidden = false;
  }

  function ask() {
    if (location.protocol !== "http:") return;
    var url = "api/whoami" + (place ? "?place=" + encodeURIComponent(place) : "");
    fetch(url, { cache: "no-store" }).then(function (res) {
      return res.ok ? res.json() : null;
    }).then(show).catch(function () {});
  }

  // where: the screen being used (for example the system's name).
  window.matrixUser = function (where) {
    place = String(where || "").slice(0, 60);
    ask();
    if (!started) {
      started = true;
      setInterval(ask, 4 * 60 * 1000);
    }
  };
})();
