import Quickshell
import QtQuick
import qs.Commons as Commons

// Drives the real Panel.qml against tools/fake-daemon.mjs: connects over the
// socket, opens the panel, checks what it shows, and saves a picture of each
// state to $FELAN_BAR_SHOTS. tests/qml.mjs builds the harness and reads the
// tally this prints.
ShellRoot {
  id: shell

  readonly property string scenario: Quickshell.env("FELAN_BAR_SCENARIO") || "running"
  readonly property string shots: Quickshell.env("FELAN_BAR_SHOTS") || ""
  property int failures: 0

  function check(name, got, want) {
    if (String(got) === String(want)) console.log("  ok   " + name)
    else {
      failures++
      console.log("  FAIL " + name + ": got " + JSON.stringify(got) + ", wanted " + JSON.stringify(want))
    }
  }

  function shot(name, then) {
    if (shots === "") { then(); return }
    // Tight around the panel, which hangs below the bar button.
    for (var i = 0; i < barPanel.children.length; i++) {
      var child = barPanel.children[i]
      if (child.contentWidth !== undefined && child.visible) stage.height = child.y + child.height + 20
    }
    stage.grabToImage(function(result) {
      result.saveToFile(shots + "/" + scenario + "-" + name + (Quickshell.env("FELAN_BAR_THEME") ? "-" + Quickshell.env("FELAN_BAR_THEME") : "") + ".png")
      then()
    })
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
      barPanel.open()
      later(scenario === "live" ? 2500 : 400, function() {
        if (scenario === "live") liveDaemon()
        else if (scenario === "running") running()
        else if (scenario === "waiting") waiting()
        else if (scenario === "limit") limit()
        else if (scenario === "old") old()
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
                later(300, function() { shot("codex", finish) })
              })
            })
          })
        })
      })
    })
  }

  function waiting() {
    console.log("waiting")
    check("status line", barPanel.statusLine, "1 session needs you")
    check("the bar icon asks for attention", daemon.barState, "attention")
    check("the notice is the waiting session", barPanel.noticeKind, "waiting")
    barPanel.daemonShown = true
    later(300, function() { shot("panel", finish) })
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
    console.log("  info status: " + barPanel.statusLine + "; sessions: " + daemon.sessions.length
      + "; usage request: " + daemon.canReadSubscriptions + "; tiles: " + daemon.tiles.map(function(t) { return t.name }).join(","))
    barPanel.daemonShown = true
    later(300, function() { shot("panel", finish) })
  }

  function old() {
    console.log("old daemon")
    check("no usage request", daemon.canReadSubscriptions, false)
    check("no sign-in tiles it couldn't follow up", daemon.tiles.length, 0)
    later(100, function() { shot("panel", finish) })
  }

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
        width: 32
        height: 26
      }
    }
  }

  Component.onCompleted: run()
}
