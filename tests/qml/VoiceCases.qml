import QtQuick
import Quickshell
import qs.Commons as Commons

// Integration only: detailed timer/model/protocol failures belong to the unit
// suites. This drives the real Panel, Voice, settings and bridge over sockets.
Scope {
  id: root
  required property var harness
  required property var panel
  required property var bar
  property var secondary: null
  readonly property var voice: panel.voice
  readonly property var controls: panel.panelVoiceControls
  readonly property var settings: panel.panelSettings
  Component { id: sibling; BarPanel { width: 32; height: 26 } }
  TalkKeyCases { id: talkKeyCases; cases: root }

  function check(name, got, want) { harness.check(name, got, want) }
  function later(ms, fn) { harness.later(ms, fn) }
  function until(name, condition, fn) { harness.until(name, condition, fn) }
  function ipc(method) {
    var answer = Commons.IpcRegistry.call("felan.bar", method, [])
    if (!answer.ran) check("IPC " + method + " is registered", false, true)
    return answer.output
  }
  function find(item, name) {
    if (!item) return null
    if (item.objectName === name) return item
    var children = item.children || []
    for (var i = 0; i < children.length; i++) {
      var found = find(children[i], name)
      if (found) return found
    }
    return null
  }
  function plain(item, text) {
    if (!item) return false
    if (item.text === text && item.textFormat === Text.PlainText) return true
    var children = item.children || []
    for (var i = 0; i < children.length; i++) if (plain(children[i], text)) return true
    return false
  }
  function activate(kind) {
    panel.pointAt(kind)
    check("keyboard target " + kind, panel.hasKey(kind), true)
    panel.activate(0)
  }
  function targets() { return panel.keyTargets.map(function(row) { return row.kind }).join(",") }
  function more(next) {
    panel.open()
    until("More trigger and idle Voice controls", function() { return find(panel, "moreButton") && controls && panel.canConfigureVoice }, function() {
      var content = panel.panelFlick.parent
      var menu = find(content, "moreMenu")
      var trigger = find(content, "moreButton")
      check("home exposes More, not a separate settings target", targets().includes("more") && !targets().includes("settings"), true)
      activate("more")
      check("More stays in the current home panel", panel.opened && panel.view === "home" && panel.moreOpen, true)
      check("menu targets are Settings first, then daemon actions only", targets(), "settings,logs,restart,stop")
      check("keyboard opening selects Settings", panel.hasKey("settings"), true)
      until("menu keyboard focus", function() { return content.menuKeys.activeFocus }, function() {
        var position = menu.mapToItem(content, 0, 0)
        var anchor = trigger.mapToItem(content, 0, trigger.height)
        check("menu is visible inside the existing panel content", menu.visible && menu.parent === content.menuKeys
          && position.x >= 0 && position.y >= anchor.y && position.x + menu.width <= content.width + 1
          && position.y + menu.height <= content.height + 1 && menu.height > 0, true)
        var rows = ["moreSettings", "moreLogs", "moreRestart", "moreStop"].map(function(name) { return find(menu, name) })
        check("all four menu rows are enabled and in reading order", rows.every(function(row, i) {
          return row && row.visible && row.enabled && row.height > 0 && (!i || row.y >= rows[i - 1].y + rows[i - 1].height)
        }), true)
        check("Settings label and shortcut are visible plain text", rows[0].text === "Settings…" && plain(rows[0], "Ctrl+,"), true)
        check("Stop label remains plain text", plain(rows[3], "Stop daemon"), true)
        check("idle More never starts audio or another popout", !voice._processActive && ipc("voiceStatus") === "off"
          && !bar.activePopout && bar.requests + bar.releases === 0, true)
        harness.shot("more-menu", function() {
          content.closeRequested()
          check("Escape closes only More and restores its cursor", panel.opened && !panel.moreOpen && panel.hasKey("more"), true)
          until("focus returned from More", function() { return content.activeFocus }, function() {
            panel.toggleMore(false)
            check("pointer opening does not select a menu row", panel.moreOpen && !panel.cursorActive, true)
            panel.toggleMore(false)
            check("More trigger toggles closed", !panel.moreOpen && panel.hasKey("more"), true)
            activate("more")
            panel.daemon.action = "fixture-busy"
            check("busy daemon actions are disabled and excluded", targets() === "settings,logs"
              && !find(menu, "moreRestart").enabled && !find(menu, "moreStop").enabled, true)
            panel.activateMore("restart"); panel.activateMore("stop")
            check("busy actions cannot dispatch", panel.moreOpen && panel.daemon.action === "fixture-busy", true)
            panel.daemon.action = ""
            panel.close()
            check("panel closure resets More and its targets", !panel.moreOpen && !panel.keyTargets.length, true)
            for (var kind of ["settings", "logs", "restart", "stop"]) panel.activateMore(kind)
            content.textKey(",", Qt.ControlModifier)
            check("closed menu and shortcut cannot dispatch", !panel.opened && !panel.moreOpen && panel.view === "home"
              && panel.daemon.action === "" && !voice._processActive, true)
            panel.open()
            check("reopening starts at home with More closed", panel.view === "home" && !panel.moreOpen, true)
            next()
          })
        })
      })
    })
  }
  function unavailableSettings(expectedTargets, explanation) {
    activate("more")
    check("unavailable Settings is disabled and skipped", !find(panel, "moreSettings").enabled && targets() === expectedTargets, true)
    check("unavailable Settings explains why", plain(find(panel, "moreMenu"), explanation), true)
    panel.activateMore("settings")
    panel.panelFlick.parent.textKey(",", Qt.ControlModifier)
    check("unavailable Settings and Ctrl+, cannot open a view or bridge", panel.view === "home" && panel.moreOpen && !voice._processActive, true)
    panel.closeMore()
  }
  function stopped(next) {
    until("Voice bridge cleanup", function() { return !voice._processActive }, function() {
      check("no active or held input after cleanup", voice.active || voice.held, false)
      check("safe off status contains no captions or session", ipc("voiceStatus"), "off")
      next()
    })
  }
  function done() {
    if (secondary) { secondary.destroy(); secondary = null }
    check("Voice never requests another popout", bar.requests + bar.releases, 0)
    harness.finish()
  }
  function start(next) {
    panel.open()
    until("Start call control", function() { return controls && controls.actions.indexOf("voiceStart") >= 0 }, function() {
      activate("voiceStart")
      until("real voice status", function() { return voice.inCall && voice.phase === "speaking" }, next)
    })
  }
  function run() {
    until("Voice IPC election", function() { return !!voice }, function() {
      check("idle UI never launches bridge", voice._processActive, false)
      check("idle IPC is off", ipc("voiceStatus"), "off")
      check("managed shortcut is read only from fixture home", panel.shortcutEnabled, harness.scenario !== "voice-settings")
      if (harness.scenario === "old") { old(); return }
      check("fake daemon advertises voice connect", voice.supported, true)
      if (harness.scenario === "voice-race") races()
      else if (harness.scenario === "voice-settings") configure()
      else if (harness.scenario === "voice-error") errors()
      else if (harness.scenario === "waiting") start(function() {
        check("the sole waiting session is acknowledged before start", voice.focus, "s1")
        check("engine focus title reaches panel", controls.sessionTitle, "Waiting session")
        activate("voiceEnd")
        stopped(done)
      })
      else normal()
    })
  }
  function choose(field, value) {
    var index = settings.rows.findIndex(function(row) { return row.field === field })
    panel.pointAt("preference", index)
    check("setting keyboard target " + field, panel.hasKey("preference", index), true)
    panel.activate(0)
    check("opened " + field + " picker", settings.field, field)
    if (value === undefined) return
    index = settings.rows.findIndex(function(row) { return row.value === value })
    panel.pointAt("preference", index)
    check("picker target " + value, panel.hasKey("preference", index), true)
    panel.activate(0)
  }
  function save(changes, next) {
    if (!changes.length) { next(); return }
    var change = changes.shift()
    choose(change[0], change[1])
    until("setting acknowledged " + change[0], function() {
      return !voice.saving && voice.preferences && voice.preferences[change[0]] === change[1]
    }, function() {
      check("saved without a settings error", voice.settingsError, "")
      save(changes, next)
    })
  }
  function configure() {
    activate("more")
    activate("settings")
    check("Talk key is available before delayed settings arrive",
      settings.rows.map(function(row) { return row.field }).join(","), "talkKey")
    check("pending engine choices explain loading", plain(settings, "Loading voice settings…"), true)
    choose("talkKey")
    check("Talk key opens immediately without a Voice bridge", settings.picking && !voice._processActive, true)
    until("private shortcut inspection", function() { return !panel.talkKey.busy && settings.rows.length === 17 }, function() {
      harness.fixture("inspect", function(state) {
        check("cold Talk key opens without an engine or bridge process", state.bridges + state.engines, 0)
        check("one daemon read is deliberately still pending", state.daemon.some(function(row) {
          return row.event === "delayed" && row.op === "config.get"
        }) && !state.daemon.some(function(row) { return row.event === "reply" && row.op === "config.get" }), true)
        check("models can return independently of the delayed config", state.daemon.some(function(row) {
          return row.event === "reply" && row.op === "host.voice.models" && row.outcome === "accepted"
        }), true)
        harness.shot("talk-key-loading", function() {
          harness.fixture("release-settings", function() {
            until("fast daemon settings while picker stays open", function() { return !!voice.preferences }, function() {
              check("fast settings do not interrupt Talk key", settings.field, "talkKey")
              talkKeyCases.run(configureLoaded)
            })
          })
        })
      })
    })
  }
  function configureLoaded() {
    until("voice choices without audio", function() { return settings && settings.rows.length === 5 }, function() {
      check("Settings replaces More in the same panel", panel.opened && panel.view === "voice" && !panel.moreOpen, true)
      check("settings do not start a call", ipc("voiceStatus"), "off")
      check("full settings use daemon reads without a bridge", voice._processActive, false)
      check("settings do not expose the terminal key", JSON.stringify(voice.preferences).includes("never-display"), false)
      check("no misleading Right Option hint", plain(settings, "Panel button only"), true)
      check("provider and auto defaults", settings.rows[1].detail + "/" + settings.rows[2].detail, "Provider default/Auto")
      panel.panelFlick.parent.closeRequested()
      check("Escape from settings returns home to More", panel.view === "home" && panel.hasKey("more"), true)
      until("settings focus returned to home", function() { return panel.panelFlick.parent.activeFocus }, function() {
        panel.panelFlick.parent.textKey(",", Qt.ControlModifier)
        until("Ctrl+, opens settings without More", function() { return panel.view === "voice" && settings.rows.length === 5 }, function() {
          check("Ctrl+, never starts audio or another popout", ipc("voiceStatus") === "off" && !bar.activePopout && bar.requests + bar.releases === 0, true)
          configureChoices()
        })
      })
    })
  }
  function configureChoices() {
    harness.shot("settings", function() {
      choose("model", "offline/fake")
      check("unavailable model cannot be selected", !voice.saving && settings.picking, true)
      settings.back()
      choose("language")
      panel.setQuery("bul")
      check("language filter", settings.rows.length, 1)
      check("picker takes text input", find(settings, "voiceFilter").activeFocus, true)
      harness.shot("filter", function() {
        panel.viewKey({ key: Qt.Key_Escape, modifiers: 0, text: "" })
        check("Escape clears filter first", settings.picking && panel.query === "", true)
        panel.viewKey({ key: Qt.Key_Escape, modifiers: 0, text: "" })
        check("Escape returns to language row", !settings.picking && panel.hasKey("preference", 2), true)
        choose("voice", "maple")
        check("first save shows Saving without starting a call", voice.saving && talkKeyCases.shown(settings, "Saving…")
          && ipc("voiceStatus") === "off", true)
        until("first save receives real engine acknowledgement", function() {
          return !voice.saving && voice.preferences && voice.preferences.voice === "maple"
        }, function() {
          harness.fixture("inspect", function(state) {
            check("first save alone starts the existing bridge and fake engine", state.bridges + "/" + state.engines, "1/1")
            check("first save sends the selected preference and no audio command", JSON.stringify(state.commands),
              JSON.stringify([{ type: "settings", settings: { model: "fixture/fake", voice: "maple" } }]))
            save([["language", "bg"], ["updates", "after-you-speak"], ["model", "fixture/other"]], function() {
              check("no voice picker for a model without voices, but Talk key remains", settings.rows.length, 4)
              save([["model", "fixture/fake"], ["voice", "juniper"]], function() {
                panel.close()
                stopped(function() { start(liveSettings) })
              })
            })
          })
        })
      })
    })
  }
  function liveSettings() {
    activate("more")
    activate("settings")
    until("active call settings rendered", function() { return !!find(settings, "voiceSetting-talkKey") }, liveSettingsReady)
  }
  function liveSettingsReady() {
    check("active call stays pinned in settings", controls.inCall && controls.visible, true)
    check("choice persists across reconnect", voice.preferences.voice, "juniper")
    var talk = settings.rows.findIndex(function(row) { return row.field === "talkKey" })
    check("Talk key is disabled during an ongoing call", settings.rows[talk].disabled
      && !find(settings, "voiceSetting-talkKey").enabled, true)
    settings.activate(talk)
    panel.talkKey.apply("F8", false)
    check("ongoing call cannot change or open Talk key", settings.field === "" && !panel.talkKey.busy && voice.inCall, true)
    check("settings explain why Talk key is unavailable during calls", plain(settings,
      "End the call or dismiss Voice before changing the talk key."), true)
    choose("voice")
    panel.setQuery("no matching voice")
    panel.viewKey({ key: Qt.Key_Return, modifiers: 0, text: "" })
    check("no match cannot activate a call action", !panel.keyTargets.length && voice.inCall && settings.picking, true)
    settings.back()
    choose("language", "fr")
    until("failed setting", function() { return voice.settingsError !== "" }, function() {
      check("save failure is plain and preserves call", plain(settings, "Could not save <i>French</i>.") && voice.inCall, true)
      check("rejected save keeps confirmed value", voice.preferences.language, "bg")
      harness.shot("settings-error", function() {
        save([["language", ""], ["voice", ""], ["updates", "immediate"]], function() {
          settings.back()
          check("settings back restores More keyboard cursor", panel.hasKey("more"), true)
          panel.showSearch()
          panel.setQuery("no matching sessions")
          panel.viewKey({ key: Qt.Key_Return, modifiers: 0, text: "" })
          check("empty search cannot trigger a call action", !panel.keyTargets.length && voice.inCall, true)
          panel.setQuery("stats")
          until("search selection focuses ongoing call", function() { return voice.focus === "s1" }, function() {
            panel.showHome(false)
            activate("voiceEnd")
            stopped(done)
          })
        })
      })
    })
  }
  function normal() {
    secondary = sibling.createObject(panel.parent, { x: 40, bar: bar })
    check("monitors elect one shared controller", secondary.voice === voice && panel.voiceHost === panel, true)
    more(normalCall)
  }
  function normalCall() {
    start(function() {
      check("call IPC is mode only", ipc("voiceStatus"), "call")
      check("active bar warns of microphone", panel.barIconColor.toString(), panel.urgent.toString())
      check("actual engine focus reaches controller", voice.focus, "s4")
      check("engine title reaches session action", controls.sessionTitle, "<b>Voice title</b>")
      check("engine title markup remains plain", plain(controls, find(controls, "voiceSession").text), true)
      check("captions cross bridge into UI", controls.recentCaptions.length, 3)
      check("user markup renders literally", plain(controls, "<b>Hello</b> & goodbye"), true)
      check("updated assistant caption renders literally", plain(controls, "Ready <i>literally</i>."), true)
      check("private engine settings never reach QML", voice._status.settings, undefined)
      check("Hold has no one-shot keyboard action", panel.keyTargets.some(function(t) { return t.kind === "voiceHold" }), false)
      var muted = voice.micMuted
      activate("more")
      check("active call menu isolates keyboard actions", targets(), "settings,logs,restart,stop")
      check("More preserves active call controls and captions", controls.visible && controls.inCall
        && plain(controls, "Ready <i>literally</i>.") && voice.micMuted === muted && !bar.activePopout, true)
      panel.closeMore()
      check("dismissing More restores active End call target", panel.keyTargets.some(function(t) { return t.kind === "voiceEnd" }) && controls.inCall, true)
      panel.showSearch()
      until("search focus", function() { return panel.panelFlick.parent.filterInput.activeFocus }, function() {
        check("End call pinned while searching", controls.visible && panel.voiceActions.indexOf("voiceEnd") >= 0, true)
        panel.showFolders()
        later(100, function() {
          check("End call pinned in folder picker", controls.visible && panel.voiceActions.indexOf("voiceEnd") >= 0, true)
          panel.showHome(false)
          panel.panelFlick.contentY = 250
          check("voice controls stay outside scrolling list", controls.parent.y >= panel.panelFlick.y + panel.panelFlick.height, true)
          harness.shot("voice-panel", function() {
            harness.focusProbe.forceActiveFocus()
            panel.close()
            later(250, closedPanel)
          })
        })
      })
    })
  }
  function barOnly() {
    return !panel.opened && (!controls || !controls.visible) && !bar.activePopout
      && !find(panel, "voiceOverlay") && (!secondary || !secondary.opened && !secondary.ownedVoice._processActive)
  }
  function closedPanel() {
    check("panel closure preserves call with only the bar indicator", barOnly() && voice.inCall, true)
    check("talking never steals keyboard focus", harness.focusProbe.activeFocus, true)
    panel.open()
    until("reopened panel shows the same call", function() { return controls && controls.inCall }, function() {
      check("current captions reappear on demand", plain(controls, "Ready <i>literally</i>."), true)
      // Simulate a focused session outside the recent cache. Resolve its row
      // and cwd from actual paged daemon replies, never the Voice display data.
      panel.daemon.sessions = []
      panel.daemon.allSessions = []
      panel.daemon.allPageSize = 2
      panel.openVoiceSession()
      until("focused session paged resolution", function() { return !panel.daemon.allLoading && panel.pendingVoiceSession === "" }, function() {
        check("focused daemon row resolves without fabrication", panel.daemon.allSessions.some(function(row) { return row.session === voice.focus }), true)
        screenLock()
      })
    })
  }
  function screenLock() {
    bar.sessionLocked = true
    check("screen lock immediately hides captions", !!controls && controls.visible, false)
    stopped(function() {
      ipc("voiceDown")
      check("screen lock ignores shortcut down", voice.held || voice._processActive, false)
      ipc("voiceUp")
      bar.sessionLocked = false
      later(300, function() {
        check("unlock never resumes a cancelled call", voice.active || voice.held, false)
        ipc("voiceDown")
        check("unlocked shortcut begins a pending hold", voice.held, true)
        bar.sessionLocked = true
        check("screen lock cancels pending held gesture", voice.held || voice._processActive, false)
        bar.sessionLocked = false
        later(350, function() {
          check("unlock never replays cancelled hold threshold", voice.active || voice.held || voice._processActive, false)
          taps()
        })
      })
    })
  }
  function doubleTap(next) {
    ipc("voiceDown"); ipc("voiceUp")
    later(80, function() { ipc("voiceDown"); ipc("voiceUp"); next() })
  }
  function taps() {
    ipc("voiceUp") // Unmatched releases cannot resurrect intent.
    ipc("voiceDown"); ipc("voiceUp")
    later(450, function() {
      check("lone Right Option tap never opens microphone", voice._processActive || voice.active, false)
      doubleTap(function() {
        until("Right Option double-tap call", function() { return voice.inCall && voice.phase === "speaking" }, function() {
          check("double-tap keeps calls in the bar", barOnly(), true)
          doubleTap(function() { stopped(ptt) })
        })
      })
    })
  }
  function ptt() {
    ipc("voiceDown"); ipc("voiceDown")
    until("held PTT over real control socket", function() { return voice.active && voice.held && !voice.micMuted }, function() {
      check("duplicate down is one PTT, not a call", !voice.inCall && ipc("voiceStatus") === "ptt", true)
      check("held PTT never opens a call dialog", barOnly(), true)
      ipc("voiceUp"); ipc("voiceUp")
      until("PTT release acknowledged", function() { return !voice.held && voice.micMuted }, function() {
        check("warm PTT stays in the bar", !voice.inCall && barOnly(), true)
        panel.open()
        until("warm PTT controls in panel", function() { return controls && controls.live }, function() {
          activate("voiceDismiss")
          stopped(pointer)
        })
      })
    })
  }
  function pointer() {
    panel.open()
    later(100, function() {
      check("Hold is pointer-only", find(controls, "voiceHold").focusPolicy, Qt.NoFocus)
      controls.beginPointer()
      var rect = controls._holdRect
      until("pointer hold changes idle/live controls", function() { return voice.active && !voice.micMuted }, function() {
        check("pointer grab survives idle/live layout change", controls._pointerVoice === voice && controls._holdRect === rect, true)
        controls.releasePointer()
        until("pointer release mutes", function() { return !voice.held && voice.micMuted }, function() {
          check("muted PTT offers another hold without dismissing captions", find(controls, "voiceHoldPointer").visible, true)
          controls.beginPointer()
          until("another pointer turn in the warm connection", function() { return voice.held && !voice.micMuted }, function() {
            check("repeat hold did not start a hands-free call", voice.inCall, false)
            panel.close() // Losing the pointer surface must release and cancel.
            stopped(function() {
              check("panel closure destroys or clears stuck pointer capture", !controls || controls._pointerVoice === null, true)
              ipc("voiceUp")
              check("late release after cancellation remains off", voice.active, false)
              done()
            })
          })
        })
      })
    })
  }
  function races() {
    panel.close()
    ipc("voiceDown")
    until("engine connecting after forwarded hold", function() { return voice._ready && voice._status.phase === "connecting" }, function() {
      ipc("voiceUp")
      stopped(function() {
        later(1000, function() {
          check("released connecting hold never becomes hot later", voice.active || voice._processActive, false)
          ipc("voiceDown")
          until("second hold awaiting initial status", function() { return voice._processActive && !voice._ready }, function() {
            ipc("voiceUp")
            ipc("voiceDown") // Racing down during shutdown must not be queued.
            ipc("voiceUp")
            stopped(function() {
              later(1100, function() {
                check("released cold/racing press never replays", voice.active || voice.held || voice._processActive, false)
                done()
              })
            })
          })
        })
      })
    })
  }
  function errors() {
    panel.open()
    later(100, function() {
      activate("voiceStart")
      until("provider error and adapter cleanup", function() { return voice.error !== "" && !voice._processActive }, function() {
        check("provider error reaches UI", controls.errorText, "Fixture provider failed. Try again.")
        check("error keyboard actions are Dismiss/Retry", controls.actions.join(","), "voiceDismiss,voiceRetry")
        check("error is plain text", plain(controls, voice.error), true)
        harness.shot("voice-error-panel", function() {
          panel.close()
          later(200, function() {
            check("error stays in the bar without opening a dialog", barOnly() && voice.error !== "", true)
            panel.open()
            activate("voiceRetry")
            until("explicit retry clears stale error and starts call", function() { return voice.inCall && voice.phase === "speaking" }, function() {
              check("retry clears error without replaying held input", voice.error === "" && !voice.held, true)
              panel.open()
              later(100, function() { activate("voiceEnd"); stopped(done) })
            })
          })
        })
      })
    })
  }
  function old() {
    check("older daemon exposes only Update Felan", controls.actions.join(","), "voiceUpdate")
    ipc("voiceDown"); ipc("voiceUp")
    check("unsupported shortcut cannot start bridge or settings", voice._processActive || panel.canConfigureVoice, false)
    unavailableSettings("logs,restart,stop", "Voice needs a newer Felan")
    activate("voiceUpdate")
    check("Update action closes panel", panel.opened, false)
    panel.daemon.connected = false
    panel.open()
    later(100, function() {
      check("disconnected panel hides Voice actions", controls.visible || panel.voiceActions.length > 0, false)
      ipc("voiceDown"); ipc("voiceUp")
      check("disconnected shortcut cannot start bridge", voice._processActive, false)
      unavailableSettings("logs", "Connect to the daemon to change Voice settings.")
      activate("more")
      check("disconnected daemon menu disables restart and stop", !find(panel, "moreRestart").enabled && !find(panel, "moreStop").enabled, true)
      panel.activateMore("restart"); panel.activateMore("stop")
      check("disconnected daemon actions cannot dispatch", panel.daemon.action === "" && panel.moreOpen, true)
      panel.close()
      done()
    })
  }
}
