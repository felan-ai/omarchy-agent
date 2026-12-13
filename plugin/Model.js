.pragma library

// Everything the panel decides that doesn't need Qt: what the daemon's answers
// mean, which sessions and limits to show, and how to word time. Plain
// functions, so tests/model.test.mjs runs them under Node.

var MAX_TEXT = 240
var WARN_PERCENT = 75
var CRITICAL_PERCENT = 90

// Daemon text goes into Text items and tooltips; keep it short and printable.
function clean(value, max) {
  var text = value === undefined || value === null ? "" : String(value)
  text = text.replace(/[\u0000-\u001f\u007f-\u009f]/g, " ").replace(/\s+/g, " ").trim()
  var limit = max || MAX_TEXT
  return text.length > limit ? text.slice(0, limit - 1) + "…" : text
}

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}

function finite(value) {
  return typeof value === "number" && isFinite(value)
}

function clampPercent(value) {
  return finite(value) ? Math.max(0, Math.min(100, value)) : 0
}

// ---- Wire ----------------------------------------------------------------------

// Mutating daemon requests must carry a UUIDv7 id: 48 bits of milliseconds,
// then the version, variant and random bits.
function uuidv7(nowMs, random) {
  var rand = random || Math.random
  var hex = Math.floor(nowMs).toString(16)
  while (hex.length < 12) hex = "0" + hex
  var digits = hex.slice(-12) + "7"
  for (var i = 0; i < 19; i++) {
    var nibble = Math.floor(rand() * 16)
    // The first digit of the fourth group carries the variant (10xx).
    if (i === 3) nibble = 8 | (nibble & 3)
    digits += nibble.toString(16)
  }
  return digits.slice(0, 8) + "-" + digits.slice(8, 12) + "-" + digits.slice(12, 16) + "-"
    + digits.slice(16, 20) + "-" + digits.slice(20, 32)
}

function requestLine(id, op, params) {
  return JSON.stringify({ v: 1, id: id, op: op, params: params || {} }) + "\n"
}

function parseLine(line) {
  try {
    var message = JSON.parse(line)
    return isRecord(message) ? message : null
  } catch (e) {
    return null
  }
}

// `felan daemon status --json`, or the fallback the panel builds when the
// installed Felan predates it.
function parseDaemonStatus(text) {
  var lines = String(text || "").split("\n")
  for (var i = lines.length - 1; i >= 0; i--) {
    var value = parseLine(lines[i].trim())
    if (!value || typeof value.endpoint !== "string" || value.endpoint.charAt(0) !== "/") continue
    return {
      endpoint: value.endpoint,
      running: value.running === true,
      clientVersion: clean(value.clientVersion, 64),
      daemonVersion: clean(value.daemonVersion, 64)
    }
  }
  return null
}

function parseUpdateCheck(text) {
  var value = parseLine(String(text || "").trim().split("\n").pop())
  if (!value || typeof value.current !== "string") return null
  return {
    current: clean(value.current, 64),
    latest: typeof value.latest === "string" ? clean(value.latest, 64) : "",
    available: value.updateAvailable === true,
    command: typeof value.command === "string" ? clean(value.command, 200) : ""
  }
}

// ---- Daemon status ----------------------------------------------------------------

function hostSummary(status) {
  if (!isRecord(status)) return null
  var active = isRecord(status.active) ? status.active : {}
  var byKind = isRecord(active.workByKind) ? active.workByKind : {}
  var composition = isRecord(status.composition) ? status.composition : {}
  return {
    state: clean(status.state, 32),
    daemonVersion: clean(status.daemonVersion, 64),
    felanVersion: clean(composition.managerVersion, 64),
    sessions: finite(active.sessions) ? active.sessions : 0,
    runs: finite(active.runs) ? active.runs : 0,
    interactions: finite(byKind.interactions) ? byKind.interactions : 0,
    processes: finite(byKind.processes) ? byKind.processes : 0,
    setupNeeds: Array.isArray(status.setupNeeds) ? status.setupNeeds.slice(0, 8).map(function (need) {
      return clean(isRecord(need) ? need.message : "", 200)
    }).filter(function (text) { return text !== "" }) : [],
    identity: isRecord(status.identity) ? status.identity : null
  }
}

