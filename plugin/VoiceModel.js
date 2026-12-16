.pragma library

var HOLD_MS = 250
var DOUBLE_MS = 400

function clean(value, limit) {
  if (typeof value !== "string") return ""
  return value.replace(/[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/g, " ").replace(/\s+/g, " ").trim().slice(0, limit)
}

// Felan 0.44.5 session-protocol/voice.js. No terminal key or other config
// crosses the read boundary; the bridge remains authoritative for writes.
var LANGUAGES = [
  { id: "ar", label: "Arabic" }, { id: "bg", label: "Bulgarian" }, { id: "zh", label: "Chinese (Mandarin)" },
  { id: "nl", label: "Dutch" }, { id: "en", label: "English" }, { id: "fr", label: "French" }, { id: "de", label: "German" },
  { id: "hi", label: "Hindi" }, { id: "it", label: "Italian" }, { id: "ja", label: "Japanese" }, { id: "ko", label: "Korean" },
  { id: "pl", label: "Polish" }, { id: "pt", label: "Portuguese" }, { id: "ru", label: "Russian" }, { id: "es", label: "Spanish" },
  { id: "tr", label: "Turkish" }, { id: "uk", label: "Ukrainian" }
]

function object(value) { return value !== null && typeof value === "object" && !Array.isArray(value) }

function text(value, bytes) {
  if (typeof value !== "string" || value.length > bytes) return false
  try { return encodeURIComponent(value).replace(/%[0-9A-F]{2}/g, "x").length <= bytes } catch (_) { return false }
}

function identifier(value, bytes) {
  return text(value, bytes) && value !== "" && !/[\s\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/.test(value)
}

function voiceConfig(result) {
  if (!object(result) || !object(result.values)) return null
  var value = result.values.voice
  if (value === undefined) return {}
  if (!object(value)) return null
  var selected = {}
  if (value.model !== undefined) {
    if (!identifier(value.model, 257) || !/^[^/]+\/[^/]+(?:\/[^/]+)*$/.test(value.model)) return null
    selected.model = value.model
  }
  if (value.voice !== undefined) {
    if (!identifier(value.voice, 128)) return null
    selected.voice = value.voice
  }
  if (value.language !== undefined) {
    if (!LANGUAGES.some(function(row) { return row.id === value.language })) return null
    selected.language = value.language
  }
  if (value.updates !== undefined) {
    if (["immediate", "after-you-speak"].indexOf(value.updates) < 0) return null
    selected.updates = value.updates
  }
  return selected
}

function voiceModels(result) {
  if (!object(result) || !Array.isArray(result.models) || result.models.length > 32) return null
  var selected = []
  for (var i = 0; i < result.models.length; i++) {
    var row = result.models[i]
    if (!object(row) || !identifier(row.provider, 128) || row.provider.indexOf("/") >= 0
        || !identifier(row.id, 128) || !text(row.label, 256) || !clean(row.label, 160)
        || typeof row.available !== "boolean" || !Array.isArray(row.voices) || row.voices.length > 32
        || !row.voices.every(function(id) { return identifier(id, 128) })
        || (row.reason !== undefined && !text(row.reason, 4096))) return null
    selected.push({ model: row.provider + "/" + row.id, label: clean(row.label, 160), available: row.available,
      reason: clean(row.reason, 240), voices: row.voices.slice() })
  }
  return selected
}

function projectPreferences(config, models) {
  var model = config.model || (models.find(function(row) { return row.available }) || {}).model
  if (!model) return null
  return {
    model: model, provider: model.slice(0, model.indexOf("/")),
    // The installed resolver only uses a saved voice when a model is pinned.
    voice: config.model ? config.voice || "" : "", language: config.language || "", updates: config.updates || "immediate",
    models: models, languages: LANGUAGES.map(function(row) { return { id: row.id, label: row.label } })
  }
}

function settingAllowed(prefs, field, value) {
  if (!prefs || typeof value !== "string") return false
  if (field === "model") return prefs.models.some(function(row) { return row.available && row.model === value })
  if (field === "language") return value === "" || prefs.languages.some(function(row) { return row.id === value })
  if (field === "updates") return ["immediate", "after-you-speak"].indexOf(value) >= 0
  if (field !== "voice") return false
  if (value === "") return true
  var model = prefs.models.find(function(row) { return row.model === prefs.model })
  return !!model && model.available && model.voices.indexOf(value) >= 0
}

function initialGesture() {
  return { pressed: false, at: 0, second: false, held: false, tapAt: null }
}

function down(state, now) {
  if (state.pressed) return state
  return {
    pressed: true, at: now, held: false, tapAt: null,
    second: state.tapAt !== null && now >= state.tapAt && now - state.tapAt <= DOUBLE_MS
  }
}

function hold(state) {
  return { pressed: state.pressed, at: state.at, second: false, held: true, tapAt: null }
}

function up(state, now) {
  var next = initialGesture()
  if (!state.pressed || state.held || now - state.at >= HOLD_MS) return { state: next, toggle: false }
  if (state.second) return { state: next, toggle: true }
  next.tapAt = state.at
  return { state: next, toggle: false }
}

function idleStatus() {
  return { phase: "off", mode: "idle", micMuted: true, focus: "", sessions: [], captions: [], preferences: null, error: "" }
}

function status(value) {
  if (!value || ["off", "connecting", "listening", "speaking"].indexOf(value.phase) < 0
      || ["idle", "push-to-talk", "call"].indexOf(value.mode) < 0
      || typeof value.micMuted !== "boolean" || !Array.isArray(value.sessions) || !Array.isArray(value.captions)) return null
  return {
    phase: value.phase, mode: value.mode, micMuted: value.micMuted,
    preferences: value.preferences || null,
    focus: clean(value.focus, 200), error: clean(value.error, 400),
    sessions: value.sessions.slice(0, 256).filter(function(row) {
      return row && typeof row.session === "string" && typeof row.title === "string"
    }).map(function(row) { return { session: clean(row.session, 200), title: clean(row.title, 160) } }),
    captions: value.captions.slice(-12).filter(function(row) {
      return row && ["user", "felan", "action"].indexOf(row.speaker) >= 0 && typeof row.text === "string"
    }).map(function(row) { return { speaker: row.speaker, text: clean(row.text, 2000) } })
  }
}

// Daemon rows identify waiting sessions; the engine's list confirms the target
// exists. With no unique candidate, leave the engine's focus untouched.
function waitingFocus(rows, sessions) {
  if (!Array.isArray(rows)) return ""
  var waiting = rows.filter(function(row) {
    return row && row.state === "waiting" && !row.closed && typeof row.session === "string"
  })
  if (waiting.length !== 1) return ""
  return sessions.some(function(row) { return row.session === waiting[0].session }) ? waiting[0].session : ""
}

function title(focus, sessions, rows) {
  if (!focus) return ""
  var sources = [sessions, Array.isArray(rows) ? rows : []]
  for (var i = 0; i < sources.length; i++) {
    for (var j = 0; j < sources[i].length; j++) {
      if (sources[i][j].session === focus) {
        var text = clean(sources[i][j].title, 160)
        if (text) return text
      }
    }
  }
  return ""
}
