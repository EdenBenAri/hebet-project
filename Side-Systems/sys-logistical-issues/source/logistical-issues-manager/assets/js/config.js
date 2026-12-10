/*
 * config.js - the manager side of פניות לוגיסטיות: lists, statuses and how things are found.
 * Change the lists here; nothing else in the code needs to change.
 *
 * The user side (logistical-issues-user) writes one record per request under the key
 * "li-req:<id>". This side reads the same records and adds its own optional fields
 * (priority, eta, assignee, managerNote, closedAt, updated, updatedBy, log), so the two
 * sides stay in step through the Matrix's saved data. See README.md, "החוזה בין שני הצדדים".
 */
window.LI_CONFIG = {
  // Also the name this page reports to /api/whoami (the Matrix's list of who opened what).
  appName: "פניות לוגיסטיות - צד מנהל",

  // The title of the user side as it appears on the Matrix home screen. Used only when this page
  // is NOT opened as the "צד מנהל" of that system's card (then the system's id is not in the address).
  userApp: "פניות לוגיסטיות",
  // Optional: the id of the user system (sys-...). Wins over everything else when set.
  userSystemId: "",

  // ---- The lists below (between the catalog markers) are the SAME lists the user side offers when a
  // request is sent: logistical-issues-user\assets\js\config.js holds an identical block. A manager
  // who edits a request chooses from them, with the offices and topics that belong to the domain.
  // Change both together; tools\pack.ps1 warns when they differ.
  // These are the starting lists: once a manager saves domains and offices from the "תחומים ומשרדים"
  // tab, the saved lists (key "li-catalog" in the shared data, see catalog.js) are used instead.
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

  // The statuses a manager can choose. "tone" picks the colour. "closes" takes the request off the open list.
  statuses: [
    { name: "טרם התחיל", tone: "idle" },
    { name: "בעבודה", tone: "work" },
    { name: "הושלם", tone: "done", closes: true }
  ],
  // Set by the user side when a request is cancelled by whoever sent it. Managers do not set it.
  cancelled: { name: "בוטל", tone: "off" },
  // Older spellings that may already be saved, shown as the status on the right.
  legacyStatuses: { "בטיפול": "בעבודה" },

  // "דחיפות". A request has none until a manager sets one.
  priorities: [
    { name: "נמוך", tone: "low" },
    { name: "בינוני", tone: "mid" },
    { name: "גבוה", tone: "high" }
  ],

  pageSize: 100,          // rows shown before "הצג עוד"
  refreshSeconds: 10,     // how often the list checks for changes made by others

  // Who is signed in. The same order and the same answer as on the user side:
  //  matrix     - inside the Matrix: /api/whoami (the Windows / Active Directory account).
  //  sharepoint - when the page is opened from a SharePoint site (or siteUrl is reachable): /_api/web/currentuser.
  identity: {
    order: ["matrix", "sharepoint"],
    sharePoint: {
      // e.g. "https://portal.example/sites/hebet". Empty: the site the page was opened from.
      siteUrl: ""
    }
  }
};