// ---- Sessions -------------------------------------------------------------------------

var RUN_ORDER = { waiting: 0, running: 1, cancelling: 2, interrupted: 3, idle: 4 }

function runState(entry) {
  var state = isRecord(entry.run) ? String(entry.run.state || "") : ""
  return RUN_ORDER.hasOwnProperty(state) ? state : "idle"
}

function homeRelative(path, home) {
  var text = clean(path, 400)
  if (home && (text === home || text.indexOf(home + "/") === 0)) return "~" + text.slice(home.length)
  return text
}

// One row per root session: subagents count on their root instead of being
// listed, and a root waiting or running because of a subagent says so.
function sessionRows(entries, home, limit) {
  if (!Array.isArray(entries)) return []
  var roots = {}
  var order = []
  var i, entry
  for (i = 0; i < entries.length; i++) {
    entry = entries[i]
    if (!isRecord(entry) || typeof entry.session !== "string") continue
    var rootId = typeof entry.root === "string" ? entry.root : entry.session
    if (!roots[rootId]) {
      roots[rootId] = { entry: null, children: [] }
      order.push(rootId)
    }
    if (entry.session === rootId) roots[rootId].entry = entry
    else roots[rootId].children.push(entry)
  }

  var rows = []
  for (i = 0; i < order.length; i++) {
    var group = roots[order[i]]
    var main = group.entry
    // A subagent whose root is past the page still belongs to a session.
    if (!main) continue
    var state = runState(main)
    var lastActivity = finite(main.lastActivity) ? main.lastActivity : 0
    var subagentsRunning = 0
    for (var j = 0; j < group.children.length; j++) {
      var childState = runState(group.children[j])
      if (childState === "waiting" && state !== "waiting") state = "waiting"
      if (childState === "running" || childState === "waiting") subagentsRunning++
      if (childState === "running" && state === "idle") state = "running"
      if (finite(group.children[j].lastActivity)) lastActivity = Math.max(lastActivity, group.children[j].lastActivity)
    }
    var model = isRecord(main.model) ? clean(main.model.id, 80) : ""
    rows.push({
      session: main.session,
      title: clean(main.title, 160) || clean(main.preview, 160),
      // As the daemon gave it, for opening the session there; `place` is for show.
      cwd: typeof main.cwd === "string" && main.cwd.charAt(0) === "/" && main.cwd.length <= 4096 ? main.cwd : "",
      place: homeRelative(main.cwd, home),
      model: model,
      state: state,
      closed: main.state === "closed",
      lastActivity: lastActivity,
      subagents: group.children.length,
      subagentsRunning: subagentsRunning
    })
  }

  // Waiting first, then running, then the most recent.
  rows.sort(function (a, b) {
    return (RUN_ORDER[a.state] - RUN_ORDER[b.state]) || (b.lastActivity - a.lastActivity)
  })
  return rows.slice(0, limit || rows.length)
}

// Sessions whose title and folder hold every word of the query, in the order
// given: at most `limit` of them, and how many matched in all.
function searchSessions(rows, query, limit) {
  var list = Array.isArray(rows) ? rows : []
  var terms = String(query || "").toLowerCase().split(/\s+/).filter(function (term) { return term !== "" })
  var matched = []
  var total = 0
  for (var i = 0; i < list.length; i++) {
    var text = (list[i].title + " " + list[i].place).toLowerCase()
    var all = true
    for (var j = 0; j < terms.length && all; j++) all = text.indexOf(terms[j]) >= 0
    if (!all) continue
    total++
    if (!limit || matched.length < limit) matched.push(list[i])
  }
  return { rows: matched, total: total }
}

