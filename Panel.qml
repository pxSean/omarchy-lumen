import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Lumen: a chosen metric (coolant temperature by default) in the bar, and a panel with quick controls for
// lumen's daemon. Everything goes through `lumenctl`, so the panel holds no state of
// its own beyond the last status snapshot.
// Left click: panel · right click: Lumen TUI · Enter in the panel: Lumen TUI.

Panel {
  id: root
  moduleName: "pxsean.lumen"
  ipcTarget: "pxsean.lumen"
  manageIpc: false

  // The shell's PATH may not include ~/.local/bin, so call the binaries directly.
  readonly property string home: Quickshell.env("HOME")
  // The lumen-icue AUR package installs to /usr/bin, lumen's install.sh to ~/.local/bin.
  readonly property var binDirs: ["/usr/bin", home + "/.local/bin"]
  property int probeIndex: 0
  property string binDir: ""
  readonly property string ctl: binDir + "/lumenctl"
  readonly property string tui: binDir + "/lumen-tui"
  readonly property string daemon: "lumen-icued"

  // Releases before 0.2.1 could fall back to a socket in /tmp and didn't check who was on
  // the other end, so another account on the machine could feed the panel false readings.
  // lumenctl 0.2.1 refuses such sockets and checks the daemon's user, so the panel only
  // talks to lumenctl 0.2.1 or newer.
  readonly property var minVersion: [0, 2, 1]
  readonly property string minVersionText: minVersion.join(".")
  property string ctlVersion: ""
  property bool versionOk: false
  // True once lumenctl has reported a version older than minVersion (or none at all).
  property bool outdated: false

  readonly property string lumenUrl: "https://github.com/pxSean/lumen"

  property var st: null
  property bool online: false
  // False once we've seen that lumenctl isn't there, so the panel can point at the install
  // instructions instead of saying the daemon is down.
  property bool installed: true
  readonly property bool showTemp: String(setting("showTemp", true)) !== "false"

  readonly property string fanGlyph: "󰈐"
  readonly property var coolant: st ? st.sensors.coolant : null

  // The metric shown in the bar and the panel header: any key of the status `metrics`
  // map (see `lumenctl metrics`). Names are for the header line.
  readonly property var metricNames: ({
    "coolant.temp": "Liquid", "cpu.temp": "CPU", "cpu.load": "CPU load",
    "gpu.temp": "GPU", "gpu.load": "GPU load", "gpu.power": "GPU power", "gpu.vram": "GPU memory",
    "igpu.temp": "iGPU", "igpu.load": "iGPU load", "mem.used": "Memory",
    "pump.rpm": "Pump", "pump.duty": "Pump", "fans.rpm": "Fans", "fans.duty": "Fans"
  })
  readonly property string metric: {
    var m = String(setting("metric", "coolant.temp"))
    return metricNames[m] !== undefined ? m : "coolant.temp"
  }
  // Click order for the panel's big number, same as the manifest's options.
  readonly property var metricOrder: ["coolant.temp", "cpu.temp", "gpu.temp", "igpu.temp",
    "cpu.load", "gpu.load", "igpu.load", "mem.used", "gpu.vram", "gpu.power",
    "pump.rpm", "pump.duty", "fans.rpm", "fans.duty"]

  // Steps to the next (or previous) metric this machine reports and saves it to the
  // widget's shell.json entry, as the clock does. Applied locally first so the panel
  // redraws on the click; the write comes back through the bar as the same value.
  function cycleMetric(step) {
    if (!st || !st.metrics) return
    var available = metricOrder.filter(function(k) { return st.metrics[k] !== undefined })
    if (available.length < 2) return
    var i = available.indexOf(metric)
    var next = available[((i < 0 ? 0 : i + step) + available.length) % available.length]
    var entry = { id: root.moduleName }
    for (var k in root.settings) if (k !== "id") entry[k] = root.settings[k]
    entry.metric = next
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  readonly property var metricValue: {
    if (!st) return null
    var v = st.metrics ? st.metrics[metric] : undefined
    if (v === undefined && metric === "coolant.temp") v = st.sensors.coolant
    return v === undefined ? null : v
  }
  readonly property bool critical: online && !!(st && st.critical)

  // Button models are only replaced when their contents change: each status poll
  // yields fresh arrays, and handing those to a Repeater would recreate every button
  // (resetting its highlight) every poll.
  property var layouts: []
  property var profileList: []

  function syncModels() {
    var out = []
    var screens = st && st.active.lcd.screens ? st.active.lcd.screens : []
    for (var i = 0; i < screens.length; i++)
      out.push({ mode: screens[i].name, label: screens[i].name.charAt(0).toUpperCase() + screens[i].name.slice(1) })
    out.push({ mode: "cycle", label: "Cycle" })
    out.push({ mode: "firmware", label: "Corsair" })
    if (JSON.stringify(out) !== JSON.stringify(layouts)) layouts = out
    var profiles = st ? st.profiles : []
    if (JSON.stringify(profiles) !== JSON.stringify(profileList)) profileList = profiles
  }

  // Presets apply to the `*` target; per-device overrides in the TUI still win.
  readonly property var lightingPresets: [
    { label: "Theme", args: ["light", "*", "static", "-c", "theme"], type: "static", color: "theme" },
    { label: "Accent", args: ["light", "*", "static", "-c", "theme:accent"], type: "static", color: "theme:accent" },
    { label: "Wave", args: ["light", "*", "wave"], type: "wave" },
    { label: "Rainbow", args: ["light", "*", "rainbow"], type: "rainbow" },
    { label: "Temp", args: ["light", "*", "temperature"], type: "temperature" },
    { label: "Off", args: ["light", "*", "off"], type: "off" }
  ]

  function deg(t, digits) {
    return (t === null || t === undefined) ? "--" : Number(t).toFixed(digits || 0) + "°"
  }

  // Formats a metric by its unit. `large` is the panel header, which has room for
  // a decimal on temperatures and a unit on speeds.
  function fmtMetric(key, v, large) {
    if (v === null || v === undefined) return "--"
    if (key.endsWith(".temp")) return Number(v).toFixed(large ? 1 : 0) + "°"
    if (key.endsWith(".power")) return Math.round(v) + "W"
    if (key.endsWith(".rpm")) return Math.round(v) + (large ? " rpm" : "")
    return Math.round(v) + "%"
  }

  function pct(v) {
    return (v === null || v === undefined) ? "--" : Math.round(v) + "%"
  }

  function zones() {
    var out = []
    if (!st) return out
    for (var i = 0; i < st.devices.length; i++)
      out = out.concat(st.devices[i].zones || [])
    return out
  }

  readonly property var pump: {
    var z = zones()
    for (var i = 0; i < z.length; i++) if (z[i].kind === "aio" || z[i].kind === "pump") return z[i]
    return null
  }

  readonly property string fanSummary: {
    var z = zones().filter(function(f) { return f.kind === "fan" && f.rpm !== null })
    if (z.length === 0) return "--"
    var rpm = 0, duty = 0
    for (var i = 0; i < z.length; i++) { rpm += z[i].rpm; duty += (z[i].duty || 0) }
    return z.length + "× " + Math.round(rpm / z.length) + " rpm · " + Math.round(duty / z.length) + "%"
  }

  readonly property var starLighting: st && st.active.lighting ? st.active.lighting["*"] : null

  function presetActive(p) {
    var l = starLighting
    if (!l || l.type !== p.type) return false
    return p.color === undefined || l.color === p.color
  }

  readonly property string barTooltip: {
    if (!installed) return "Lumen: lumen is not installed. Click for install instructions"
    if (outdated) return "Lumen: this widget needs lumen " + minVersionText + " or newer"
      + (ctlVersion ? " (found " + ctlVersion + ")" : "") + ". Click for update instructions"
    if (!online) return "Lumen: " + daemon + " is not running. Start it with: systemctl --user start " + daemon
    return "Coolant " + deg(coolant, 1) + " · CPU " + deg(st.sensors.cpu) + " · GPU " + deg(st.sensors.gpu)
      + (critical ? " · CRITICAL: fans at 100%" : "")
      + "\nProfile " + st.profile + " · right click for Lumen"
  }

  function parse(text) {
    try {
      st = JSON.parse(text)
      online = true
      syncModels()
    } catch (e) {
      online = false
    }
  }

  // True if `text` (lumenctl --version output, e.g. "lumenctl 0.2.1") is minVersion or newer.
  function versionAtLeast(text) {
    var m = /(\d+)\.(\d+)\.(\d+)/.exec(text)
    if (!m) return false
    for (var i = 0; i < 3; i++) {
      var n = parseInt(m[i + 1], 10)
      if (n !== minVersion[i]) return n > minVersion[i]
    }
    return true
  }

  function run(args) {
    if (actionProc.running || !versionOk) return
    actionProc.command = [root.ctl].concat(args)
    actionProc.running = true
  }

  function openInstallPage() {
    Quickshell.execDetached(["omarchy-launch-browser", root.lumenUrl])
    root.close()
  }

  // Every way of opening the TUI (right click, the panel button, Enter in the panel) comes
  // through here. lumen-tui talks to the daemon the same way lumenctl does, so it gets the
  // same minimum-version check; anything else opens the install page instead.
  function openTui() {
    if (!root.installed || !root.versionOk) {
      openInstallPage()
      return
    }
    Quickshell.execDetached(["omarchy-launch-tui", "--app-id=TUI.float", root.tui])
    root.close()
  }

  Process {
    id: statusProc
    command: [root.ctl, "status", "--json"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parse(text) }
    onExited: function(code) { if (code !== 0) root.online = false }
    onRunningChanged: if (running) statusWatchdog.restart(); else statusWatchdog.stop()
  }

  // A status call that hangs would leave the last sample on screen as if it were live
  // and block every later poll, so it gets an overall deadline. `lumenctl status` only
  // reads, so it is safe to kill.
  Timer {
    id: statusWatchdog
    interval: 8000
    onTriggered: {
      root.online = false
      statusProc.signal(9)
    }
  }

  // Finds lumenctl in each of binDirs in turn.
  Process {
    id: installCheck
    command: ["test", "-x", root.binDirs[root.probeIndex] + "/lumenctl"]
    onExited: function(code) {
      if (code === 0) {
        root.binDir = root.binDirs[root.probeIndex]
        root.installed = true
        root.probeIndex = 0
        versionCheck.running = true
      } else if (root.probeIndex + 1 < root.binDirs.length) {
        root.probeIndex++
        Qt.callLater(function() { installCheck.running = true })
      } else {
        root.probeIndex = 0
        root.binDir = ""
        root.installed = false
        root.versionOk = false
        root.outdated = false
      }
    }
  }

  // Reads lumenctl's version; status is only read once it's minVersion or newer.
  Process {
    id: versionCheck
    command: [root.ctl, "--version"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var t = text.trim()
        var m = /\d+\.\d+\.\d+\S*/.exec(t)
        root.ctlVersion = m ? m[0] : ""
        root.versionOk = root.versionAtLeast(t)
        root.outdated = !root.versionOk
        if (!root.versionOk) {
          root.online = false
          root.st = null
        }
      }
    }
  }

  Process {
    id: actionProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (text.trim() !== "") console.warn("lumen", text.trim())
    }
    onExited: if (root.versionOk) statusProc.running = true
    onRunningChanged: if (running) actionWatchdog.restart(); else actionWatchdog.stop()
  }

  // Likewise, a hung action would make every later button press do nothing.
  Timer {
    id: actionWatchdog
    interval: 12000
    onTriggered: actionProc.signal(9)
  }

  // The bar shows a live reading, so poll even while the panel is closed.
  Timer {
    interval: root.opened ? 1500 : 5000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (root.binDir !== "" && root.versionOk && !statusProc.running) statusProc.running = true
      if ((!root.online || root.binDir === "") && !installCheck.running) installCheck.running = true
    }
  }

  IpcHandler {
    // A hidden copy of each bar widget is created for measurement; only the
    // mounted one may own the IPC target.
    enabled: root.bar !== null
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
  }

  readonly property bool textMode: showTemp && online && metricValue !== null && !button.vertical
  readonly property string barValue: fmtMetric(metric, metricValue, false)
  readonly property real openPanelIndicatorWidth: textMode ? button.glyphPaintedWidth : 0

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  TextMetrics {
    id: labelMetrics
    font.family: button.fontFamily
    font.pixelSize: button.fontSize
    text: root.barValue
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // Omarchy 4.5 scales `text` to icon size and draws `labelText` at text size beside
    // it (like the battery widget). Older shells have no `labelText` and draw `text`
    // as is, so the reading goes in `text` there. Set in onCompleted because naming
    // a property the button lacks would stop the widget loading.
    readonly property bool hasLabel: "labelText" in button
    text: root.textMode && !hasLabel ? root.fanGlyph + " " + root.barValue : root.fanGlyph
    Component.onCompleted: if (hasLabel) labelText = Qt.binding(function() { return root.textMode ? root.barValue : "" })
    // Wide enough for the icon plus the measured reading, so "2210" fits like "29°".
    slotSize: Style.bar.iconSlot + (root.textMode ? Math.ceil(labelMetrics.advanceWidth) + Style.space(4) : 0)
    active: root.critical
    dimmed: !root.online
    tooltipText: root.barTooltip
    onPressed: function(b) {
      if (b === Qt.RightButton) root.openTui()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onActivateRequested: root.openTui()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: icon · title/status · chosen metric ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroTemp.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: root.fanGlyph
            color: root.critical ? root.bar.urgent : root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter

            RotationAnimation on rotation {
              running: root.opened && root.online
              loops: Animation.Infinite
              from: 0; to: 360
              duration: root.pump && root.pump.duty ? Math.max(600, 6000 - root.pump.duty * 50) : 6000
            }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: heroTemp.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Lumen"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              text: !root.installed ? "LUMEN NOT INSTALLED"
                : root.outdated ? "LUMEN UPDATE REQUIRED"
                : !root.online ? root.daemon.toUpperCase() + " NOT RUNNING"
                : root.critical ? "COOLANT CRITICAL · FANS 100%"
                : (root.metricNames[root.metric] + " · " + root.st.profile + " profile").toUpperCase()
              color: root.critical || !root.online ? root.bar.urgent : Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Text {
            id: heroTemp
            // The last reading would be stale once the daemon stops answering.
            visible: root.online
            textFormat: Text.PlainText
            text: root.fmtMetric(root.metric, root.metricValue, true)
            color: root.critical ? root.bar.urgent : root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.displayLarge
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            opacity: heroMouse.containsMouse ? 0.75 : 1

            // Click for the next reading, right click for the previous one.
            MouseArea {
              id: heroMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              acceptedButtons: Qt.LeftButton | Qt.RightButton
              onClicked: function(mouse) { root.cycleMetric(mouse.button === Qt.RightButton ? -1 : 1) }
            }
          }
        }

        // ---------- Offline help ----------
        Text {
          visible: !root.online
          width: parent.width
          wrapMode: Text.Wrap
          textFormat: Text.PlainText
          text: !root.installed
            ? "This widget is a front end for lumen, which controls Corsair iCUE LINK hardware. Install lumen first; the button below opens its instructions."
            : root.outdated
            ? "This widget needs lumen " + root.minVersionText + " or newer"
              + (root.ctlVersion ? "; you have " + root.ctlVersion : "")
              + ". Older releases don't check which user they're talking to. Update lumen with Omarchy's updater, then restart its daemon:\nomarchy update\nsystemctl --user restart lumen-icued\nIf you built lumen yourself, rebuild it from the latest release instead."
            : "lumen is installed, but its daemon isn't answering. Start it with:\nsystemctl --user start " + root.daemon
          color: Qt.darker(root.bar.foreground, 1.3)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        // ---------- Stats ----------
        Row {
          visible: root.online
          width: parent.width
          spacing: Style.space(20)

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { label: "CPU"; value: root.st ? root.deg(root.st.sensors.cpu) + " · " + root.pct(root.st.sensors.cpu_load) : "" }
            InfoPair { label: "GPU"; value: root.st ? root.deg(root.st.sensors.gpu) + " · " + root.pct(root.st.sensors.gpu_load) : "" }
          }

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.spacing.labelGap
            InfoPair { label: "Pump"; value: root.pump ? (root.pump.rpm || "--") + " rpm · " + root.pct(root.pump.duty) : "--" }
            InfoPair { label: "Fans"; value: root.fanSummary }
          }
        }

        // ---------- Profiles ----------
        PanelSeparator { visible: root.online; foreground: root.bar.foreground }

        ButtonSection {
          visible: root.online
          title: "PROFILE"
          columns: Math.max(1, Math.min(4, root.profileList.length))
          model: root.profileList
          labelOf: function(p) { return String(p).charAt(0).toUpperCase() + String(p).slice(1) }
          isActive: function(p) { return root.st && root.st.profile === p }
          onPicked: function(p) { root.run(["profile", p]) }
        }

        // ---------- AIO screen ----------
        PanelSeparator { visible: root.online && !!root.st.lcd; foreground: root.bar.foreground }

        ButtonSection {
          visible: root.online && !!root.st.lcd
          title: "AIO SCREEN"
          columns: 4
          model: root.layouts
          labelOf: function(l) { return l.label }
          isActive: function(l) { return root.st && root.st.active.lcd.show === l.mode }
          onPicked: function(l) { root.run(["lcd", l.mode]) }
        }

        // ---------- Lighting ----------
        PanelSeparator { visible: root.online; foreground: root.bar.foreground }

        ButtonSection {
          visible: root.online
          title: "LIGHTING · EVERYTHING"
          columns: 3
          model: root.lightingPresets
          labelOf: function(p) { return p.label }
          isActive: function(p) { return root.presetActive(p) }
          onPicked: function(p) { root.run(p.args) }
        }

        PanelSeparator { foreground: root.bar.foreground }

        Button {
          width: parent.width
          iconText: "󰒓"
          text: !root.installed ? "Install lumen" : root.outdated ? "Update lumen" : "Open Lumen"
          fontSize: Style.font.bodySmall
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
          bordered: true
          onClicked: root.openTui()
        }
      }
    }
  }

  // A titled grid of buttons. `model` items are mapped through labelOf/isActive.
  component ButtonSection: Column {
    id: section
    property string title: ""
    property int columns: 4
    property var model: []
    property var labelOf: function(item) { return String(item) }
    property var isActive: function(item) { return false }
    signal picked(var item)

    width: parent.width
    spacing: Style.space(10)

    PanelSectionHeader {
      text: section.title
      foreground: root.bar.foreground
      fontFamily: root.bar.fontFamily
    }

    Flow {
      id: flow
      width: parent.width
      spacing: Style.space(6)
      readonly property real cellWidth: (width - spacing * (section.columns - 1)) / section.columns

      Repeater {
        model: section.model
        Button {
          required property var modelData
          width: flow.cellWidth
          text: section.labelOf(modelData)
          fontSize: Style.font.bodySmall
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
          bordered: true
          active: section.isActive(modelData)
          onClicked: section.picked(modelData)
        }
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    InfoLabel { text: label }
    Item { width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2); height: 1 }
    InfoValue { text: value }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    opacity: 0.6
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
