import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// The Felan daemon, as the panel sees it: one connection to its local socket
// (newline-delimited JSON), polled while the bar is up, faster while the panel
// is open. Starting, stopping and updating Felan go through its CLI, since a
// stopped daemon has no socket to ask.
Item {
  id: root

  property bool panelOpen: false
  property string felanCommand: "felan"
  property string clientVersion: "felan-bar"
  // Setup provider ids that get a sign-in tile when they aren't signed in.
  // Not Claude: most people reach it through Claude Code, which has its own
  // sign-in; Felan's own Claude sign-in is under the +.
  property var offeredSubscriptions: ["openai-codex"]
  readonly property string home: Quickshell.env("HOME") || ""

  // ---- Connection ------------------------------------------------------------------
  property string endpoint: ""
  property bool cliMissing: false
  // True once the daemon has answered hello; the socket alone is not enough.
  property bool connected: false
  // Whether a connection has been tried yet, so "connecting" can become "stopped".
  property bool attempted: false
  property bool loaded: false
  property var identity: null
  property var operations: []
  readonly property bool canReadSubscriptions: operations.indexOf("host.subscriptions") >= 0
  readonly property bool canSignIn: operations.indexOf("host.setup.start") >= 0

  // ---- What the panel shows --------------------------------------------------------
  property var host: null
  property var sessions: []
  // Every session in every folder, for searching; read when asked for.
  property var allSessions: []
  property bool allLoading: false
  property string allError: ""
  property int allPageSize: 200
  property int _allGeneration: 0
  property var subscriptions: []
  property double subscriptionsAt: 0
  property var catalog: null
  property var update: null
  property double updateCheckedAt: 0
  // A daemon that can't report usage can't show it after a sign-in either.
  readonly property var tiles: Model.subscriptionTiles(subscriptions, catalog, canReadSubscriptions ? offeredSubscriptions : [])
  readonly property var addable: Model.addableProviders(catalog, tiles)
  readonly property int waitingCount: Model.countState(sessions, "waiting")
  readonly property int runningCount: Model.countState(sessions, "running")
  readonly property string barState: action !== "" ? "busy" : Model.barState(connected, sessions)

  // ---- Daemon and Felan actions ------------------------------------------------------
  // "start", "stop", "restart" while the CLI works on it.
  property string action: ""
  property string actionError: ""

  // ---- Sign-in -----------------------------------------------------------------------
  // { setupId, name, job, error, answered }: one at a time.
  property var signIn: null
  readonly property bool signingIn: signIn !== null && !(signIn.job && signIn.job.done) && signIn.error === ""

  signal signedIn(string setupId)

  // ---- Requests ----------------------------------------------------------------------
  property var _pending: ({})
  property int _sequence: 0
  property int _failures: 0

  function request(op, params, done, mutating) {
    if (!socket.connected) {
      if (done) done(null, "disconnected")
      return
    }
    // Reads take any id; changes must carry a UUIDv7 the daemon can date.
    var id = mutating ? Model.uuidv7(Date.now()) : "bar-" + (++_sequence)
    _pending[id] = { done: done || null, at: Date.now() }
    socket.write(Model.requestLine(id, op, params))
    socket.flush()
  }

  function _receive(line) {
    var message = Model.parseLine(line)
    if (!message || typeof message.re !== "string") return
    var pending = _pending[message.re]
    if (!pending) return
    delete _pending[message.re]
    if (!pending.done) return
    if (message.outcome === "accepted") pending.done(message.result, "")
    else pending.done(null, message.error && message.error.code ? String(message.error.code) : String(message.outcome || "rejected"))
  }

  function _expire() {
    var now = Date.now()
    for (var id in _pending) {
      if (now - _pending[id].at < 15000) continue
      var pending = _pending[id]
      delete _pending[id]
      if (pending.done) pending.done(null, "timeout")
    }
  }

  function _failAll(reason) {
    var pending = _pending
    _pending = {}
    for (var id in pending) if (pending[id].done) pending[id].done(null, reason)
  }

  // ---- Lifecycle ---------------------------------------------------------------------

  function resolveEndpoint() {
    if (resolveProcess.running) return
    resolveProcess.running = true
  }

  function connect() {
    if (socket.connected) return
    // Not found yet (no Felan, or one that couldn't say): ask again.
    if (endpoint === "") {
      resolveEndpoint()
      return
    }
    socket.connected = true
  }

  function _hello() {
    request("hello", {
      clientVersion: clientVersion,
      protocol: 1,
      kind: "headless",
      interactionKinds: [],
      target: { kind: "production" }
    }, function(result, error) {
      if (!result) {
        console.warn("felan.bar: the daemon refused hello: " + error)
        socket.connected = false
        return
      }
      identity = result.identity || null
      operations = Array.isArray(result.operations) ? result.operations : []
      _failures = 0
      attempted = true
      connected = true
      refresh()
    })
  }

  function _lost() {
    var wasConnected = connected
    connected = false
    attempted = true
    _failAll("disconnected")
    if (signIn && !(signIn.job && signIn.job.done)) signIn = Object.assign({}, signIn, { error: "disconnected" })
    _failures = wasConnected ? 1 : _failures + 1
    // The socket path only changes with Felan itself, but a long run of
    // failures may mean a new install; ask Felan again now and then.
    if (!wasConnected && _failures % 6 === 0) resolveEndpoint()
    reconnectTimer.restart()
  }

  function refresh() {
    if (!connected) return
    request("host.status", {}, function(result) {
      if (result) host = Model.hostSummary(result)
    })
    request("sessions.list", { limit: 40 }, function(result) {
      if (!result) return
      sessions = Model.sessionRows(result.entries, home, 12)
      loaded = true
    })
    if (panelOpen || catalog === null) refreshCatalog()
    if (Date.now() - subscriptionsAt > (panelOpen ? 60000 : 300000)) refreshSubscriptions()
  }

  // The daemon pages sessions newest first; this follows its cursor to the
  // end, stopping at a few thousand.
  function loadAllSessions() {
    if (!connected) {
      allError = "disconnected"
      return
    }
    var generation = ++_allGeneration
    var entries = []
    allLoading = true
    allError = ""
    var page = function(cursor) {
      var params = { limit: allPageSize }
      if (cursor !== "") params.cursor = cursor
      request("sessions.list", params, function(result, error) {
        if (generation !== _allGeneration) return
        if (!result || !Array.isArray(result.entries)) {
          allLoading = false
          allError = error || "rejected"
          return
        }
        entries = entries.concat(result.entries)
        if (typeof result.cursor === "string" && result.cursor !== "" && entries.length < 5000) {
          page(result.cursor)
          return
        }
        allSessions = Model.sessionRows(entries, home, 0)
        allLoading = false
      })
    }
    page("")
  }

  function refreshSubscriptions() {
    if (!connected || !canReadSubscriptions) return
    subscriptionsAt = Date.now()
    request("host.subscriptions", {}, function(result) {
      if (result && Array.isArray(result.subscriptions)) subscriptions = result.subscriptions
    })
  }

  function refreshCatalog() {
    if (!connected || !canSignIn) return
    request("host.setup.catalog", {}, function(result) {
      if (result) catalog = result
    })
  }

  function checkForUpdate() {
    if (updateProcess.running || Date.now() - updateCheckedAt < 6 * 3600000) return
    updateCheckedAt = Date.now()
    updateProcess.running = true
  }

  function daemonCommand(verb) {
    if (actionProcess.running || ["start", "stop", "restart"].indexOf(verb) < 0) return
    action = verb
    actionError = ""
    actionProcess.command = [felanCommand, "daemon", verb]
    actionProcess.running = true
  }

  // Felan's updater prints its progress and may ask about the daemon, so it
  // gets a terminal of its own.
  function runUpdate() {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", felanCommand, "update"])
    update = null
    updateCheckedAt = 0
  }

  function openSession(row) {
    if (!row) return
    Quickshell.execDetached({
      command: ["omarchy-launch-tui", "--app-id=org.omarchy.agent", felanCommand, "--session", row.session],
      workingDirectory: row.cwd || home
    })
  }

  // In `cwd` when given, else wherever the shell runs.
  function newSession(cwd) {
    var command = ["omarchy-launch-tui", "--app-id=org.omarchy.agent", felanCommand]
    Quickshell.execDetached(cwd ? { command: command, workingDirectory: cwd } : command)
  }

  function showLogs() {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", felanCommand, "daemon", "logs"])
  }

  // ---- Sign-in -----------------------------------------------------------------------

  function startSignIn(setupId, name) {
    if (!connected || signingIn) return
    signIn = { setupId: setupId, name: name, job: null, error: "", answered: {}, opened: {} }
    request("host.setup.start", { kind: "login", provider: setupId, method: "oauth" }, function(result, error) {
      if (!signIn || signIn.setupId !== setupId) return
      if (!result) {
        signIn = Object.assign({}, signIn, { error: error })
        return
      }
      _applyJob(result)
    }, true)
  }

  function _applyJob(value) {
    var job = Model.setupJob(value)
    if (!job || !signIn) return
    var state = Object.assign({}, signIn, { job: job })
    // Stored first: answering and opening links act on the current job.
    signIn = state
    // The bar opens the browser itself, so a choice of how to sign in is
    // answered with the browser.
    var choice = Model.browserChoice(job.prompt)
    if (choice !== "" && !state.answered[job.prompt.id]) {
      state.answered[job.prompt.id] = true
      answerSignIn(job.prompt.id, choice)
    }
    for (var i = 0; i < job.links.length; i++) {
      var link = job.links[i]
      if (!link.autoOpen || state.opened[link.url]) continue
      state.opened[link.url] = true
      openSignInLink(link.index)
    }
    if (job.state === "completed") {
      signedIn(state.setupId)
      catalog = null
      subscriptionsAt = 0
      refresh()
    }
  }

  function _pollSignIn() {
    if (!signIn || !signIn.job || signIn.job.done || signIn.error !== "") return
    var jobId = signIn.job.id
    request("host.setup.read", { jobId: jobId }, function(result, error) {
      if (!signIn || !signIn.job || signIn.job.id !== jobId) return
      if (result) _applyJob(result)
      else signIn = Object.assign({}, signIn, { error: error })
    })
  }

  function answerSignIn(promptId, text) {
    if (!signIn || !signIn.job) return
    request("host.setup.answer", { jobId: signIn.job.id, promptId: promptId, text: String(text) }, function(result, error) {
      if (!result && signIn && error !== "already_resolved") signIn = Object.assign({}, signIn, { error: error })
    }, true)
  }

  function openSignInLink(index) {
    if (!signIn || !signIn.job) return
    request("host.setup.open_link", { jobId: signIn.job.id, index: index }, null, true)
  }

  function cancelSignIn() {
    if (signIn && signIn.job && !signIn.job.done) request("host.setup.cancel", { jobId: signIn.job.id }, null, true)
    signIn = null
  }

  // ---- Plumbing ----------------------------------------------------------------------

  onPanelOpenChanged: if (panelOpen) {
    refresh()
    checkForUpdate()
  }

  Component.onCompleted: resolveEndpoint()

  Socket {
    id: socket
    path: root.endpoint
    parser: SplitParser {
      onRead: function(data) { root._receive(data) }
    }
    onConnectionStateChanged: {
      if (connected) root._hello()
      else root._lost()
    }
    onError: function(error) {
      if (!connected) root._lost()
    }
  }

  // Felan names its socket; one that predates `--json` gets the path it has
  // always used. Exit 3: there is no Felan to ask.
  Process {
    id: resolveProcess
    command: ["sh", "-c",
      'command -v "$0" >/dev/null || exit 3; out=$("$0" daemon status --json 2>/dev/null); '
      + 'case $out in *\'"endpoint"\'*) printf \'%s\\n\' "$out" ;; '
      + '*) printf \'{"endpoint":"%s/felan-%s-daemon-v1/production/ipc.sock"}\\n\' "$(realpath /tmp)" "$(id -u)" ;; esac',
      root.felanCommand]
    stdout: StdioCollector { id: resolveOut; waitForEnd: true }
    onRunningChanged: if (running) resolveDeadline.restart(); else resolveDeadline.stop()
    onExited: function(exitCode) {
      root.cliMissing = exitCode === 3
      var status = Model.parseDaemonStatus(resolveOut.text)
      if (!status) {
        root._failures++
        reconnectTimer.restart()
        return
      }
      if (status.endpoint !== root.endpoint) {
        socket.connected = false
        root.endpoint = status.endpoint
      }
      root.connect()
    }
  }

  Process {
    id: actionProcess
    stderr: StdioCollector { id: actionErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        var lines = String(actionErr.text || "").trim().split("\n")
        root.actionError = Model.clean(lines[lines.length - 1], 200) || "Felan exited with " + exitCode
      }
      root.action = ""
      root.connect()
      if (root.connected) root.refresh()
    }
  }

  Process {
    id: updateProcess
    command: [root.felanCommand, "update", "--check", "--json"]
    stdout: StdioCollector { id: updateOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.update = exitCode === 0 ? Model.parseUpdateCheck(updateOut.text) : null
    }
  }

  // A Felan that hangs while naming its socket is given up on.
  Timer {
    id: resolveDeadline
    interval: 15000
    onTriggered: resolveProcess.running = false
  }

  // Quick while someone watches or a daemon command runs, then backing off to
  // a minute while nothing answers.
  Timer {
    id: reconnectTimer
    interval: root.panelOpen || root.action !== ""
      ? 1500
      : Math.min(60000, 5000 * Math.pow(2, Math.min(4, Math.max(0, root._failures - 1))))
    onTriggered: root.connect()
  }

  Timer {
    interval: root.panelOpen ? 3000 : 15000
    repeat: true
    running: root.connected
    onTriggered: root.refresh()
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.signingIn
    onTriggered: root._pollSignIn()
  }

  Timer {
    interval: 5000
    repeat: true
    running: root.connected
    onTriggered: root._expire()
  }
}