function countState(rows, state) {
  var count = 0
  for (var i = 0; i < rows.length; i++) if (rows[i].state === state) count++
  return count
}

// What the bar icon says at a glance.
function barState(connected, rows) {
  if (!connected) return "off"
  if (countState(rows, "waiting") > 0) return "attention"
  if (countState(rows, "running") > 0) return "busy"
  return "idle"
}

// ---- Folders ----------------------------------------------------------------------------

function parentFolder(path) {
  var text = String(path || "")
  var cut = text.lastIndexOf("/")
  return cut > 0 ? text.slice(0, cut) : "/"
}

// A local path as the file URL Qt's folder model reads.
function folderUrl(path) {
  return "file://" + String(path || "/").split("/").map(encodeURIComponent).join("/")
}

// The way down to `path`, one step per folder, with home as "~". Past `max`
// steps the middle ones fold into "…", which goes to the folder above those shown.
function folderCrumbs(path, home, max) {
  var text = String(path || "/")
  var crumbs = []
  var at = ""
  if (home && home !== "/" && (text === home || text.indexOf(home + "/") === 0)) {
    crumbs.push({ label: "~", path: home })
    at = home
  } else crumbs.push({ label: "/", path: "/" })
  var names = text.slice(at.length).split("/")
  for (var i = 0; i < names.length; i++) {
    if (names[i] === "") continue
    at += "/" + names[i]
    crumbs.push({ label: clean(names[i], 60), path: at })
  }
  if (max && crumbs.length > max) {
    var tail = crumbs.slice(crumbs.length - (max - 2))
    crumbs = [crumbs[0], { label: "…", path: parentFolder(tail[0].path) }].concat(tail)
  }
  return crumbs
}

// The subfolders ({ name, path }) whose name holds the query, those starting
// with it first. Hidden ones come up only for a query that starts with a dot.
function filterFolders(entries, query, limit) {
  var list = Array.isArray(entries) ? entries : []
  var q = String(query || "").toLowerCase()
  var hidden = q.charAt(0) === "."
  var starting = []
  var containing = []
  for (var i = 0; i < list.length; i++) {
    var name = String(list[i].name)
    if (name.charAt(0) === "." && !hidden) continue
    var at = name.toLowerCase().indexOf(q)
    if (at === 0) starting.push(list[i])
    else if (at > 0) containing.push(list[i])
  }
  var out = starting.concat(containing)
  return limit ? out.slice(0, limit) : out
}

// ---- Subscriptions ----------------------------------------------------------------------

var PROVIDERS = {
  anthropic: { name: "Claude", icon: "claude", setupId: "anthropic" },
  codex: { name: "Codex", icon: "codex", setupId: "openai-codex" },
  openai: { name: "ChatGPT", icon: "codex", setupId: "openai" },
  xai: { name: "Grok", icon: "grok", setupId: "xai" }
}

function providerInfo(provider) {
  return PROVIDERS[provider] || { name: clean(provider, 40), icon: "", setupId: provider }
}

function tone(percent) {
  if (percent >= CRITICAL_PERCENT) return "critical"
  if (percent >= WARN_PERCENT) return "warn"
  return "normal"
}

