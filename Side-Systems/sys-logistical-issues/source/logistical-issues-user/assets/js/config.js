/*
 * config.js - the lists the home screen offers, and how users are identified.
 * Change the lists here; nothing else in the code needs to change.
 */
window.LI_CONFIG = {
  appName: "פניות לוגיסטיות",

  // ---- The lists below (between the catalog markers) are the SAME lists the manager side offers
  // when a manager edits a request: logistical-issues-manager\assets\js\config.js holds an
  // identical block. Change both together; tools\pack.ps1 warns when they differ.
  // These are the starting lists: once a manager saves domains and offices from the manager side
  // ("תחומים ומשרדים"), the saved lists (key "li-catalog" in the shared data) are used instead.
  // catalog:begin

  // "תחום" - exactly these options, in this order.
  domains: [
    "ניהול יחידה",
    "מנהל פרויקטים",
    "פיתוח למידה",
    "וידאו",
    "מולטימדיה",
    "תכנות",
    "מנהל פעילות יועצים"
  ],

  // "בחר משרד" - the offices shown after a domain is chosen.
  // defaultOffices is used for every domain that has no list of its own in officesByDomain.
  defaultOffices: ["מפקדת", "סגנית", "לשכה", "חד\"ן"],
  // Each domain can have its own offices: the chips shown follow the domain that was chosen.
  officesByDomain: {
    // "וידאו": ["חדר עריכה", "אולפן"]
  },

  // "נושא" - the topics shown once an office is chosen.
  // topics is used for every domain that has no list of its own in topicsByDomain.
  topics: [
    "אינסטלציה",
    "חשמל",
    "בינוי",
    "מיזוג",
    "אפסנאות",
    "ריהוט",
    "כללי"
  ],
  topicsByDomain: {
    // "וידאו": ["תאורה", "ציוד הקלטה", "כללי"]
  },
  // catalog:end

  // Who is signed in. Tried in this order; the first that answers wins.
  //  matrix     - inside the Matrix: /api/whoami (the Windows / Active Directory account,
  //               the same display name SharePoint shows).
  //  sharepoint - when the page is opened from a SharePoint site, or siteUrl below is
  //               reachable from the page: /_api/web/currentuser.
  identity: {
    order: ["matrix", "sharepoint"],
    sharePoint: {
      // e.g. "https://portal.example/sites/hebet". Empty: the site the page was opened from.
      siteUrl: ""
    }
  }
};
