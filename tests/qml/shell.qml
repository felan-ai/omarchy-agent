import Quickshell
import Quickshell.Io
import QtQuick
import qs.Commons as Commons
import qs.Ui

// Drives the real Panel.qml against tools/fake-daemon.mjs: connects over the
// socket, opens the panel, checks what it shows, and saves a picture of each
// state to $FELAN_BAR_SHOTS. tests/qml.mjs builds the harness and reads the
// tally this prints.
ShellRoot {
  id: shell

  readonly property string scenario: Quickshell.env("FELAN_BAR_SCENARIO") || "running"
  readonly property string shots: Quickshell.env("FELAN_BAR_SHOTS") || ""
  property int failures: 0
  property var fixtureCallback: null
  property var fixtureResult: null

  // Only private test controls/observations; never a desktop executable.
  function fixture(action, then) {
    if (fixtureCallback) { check("fixture commands are sequential", false, true); finish(); return }
    fixtureCallback = then
    fixtureResult = null
    fixtureProcess.command = ["fixture", action]
    fixtureProcess.running = true
  }
  Process {
    id: fixtureProcess
    stdout: SplitParser { onRead: function(data) { shell.fixtureResult = JSON.parse(data) } }
    onExited: function(code) {
      var callback = shell.fixtureCallback
      shell.fixtureCallback = null
      if (code !== 0 || !shell.fixtureResult || !shell.fixtureResult.ok) {
        shell.check("private fixture command succeeds with a response", false, true)
        shell.finish()
        return
      }
      callback(shell.fixtureResult)
    }
  }

  function check(name, got, want) {
    if (String(got) === String(want)) console.log("  ok   " + name)
    else {
      failures++
      console.log("  FAIL " + name + ": got " + JSON.stringify(got) + ", wanted " + JSON.stringify(want))
    }
  }

  function shot(name, then, item) {
    if (shots === "") { then(); return }
    // Tight around the panel, which hangs below the bar button.
    for (var i = 0; !item && i < barPanel.children.length; i++) {
      var child = barPanel.children[i]
      if (child.contentWidth !== undefined && child.visible) stage.height = child.y + child.height + 20
    }
    var started = (item || stage).grabToImage(function(result) {
      check("saved " + name, result.saveToFile(shots + "/" + scenario + "-" + name + (Quickshell.env("FELAN_BAR_THEME") ? "-" + Quickshell.env("FELAN_BAR_THEME") : "") + ".png"), true)
      then()
    })
    if (!started) { check("capture " + name, false, true); then() }
  }

  // Waits for a condition, then runs the next step; gives up after 8s.
  function until(name, condition, then) {
    var started = Date.now()
    var poll = function() {
      if (condition()) { then(); return }
      if (Date.now() - started > 8000) {
        failures++
        console.log("  FAIL timed out waiting for " + name)
        finish()
        return
      }
      later(100, poll)
    }
    poll()
  }

  function later(ms, fn) {
    var timer = Qt.createQmlObject("import QtQuick; Timer { repeat: false }", shell)
    timer.interval = ms
    timer.triggered.connect(function() { timer.destroy(); fn() })
    timer.start()
  }

  function finish() {
    console.log(failures === 0 ? "ALL OK" : failures + " FAILED")
  }

  readonly property var daemon: barPanel.daemon

  function tile(name) {
    for (var i = 0; i < daemon.tiles.length; i++) if (daemon.tiles[i].name === name) return daemon.tiles[i]
    return null
  }

  function run() {
    until("the daemon", function() { return daemon.connected && daemon.loaded && (daemon.tiles.length > 0 || scenario === "old" || scenario === "live") }, function() {
      if (scenario !== "live" && daemon.endpoint !== Quickshell.env("FELAN_BAR_SOCKET")) {
        check("daemon endpoint stays inside fixture", daemon.endpoint, Quickshell.env("FELAN_BAR_SOCKET"))
        finish()
        return
      }
      barPanel.open()
      later(scenario === "live" ? 2500 : 400, function() {
        if (scenario === "live") liveDaemon()
        else if (scenario === "running") running()
        else if (scenario === "waiting") waiting()
        else if (scenario === "limit") limit()
        else if (scenario === "old") old()
        else voiceCases.run()
      })
    })
  }

  function running() {
    console.log("running")
    check("status line", barPanel.statusLine, "1 session running")
    check("one row per root session", daemon.sessions.length, 4)
    check("subagent counted on its root", daemon.sessions[0].subagents, 1)
    check("markup in a title stays text", daemon.sessions[3].title, "<b>Markup</b> in a title stays text")
    check("tiles: Claude, then a Codex sign-in", daemon.tiles.map(function(t) { return t.name + ":" + t.signedIn }).join(","), "Claude:true,Codex:false")
    check("Claude shows the weekly limit", tile("Claude").headline.label, "Week")
    check("the + offers the rest, not a second Claude", daemon.addable.map(function(p) { return p.id }).join(","), "xai")
    check("an update is offered", barPanel.noticeKind, "update")
    shot("collapsed", function() {
      barPanel.toggleTile(tile("Claude"))
      later(300, function() {
        check("Claude opens below the row", barPanel.openTileData ? barPanel.openTileData.name : "", "Claude")
        shot("expanded", function() {
          barPanel.toggleTile(tile("Codex"))
          until("the sign-in to open the browser", function() {
            return daemon.signIn && daemon.signIn.job && daemon.signIn.job.state === "running"
          }, function() {
            check("browser login was chosen for you", daemon.signIn.job.links.length, 1)
            shot("signing", function() {
              until("Codex to be signed in", function() { var t = tile("Codex"); return t && t.signedIn }, function() {
                check("Codex shows its weekly limit", tile("Codex").headline.usedPercent, 18)
                barPanel.toggleTile(tile("Codex"))
                later(300, function() { shot("codex", search) })
              })
            })
          })
        })
      })
    })
  }

  // A key as the view's filter line hands it on.
  function key(code, modifiers) {
    var event = { key: code, modifiers: modifiers || 0, text: "", accepted: false }
    barPanel.viewKey(event)
    return event.accepted
  }

  // Text as typed into the view's filter line.
  function type(text) {
    barPanel.panelFlick.parent.filterInput.text = text
  }

  function ids(rows) {
    return rows.map(function(r) { return r.session }).join(",")
  }

  function folderNames() {
    return barPanel.folderMatches.map(function(f) { return f.name }).join(",")
  }

  function search() {
    console.log("search")
    daemon.allPageSize = 2
    barPanel.showSearch()
    check("the search takes the panel", barPanel.view, "search")
    until("every session to load", function() { return !daemon.allLoading && daemon.allSessions.length > 0 }, function() {
      check("every root session, read a page at a time", daemon.allSessions.length, 4)
      check("nothing typed shows them all", barPanel.searchResults.total, 4)
      type("touchpad")
      check("a word from a title", ids(barPanel.searchResults.rows), "s3")
      type("work/felan markup")
      check("every word, the folder's too", ids(barPanel.searchResults.rows), "s4")
      type("nothing like this")
      check("no match", barPanel.searchResults.total, 0)
      key(Qt.Key_Escape)
      check("Esc clears what's typed first", barPanel.query, "")
      type("install")
      later(300, function() {
        shot("search", function() {
          key(Qt.Key_Escape)
          key(Qt.Key_Escape)
          check("then goes back", barPanel.view, "home")
          check("with the cursor where it left", barPanel.hasKey("allSessions"), true)
          folders()
        })
      })
    })
  }

  function folders() {
    console.log("folders")
    var base = Quickshell.env("FELAN_BAR_FOLDERS")
    barPanel.showFolders()
    check("the picker starts at home", barPanel.folder, Quickshell.env("HOME"))
    barPanel.enterFolder(base)
    until("the folder to be read", function() { return barPanel.folderReady }, function() {
      check("subfolders, not files or hidden ones", folderNames(), "agate,Beta,gamma,link")
      check("the cursor starts on New session here", barPanel.hasKey("here"), true)
      type(".")
      check("a dot shows hidden ones", folderNames(), ".hidden")
      type("ga")
      check("names starting with it first", folderNames(), "gamma,agate")
      check("the cursor on the first", barPanel.hasKey("folder", 0), true)
      key(Qt.Key_Return)
      check("Enter goes into it", barPanel.folder, base + "/gamma")
      check("with the filter cleared", barPanel.query, "")
      until("gamma to be read", function() { return barPanel.folderReady }, function() {
        check("its subfolder", folderNames(), "deep")
        check("the last step is gamma", barPanel.crumbs[barPanel.crumbs.length - 1].label, "gamma")
        barPanel.enterFolder(barPanel.folder)
        check("the folder it's in keeps its list", folderNames() + " " + barPanel.folderReady, "deep true")
        later(300, function() {
          shot("folder", function() {
            barPanel.enterFolder(base + "/missing")
            until("a missing folder to read as empty", function() { return barPanel.folderReady }, function() {
              check("with nothing in it", folderNames(), "")
              barPanel.enterFolder(base + "/link")
              until("a linked folder to be read", function() { return barPanel.folderReady }, function() {
                check("through the link, as named", barPanel.folderMatches.map(function(f) { return f.path }).join(","), base + "/link/deep")
                upAndStart(base)
              })
            })
          })
        })
      })
    })
  }

  // Up a folder, typing faster than it is read, then into gamma to start there.
  function upAndStart(base) {
    barPanel.enterFolder(base + "/gamma")
    key(Qt.Key_Left)
    check("Left goes up", barPanel.folder, base)
    type("gam")
    key(Qt.Key_Return)
    check("Enter before any match starts nothing", barPanel.opened + " " + barPanel.folder, "true " + base)
    until("the folder to be read again", function() { return barPanel.folderReady }, function() {
      check("the first match takes the cursor once read", barPanel.hasKey("folder", 0), true)
      key(Qt.Key_Return)
      check("into gamma", barPanel.folder, base + "/gamma")
      key(Qt.Key_Return)
      check("Enter on New session here starts it and closes", barPanel.opened, false)
      voiceCases.run()
    })
  }

  function waiting() {
    console.log("waiting")
    check("status line", barPanel.statusLine, "1 session needs you")
    check("the bar icon asks for attention", daemon.barState, "attention")
    check("the notice is the waiting session", barPanel.noticeKind, "waiting")
    barPanel.toggleMore(false)
    later(300, function() { shot("more-menu", function() { barPanel.closeMore(); voiceCases.run() }) })
  }

  function limit() {
    console.log("limit")
    check("the 5-hour limit takes the tile near its end", tile("Claude").headline.label, "5h")
    check("and reads as critical", tile("Claude").tone, "critical")
    barPanel.toggleTile(tile("Claude"))
    later(300, function() { shot("expanded", finish) })
  }

  // This machine's daemon: nothing to assert about its data, only that the
  // panel reads it.
  function liveDaemon() {
    console.log("live daemon")
    check("connected", daemon.connected, true)
    check("live inspection never starts the Voice bridge", barPanel.voice && barPanel.voice._processActive, false)
    console.log("  info status: " + barPanel.statusLine + "; sessions: " + daemon.sessions.length
      + "; usage request: " + daemon.canReadSubscriptions + "; tiles: " + daemon.tiles.map(function(t) { return t.name }).join(","))
    barPanel.toggleMore(false)
    later(300, function() {
      shot("panel", function() {
        barPanel.closeMore()
        barPanel.showSearch()
        until("every session to load", function() { return !daemon.allLoading }, function() {
          check("every session read", daemon.allError, "")
          console.log("  info all sessions: " + daemon.allSessions.length)
          later(300, function() {
            shot("search", function() {
              barPanel.showFolders()
              until("home to be read", function() { return barPanel.folderReady }, function() {
                later(300, function() { shot("folder", finish) })
              })
            })
          })
        })
      })
    })
  }

  function old() {
    console.log("old daemon")
    check("no usage request", daemon.canReadSubscriptions, false)
    check("no sign-in tiles it couldn't follow up", daemon.tiles.length, 0)
    later(100, function() { shot("panel", function() { voiceCases.run() }) })
  }

  property alias focusProbe: focusProbe

  PluginBarApi {
    id: barApi
    pluginId: "felan.bar"
    moduleName: "felan.bar"
    foreground: Commons.Color.foreground
    barForeground: foreground
    background: Commons.Color.background
    urgent: Commons.Color.urgent
    fontFamily: "sans-serif"
    barSize: 32
    property int requests: 0
    property int releases: 0
    _requestPopout: function(owner) { requests++; activePopout = owner }
    _releasePopout: function(owner) { releases++; if (activePopout === owner) activePopout = null }
  }

  VoiceCases { id: voiceCases; harness: shell; panel: barPanel; bar: barApi }

  FloatingWindow {
    implicitWidth: 420
    implicitHeight: 900
    color: Commons.Color.popups.background

    Item {
      id: stage
      x: 10
      y: 10
      width: 400
      height: 880

      // The popup's own surface, so a picture shows the theme as it reads.
      Rectangle {
        anchors.fill: parent
        color: Commons.Color.popups.background
      }

      BarPanel {
        id: barPanel
        bar: barApi
        width: 32
        height: 26
      }

      TextInput { id: focusProbe; width: 1; height: 1; opacity: 0 }
    }
  }

  Component.onCompleted: run()
}