// Felan labels windows "5h", "Week", "Day" and, for extra limits, prefixes
// them ("GPT-5 Week"). Extra usage is a credit meter, not a window.
function isExtraUsage(label) {
  return /^Extra \[/.test(label)
}

function windowKind(label) {
  var parts = String(label).split(" ")
  var last = parts[parts.length - 1]
  if (last === "Week") return "weekly"
  if (last === "Day") return "daily"
  var hours = /^(\d+)h$/.exec(last)
  return hours ? "hours:" + hours[1] : "other"
}

function parseWindows(windows) {
  if (!Array.isArray(windows)) return []
  var out = []
  for (var i = 0; i < windows.length && out.length < 12; i++) {
    var w = windows[i]
    if (!isRecord(w) || typeof w.label !== "string" || !finite(w.usedPercent)) continue
    var label = clean(w.label, 60)
    var reset = typeof w.resetAt === "string" ? Date.parse(w.resetAt) : NaN
    out.push({
      label: label,
      kind: isExtraUsage(label) ? "extra" : windowKind(label),
      prefix: label.indexOf(" ") > 0 && !isExtraUsage(label) ? label.slice(0, label.lastIndexOf(" ")) : "",
      usedPercent: clampPercent(w.usedPercent),
      resetAt: isFinite(reset) ? reset : 0
    })
  }
  return out
}

// The tile shows the weekly limit. Another limit takes its place only when it
// is the one about to stop you: at the warning level and above the weekly one.
function headlineWindow(windows) {
  var weekly = null
  var i
  for (i = 0; i < windows.length; i++) {
    if (windows[i].kind === "weekly" && windows[i].prefix === "") { weekly = windows[i]; break }
  }
  var pressing = null
  for (i = 0; i < windows.length; i++) {
    var w = windows[i]
    if (w === weekly || w.kind === "extra" || w.usedPercent < WARN_PERCENT) continue
    if (!pressing || w.usedPercent > pressing.usedPercent) pressing = w
  }
  if (pressing && (!weekly || pressing.usedPercent > weekly.usedPercent)) return { window: pressing, escalated: true }
  if (weekly) return { window: weekly, escalated: false }
  for (i = 0; i < windows.length; i++) if (windows[i].kind !== "extra") return { window: windows[i], escalated: false }
  return { window: null, escalated: false }
}

// Tiles for the subscriptions the daemon reports, then a sign-in tile for
// each of `offered` (setup provider ids) that isn't signed in.
function subscriptionTiles(subscriptions, catalog, offered) {
  var tiles = []
  var seen = {}
  var list = Array.isArray(subscriptions) ? subscriptions : []
  for (var i = 0; i < list.length && tiles.length < 8; i++) {
    var s = list[i]
    if (!isRecord(s) || typeof s.provider !== "string") continue
    var info = providerInfo(s.provider)
    var windows = parseWindows(s.windows)
    var headline = headlineWindow(windows)
    var error = isRecord(s.error) ? clean(s.error.code, 40) : ""
    var id = s.provider + ":" + clean(s.modelProvider, 60)
    if (seen[id]) continue
    seen[id] = true
    seen[info.setupId] = true
    if (s.modelProvider === "claude-code") seen.anthropic = true
    tiles.push({
      id: id,
      provider: s.provider,
      name: info.name,
      icon: info.icon,
      via: s.modelProvider === "claude-code" ? "Claude Code" : "",
      signedIn: true,
      windows: windows,
      headline: headline.window,
      escalated: headline.escalated,
      tone: headline.window ? tone(headline.window.usedPercent) : "normal",
      updatedAt: finite(s.updatedAt) ? s.updatedAt : 0,
      error: error
    })
  }
  var providers = isRecord(catalog) && Array.isArray(catalog.providers) ? catalog.providers : []
  var wanted = offered || []
  for (var k = 0; k < wanted.length; k++) {
    if (seen[wanted[k]]) continue
    for (var p = 0; p < providers.length; p++) {
      var provider = providers[p]
      if (!isRecord(provider) || provider.id !== wanted[k] || provider.configured === true) continue
      var name = wanted[k] === "openai-codex" ? "Codex" : wanted[k] === "anthropic" ? "Claude" : clean(provider.label, 40)
      tiles.push({
        id: "signin:" + wanted[k],
        provider: wanted[k],
        setupId: wanted[k],
        name: name,
        icon: wanted[k] === "openai-codex" ? "codex" : wanted[k] === "anthropic" ? "claude" : "",
        via: "",
        signedIn: false,
        windows: [],
        headline: null,
        escalated: false,
        tone: "normal",
        updatedAt: 0,
        error: ""
      })
    }
  }
  return tiles
}

// Subscription providers the + can add: the catalog's, less those signed in.
function addableProviders(catalog, tiles) {
  var providers = isRecord(catalog) && Array.isArray(catalog.providers) ? catalog.providers : []
  var shown = {}
  for (var i = 0; i < tiles.length; i++) shown[tiles[i].setupId || providerInfo(tiles[i].provider).setupId] = true
  var out = []
  for (var j = 0; j < providers.length && out.length < 24; j++) {
    var p = providers[j]
    if (!isRecord(p) || p.subscription !== true || p.configured === true || shown[p.id]) continue
    if (!Array.isArray(p.methods) || p.methods.indexOf("oauth") < 0) continue
    out.push({ id: clean(p.id, 80), label: clean(p.oauthLabel || p.label, 80) })
  }
  return out
}

function latestUpdate(tiles) {
  var latest = 0
  for (var i = 0; i < tiles.length; i++) latest = Math.max(latest, tiles[i].updatedAt || 0)
  return latest
}

// ---- Sign-in ----------------------------------------------------------------------------

function setupJob(value) {
  if (!isRecord(value) || typeof value.id !== "string") return null
  var prompt = null
  if (isRecord(value.prompt) && typeof value.prompt.id === "string") {
    var choices = Array.isArray(value.prompt.choices) ? value.prompt.choices.slice(0, 16).filter(isRecord).map(function (c) {
      return { id: String(c.id || ""), label: clean(c.label, 120) }
    }) : []
    prompt = {
      id: value.prompt.id,
      kind: value.prompt.kind === "select" ? "select" : "input",
      message: clean(value.prompt.message, 300),
      secret: value.prompt.secret === true,
      placeholder: clean(value.prompt.placeholder, 200),
      choices: choices
    }
  }
  // Indexes are the daemon's, so they are taken before anything is dropped.
  var links = Array.isArray(value.links) ? value.links.slice(0, 16).map(function (link, index) {
    return isRecord(link)
      ? { index: index, label: clean(link.label, 160), url: String(link.url || ""), autoOpen: link.autoOpen === true }
      : null
  }).filter(function (link) { return link !== null && /^https?:\/\//.test(link.url) }) : []
  return {
    id: value.id,
    state: clean(value.state, 20),
    message: clean(value.message, 300),
    prompt: prompt,
    links: links,
    done: ["completed", "cancelled", "failed"].indexOf(value.state) >= 0
  }
}

// A sign-in that asks how to sign in takes the browser: the bar has one to open.
function browserChoice(prompt) {
  if (!prompt || prompt.kind !== "select") return ""
  for (var i = 0; i < prompt.choices.length; i++) {
    if (/browser/i.test(prompt.choices[i].label) || /browser/i.test(prompt.choices[i].id)) return prompt.choices[i].id
  }
  return ""
}

// ---- Words ------------------------------------------------------------------------------

// Durations as the largest two units: "2h 36m", "4d 9h", "41m".
function durationParts(ms) {
  var minutes = Math.max(0, Math.round(ms / 60000))
  var days = Math.floor(minutes / 1440)
  var hours = Math.floor((minutes % 1440) / 60)
  var mins = minutes % 60
  if (days > 0) return hours > 0 ? [[days, "d"], [hours, "h"]] : [[days, "d"]]
  if (hours > 0) return mins > 0 ? [[hours, "h"], [mins, "m"]] : [[hours, "h"]]
  return [[mins, "m"]]
}

// What a limit is called, as a translation key with its number and the model
// or feature prefix Felan gave it: { key: "hours", count: 5, prefix: "" }.
function windowName(w) {
  if (!w) return { key: "other", count: 0, prefix: "", label: "" }
  var key = w.kind === "weekly" || w.kind === "daily" || w.kind === "extra" ? w.kind
    : w.kind.indexOf("hours:") === 0 ? "hours" : "other"
  return {
    key: key,
    count: key === "hours" ? Number(w.kind.slice(6)) : 0,
    prefix: w.prefix,
    label: w.label
  }
}
