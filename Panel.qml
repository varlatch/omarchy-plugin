import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Anchored popout under the bar widget: sessions with live countdowns and
// the actions that make sense for the current state. All reads come from
// the host widget's `status --json` poll; buttons are the only network
// paths (login/renew, logout, verify). Sign-in runs without a terminal:
// while it waits on the browser, the panel shows it with open link/cancel.
Panel {
  id: root
  moduleName: "varlatch"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property var servers: hostWidget ? hostWidget.servers : []
  readonly property string sessionState: hostWidget ? hostWidget.sessionState : "unavailable"
  readonly property string menuHelper: hostWidget ? hostWidget.menuHelper : ""
  // Browser sign-in waiting on its callback ({server, url, pid}) or null.
  readonly property var pendingLogin: hostWidget ? hostWidget.pendingLogin : null

  readonly property color fg: bar ? bar.foreground : Color.foreground
  readonly property color dim: Qt.darker(fg, 1.55)
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  // Close to expiry, same amber as the bar icon. Red stays for expired.
  readonly property color amber: "#e0993e"
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Live countdowns while open.
  property double nowMs: Date.now()
  Timer { interval: 10000; running: root.opened; repeat: true; onTriggered: root.nowMs = Date.now() }
  // Opening also re-reads the CLI version, so a CLI updated outside the
  // plugin shows at once, and (checkUpdates on) checks for a release when
  // the last check is over an hour old, instead of up to 12 hours.
  onOpenedChanged: {
    if (opened) {
      nowMs = Date.now()
      if (hostWidget) {
        hostWidget.refreshVersion(3600)
        hostWidget.checkPluginUpdate()
      }
      if (hostWidget) hostWidget.refreshBrowsers()
      // Every avatar's picture waits for a load check made after this.
      avatarFloor = wantAvatars()
    } else {
      connecting = false
      connectError = ""
      expandedServer = ""
      pickerServer = ""
      avatarOk = ({})
    }
  }

  // ---- Which browser profile opens links (Varlatch ADR-0073, Amendment
  // 2): each server's own choice, or the default one. Read from the
  // helper's browser.json; changed with `varlatch browser set` and `unset`
  // through the helper. A profile is its installation ID and directory key,
  // never a name or a path. Local names and accounts are plain text only.
  readonly property bool browserCapable: hostWidget ? hostWidget.browserCapable : false
  readonly property var browserInfo: hostWidget ? hostWidget.browserInfo : null
  readonly property var installs: browserInfo && Array.isArray(browserInfo.installations) ? browserInfo.installations : []
  // Profiles hidden from the picker's full list (the helper's hidden.json).
  readonly property var hiddenPairs: hostWidget && Array.isArray(hostWidget.hiddenPairs) ? hostWidget.hiddenPairs : []
  // The picker showing: a server address, "default", or "" for none; and
  // in it, the full list, its filter, and whether hidden profiles show.
  property string pickerServer: ""
  property bool pickerAll: false
  property string pickerFilter: ""
  property bool pickerShowHidden: false
  property bool filterFocused: false
  onPickerServerChanged: {
    pickerAll = false
    pickerFilter = ""
    pickerShowHidden = false
    filterFocused = false
  }
  function togglePicker(server) { pickerServer = pickerServer === server ? "" : server }

  function installName(id) {
    var names = { chrome: "Chrome", chromium: "Chromium", edge: "Edge", brave: "Brave" }
    return names[id] || String(id)
  }
  function findProfile(install, directory) {
    if (!directory) return null
    for (var i = 0; i < installs.length; i++) {
      if (installs[i].install !== install) continue
      var profiles = installs[i].profiles || []
      for (var j = 0; j < profiles.length; j++)
        if (profiles[j] && profiles[j].directory === directory) return profiles[j]
    }
    return null
  }
  function nonEmpty(x) { return x !== "" }
  // The browser, local name and account (tooltips, the inherited choice).
  function choiceText(c) {
    if (!c || !c.install || c.install === "system") return "System default"
    var t = installName(c.install)
    if (!c.profile) return t + " · last used profile"
    var p = findProfile(c.install, c.profile)
    if (!p) return t + " · " + c.profile + " (not found here)"
    return [t, String(p.localName || ""), String(p.account || "")].filter(nonEmpty).join(" · ")
  }
  function defaultChoice() {
    var d = browserInfo ? browserInfo.default : null
    return d && d.source === "default" ? d : null
  }
  function ownChoice(server) {
    var m = browserInfo && browserInfo.servers ? browserInfo.servers[server] : null
    return m && m.source === "server" ? m : null
  }
  // The choice a server's links open in (its own, else the default, else
  // the system's), as `browser show` gives it; "default" for the default.
  function resolvedChoice(server) {
    var system = { source: "system", install: "system", app: false }
    if (server === "default") return defaultChoice() || system
    var m = browserInfo && browserInfo.servers ? browserInfo.servers[server] : null
    if (m && typeof m === "object" && typeof m.install === "string") return m
    return defaultChoice() || system
  }
  function selector(server) { return server === "default" ? ["--default"] : ["--server", server] }
  function pairKey(install, directory) { return install + "\n" + (directory || "") }
  // The choices in use: the default and every server's own choice, once per
  // installation and directory (none: the last used profile). Never hidden.
  function inUseChoices() {
    var list = [defaultChoice()], out = [], seen = {}
    for (var i = 0; i < servers.length; i++) list.push(ownChoice(servers[i].server))
    for (var j = 0; j < list.length; j++) {
      var c = list[j]
      if (!c || typeof c.install !== "string" || c.install === "system") continue
      var dir = typeof c.profile === "string" ? c.profile : ""
      var k = pairKey(c.install, dir)
      if (seen[k]) continue
      seen[k] = true
      out.push({ install: c.install, directory: dir, hidden: false })
    }
    return out
  }
  function isHidden(install, directory) {
    return hiddenPairs.some(function (h) { return !!h && h.install === install && h.directory === directory })
  }
  // A picker row's text: the local name (else the account, else the
  // directory), then the browser, the account and the directory key. A row
  // for an installation without a profile: its name, ID and "last used
  // profile".
  function rowTitle(install, directory) {
    if (!directory) return installName(install)
    var p = findProfile(install, directory)
    var name = p ? String(p.localName || "") || String(p.account || "") : ""
    return name !== "" ? name : directory
  }
  function rowDetail(install, directory) {
    if (!directory) return install + " · last used profile"
    var p = findProfile(install, directory)
    var parts = [installName(install)]
    if (p && p.localName && p.account) parts.push(String(p.account))
    parts.push(p ? directory : directory + " (not found here)")
    return parts.join(" · ")
  }
  // The full list: every profile of every installation, then that
  // installation's last used profile; hidden profiles only on request. The
  // filter is a case-insensitive substring of the row's text or the ID.
  function fullRows(filter, showHidden) {
    var f = String(filter || "").toLowerCase(), out = []
    function add(row) {
      var text = (rowTitle(row.install, row.directory) + " " + rowDetail(row.install, row.directory) + " " + row.install).toLowerCase()
      if (f === "" || text.indexOf(f) >= 0) out.push(row)
    }
    for (var i = 0; i < installs.length; i++) {
      var inst = installs[i].install
      var profiles = installs[i].profiles || []
      for (var j = 0; j < profiles.length; j++) {
        if (!profiles[j] || typeof profiles[j].directory !== "string") continue
        var hidden = isHidden(inst, profiles[j].directory)
        if (hidden && !showHidden) continue
        add({ install: inst, directory: profiles[j].directory, hidden: hidden })
      }
      add({ install: inst, directory: "", hidden: false })
    }
    return out
  }
  function hiddenCount() {
    var n = 0
    for (var i = 0; i < installs.length; i++) {
      var profiles = installs[i].profiles || []
      for (var j = 0; j < profiles.length; j++)
        if (profiles[j] && isHidden(installs[i].install, profiles[j].directory)) n++
    }
    return n
  }
  function isCurrent(own, install, directory) {
    return own !== null && own.install === install && String(own.profile || "") === directory
  }
  // Storing (Amendment 2): the helper runs `browser set` or `unset`, and
  // keeps the edited choice's own app window setting.
  function choose(server, install, directory) {
    act(["browser-choose"].concat(selector(server), directory ? [install, directory] : [install]))
    pickerServer = ""
  }
  function rowTooltip(server) {
    var c = resolvedChoice(server)
    var t = "Opens in " + choiceText(c)
    if (c.app === true) t += ", in an app window"
    if (c.source === "default") t += " (the default)"
    return t + ". Click to change."
  }
  function defaultTooltip() {
    var c = defaultChoice()
    return "Default browser: " + choiceText(c) + (c && c.app === true ? ", in an app window" : "")
      + ". For release notes and servers without a choice of their own. Click to change."
  }

  // ---- Avatars. A circle in the profile's color (grey without one) with
  // the first letter of its local name, or of its account; black or white,
  // whichever contrasts more (WCAG relative luminance). Its picture instead
  // when the CLI gave one and it passes the load check.
  readonly property color neutral: "#8a8a8a"
  function avatarLetter(p) {
    var name = p ? String(p.localName || "") || String(p.account || "") : ""
    if (name === "") return "?"
    return String.fromCodePoint(name.codePointAt(0)).toUpperCase()
  }
  function luminance(c) {
    function lin(v) { return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
  }
  function letterColor(c) {
    var l = luminance(c)
    return (1.05 / (l + 0.05)) >= ((l + 0.05) / 0.05) ? "#ffffff" : "#000000"
  }
  function fileUrl(path) {
    return "file://" + String(path).split("/").map(encodeURIComponent).join("/")
  }

  // The load check runs just before pictures load: the helper lstats each
  // path again (exact file name, a regular file, at most 1 MiB). An avatar
  // asks for a check when it is created or its picture changes, and loads
  // only once a check that started after that has answered; opening the
  // panel asks again for every avatar. Closing it drops the pictures.
  property var avatarOk: ({})
  property int avatarDone: 0
  property int avatarFloor: 0
  property int _avatarWant: 0
  property int _avatarRunning: 0
  function wantAvatars() {
    if (!opened) return 0
    var queued = _avatarWant > avatarDone && _avatarWant !== _avatarRunning
    if (!queued) _avatarWant = _avatarWant + 1
    avatarTimer.restart()
    return _avatarWant
  }
  Timer {
    id: avatarTimer
    interval: 30
    onTriggered: {
      if (avatarProc.running || root._avatarWant <= root.avatarDone) return
      root._avatarRunning = root._avatarWant
      avatarProc.running = true
    }
  }
  Process {
    id: avatarProc
    running: false
    command: [root.menuHelper, "avatar-check"]
    stdout: StdioCollector { id: avatarOut; waitForEnd: true }
    onExited: function (exitCode) {
      var doc = null
      if (exitCode === 0) { try { doc = JSON.parse(String(avatarOut.text || "")) } catch (e) {} }
      root.avatarOk = root.opened && doc && typeof doc === "object" && !Array.isArray(doc) ? doc : ({})
      root.avatarDone = root._avatarRunning
      root._avatarRunning = 0
      if (root._avatarWant > root.avatarDone) avatarTimer.restart()
    }
  }

  function shortHost(url) { return hostWidget ? hostWidget.shortHost(url) : String(url) }

  // "Code expires in 9m" for a device sign-in's code.
  function codeLeft(expiresAt) {
    var ms = Date.parse(expiresAt) - nowMs
    if (!isFinite(ms)) return ""
    if (ms <= 0) return "Code expired"
    var m = Math.floor(ms / 60000)
    return m >= 1 ? "Code expires in " + m + "m" : "Code expires in under a minute"
  }

  function remaining(s) {
    if (s.expired === true) return "EXPIRED"
    if (!s.expiresAt) return "no expiry recorded"
    var ms = Date.parse(s.expiresAt) - nowMs
    if (!isFinite(ms)) return "no expiry recorded"
    if (ms <= 0) return "EXPIRED"
    var h = Math.floor(ms / 3600000)
    var m = Math.floor((ms % 3600000) / 60000)
    return (h > 0 ? h + "h " + m + "m" : m + "m") + " left"
  }

  function act(args) {
    Quickshell.execDetached([root.menuHelper].concat(args))
  }

  // ---- Renewing a session from your phone (Varlatch ADR-0074). Each row's
  // remoteRenewal comes from the status poll (filled in by the widget when
  // the CLI left it out); renewal.json adds what runs now and the last
  // answer's words. The helper does every step through the CLI.
  readonly property bool rrCapable: hostWidget ? hostWidget.remoteRenewalCapable : false
  readonly property bool rrCancel: rrCapable && !!hostWidget && hostWidget.cliRenewalCancel
  readonly property double statusStartedMs: hostWidget ? hostWidget.statusStartedMs : 0
  function renewalRecord(server) { return hostWidget ? hostWidget.renewalOf(server) : ({}) }
  function seenPendingOf(server) { return hostWidget ? hostWidget.seenPendingOf(server) : null }
  // A journal's lastOutcome in plain words: the same words the helper
  // gives an answer it saw (bin/varlatch-menu renewal_words).
  function outcomeWords(o) {
    var words = {
      approved: "Renewed from another device",
      pending: "Still waiting for approval; the request stays open",
      denied: "Denied on the other device",
      expired: "The request expired before anyone answered",
      cancelled: "Request cancelled",
      refused: "Refused",
      capped: "Refused",
      lapsed: "The approved session expired unused; sign in again",
      "chain-ended": "Remote renewal ended; sign in again",
      "sign-in-again": "Cannot renew remotely any more; sign in again",
      replaced: "Approved after you signed in again; ending it",
      unreachable: "Server unreachable; the request is kept"
    }
    return words[o] || (o ? String(o) : "")
  }
  // "14:05" today, else "Dec 7 14:05"; empty for no time.
  function clockText(iso) {
    var t = Date.parse(iso || "")
    if (!isFinite(t)) return ""
    var d = new Date(t)
    var hm = Qt.formatTime(d, "HH:mm")
    return d.toDateString() === new Date(nowMs).toDateString() ? hm : Qt.formatDate(d, "MMM d") + " " + hm
  }
  // Effective pending request for a row: fills in a null URL on 69 from the
  // pending request remembered during --wait (seenPending or waitEnded), and
  // keeps Waiting with its link on a stale snapshot started before a 69/75
  // run finished; clears once a fresh status read reports pending == null
  // (for example a denial recorded elsewhere).
  function effectivePending(m, rec, seenPending, statusStartedMs) {
    var rr = m.remoteRenewal
    var credId = m.credentialId || null
    var w = rec && rec.waitEnded && (rec.waitEnded.credentialId || null) === credId ? rec.waitEnded : null
    var wFin = w && typeof w.finishedAtMs === "number" && w.finishedAtMs > 0 ? w.finishedAtMs : 0
    var mem = seenPending && (seenPending.credentialId || null) === credId ? seenPending : null
    var fallbackUrl = (w && typeof w.url === "string" && w.url !== "" ? w.url : "")
      || (mem && typeof mem.url === "string" && mem.url !== "" ? mem.url : "")
    var fallbackExp = (w && typeof w.expiresAt === "string" && w.expiresAt !== "" ? w.expiresAt : "")
      || (mem && typeof mem.expiresAt === "string" && mem.expiresAt !== "" ? mem.expiresAt : "")
    if (rr.pending !== null) {
      if (typeof rr.pending.url === "string" && rr.pending.url !== "") return rr.pending
      if (fallbackUrl !== "") {
        return {
          requestedAt: rr.pending.requestedAt || "",
          expiresAt: rr.pending.expiresAt || fallbackExp,
          url: fallbackUrl
        }
      }
      return rr.pending
    }
    if (w && fallbackUrl !== "" && wFin > 0 && statusStartedMs > 0 && statusStartedMs <= wFin) {
      return { requestedAt: "", expiresAt: fallbackExp, url: fallbackUrl }
    }
    return null
  }
  // The row's last answer: while a request is pending without an active
  // --wait run, a recent 69/75 explanation shows under the waiting row;
  // otherwise a newer run result wins over an older snapshot's lastOutcome,
  // then the journal's lastOutcome, else a recent answer the journal does
  // not keep. A 69/75 explanation tied to a pending request is pruned only
  // once a status read started after that run finished sees pending cleared.
  // Nothing while a --wait run or a confirmation is active.
  function renewalLine(m, rec, busy, statusStartedMs) {
    if (busy) return ""
    var rr = m.remoteRenewal
    var credId = m.credentialId || null
    var r = rec.result && rec.result.credentialId === credId ? rec.result : null
    var mine = r && (r.kind === "renew" || r.kind === "cancel")
    var w = rec.waitEnded && (rec.waitEnded.credentialId || null) === credId ? rec.waitEnded : null
    var explain = w || (mine && (r.code === 69 || r.code === 75 || r.outcome === "unreachable" || r.outcome === "pending") ? r : null)
    var explainAt = explain && typeof explain.at === "number" ? explain.at
      : (explain && typeof explain.finishedAtMs === "number" ? explain.finishedAtMs / 1000 : 0)
    var explainRecent = !!(explain && (explainAt === 0 || nowMs / 1000 - explainAt < 3600))
    var explainFinMs = explain && typeof explain.finishedAtMs === "number" && explain.finishedAtMs > 0
      ? explain.finishedAtMs : (explainAt > 0 ? explainAt * 1000 : 0)
    var recent = mine && nowMs / 1000 - r.at < 3600
    var finishedMs = recent ? (typeof r.finishedAtMs === "number" && r.finishedAtMs > 0
      ? r.finishedAtMs : (typeof r.at === "number" ? r.at * 1000 : 0)) : 0
    if (rr.pending !== null) {
      var pendUrl = typeof rr.pending.url === "string" ? rr.pending.url : ""
      var pendMatch = pendUrl.match(/\/me\/renewals\/([^/?#]+)/)
      var pendReq = pendMatch && pendMatch[1] ? pendMatch[1] : ""
      var expReq = explain && typeof explain.req === "string" ? explain.req : ""
      if (explainRecent && (pendReq === "" || expReq === "" || expReq === pendReq)) {
        return String(explain.text || "") || outcomeWords(explain.outcome)
      }
      return ""
    }
    // A newer 69/75 or run result wins over a status snapshot started before it finished.
    if (explainRecent && explainFinMs > 0 && statusStartedMs > 0 && statusStartedMs <= explainFinMs) {
      return String(explain.text || "") || outcomeWords(explain.outcome)
    }
    if (recent && r.outcome !== "approved" && r.outcome !== "none"
        && finishedMs > 0 && statusStartedMs > 0 && statusStartedMs <= finishedMs) {
      return String(r.text || "") || outcomeWords(r.outcome)
    }
    if (rr.lastOutcome !== null) {
      if (mine && r.outcome === rr.lastOutcome && r.text) return String(r.text)
      if (rr.lastOutcome === "refused" && rr.disabled) return "Turned off for this session. Sign in again to turn it on."
      return outcomeWords(rr.lastOutcome)
    }
    if (recent && r.outcome !== "approved" && r.outcome !== "none") {
      var pendingExplain = r.code === 75 || r.outcome === "pending"
        || ((r.code === 69 || r.outcome === "unreachable") && r.hadPending === true)
      if (pendingExplain && statusStartedMs > finishedMs) return ""
      return String(r.text || "") || outcomeWords(r.outcome)
    }
    return ""
  }
  // A recent failed on/off (tied to this credential), or the disabled note.
  function switchLine(m, rec) {
    if (m.remoteRenewal && m.remoteRenewal.disabled === true)
      return "Turned off for this session. Sign in again to turn it on."
    var r = rec.result
    if (!r || (r.kind !== "enable" && r.kind !== "disable") || r.credentialId !== (m.credentialId || null)) return ""
    if (r.code === 0 || nowMs / 1000 - r.at >= 3600) return ""
    return String(r.text || "")
  }
  function canAskRemote(m, waiting, confirming) {
    var rr = m && m.remoteRenewal
    return !!(rr && rr.enrolled && !rr.disabled && !waiting && !confirming && !rr.chainEndPending
      && rr.canAsk !== false && (rr.lastOutcome !== null || m.expired === true || m.state === "warning"))
  }
  function switchRowVisible(m) {
    return !!(m && (m.expired !== true || (m.remoteRenewal && m.remoteRenewal.disabled === true)))
  }
  function switchEnabled(m) {
    return !(m && m.remoteRenewal && m.remoteRenewal.disabled === true)
  }
  function switchOn(m, confirming) {
    var rr = m && m.remoteRenewal
    return !!(rr && !rr.disabled && (confirming || rr.enrolled))
  }

  // Browser sign-in closes the panel. The panel is a full-screen overlay
  // that holds keyboard focus, and left open it sits over the browser
  // window for the whole passkey sign-in, which is when the bar and the
  // Omarchy menu have been seen to stop responding. Reopening the panel shows the sign-in
  // under way. Device sign-in keeps the panel open: it shows the code and
  // the QR code, and no browser opens here.
  function startBrowserLogin(server) {
    act(["login", server])
    root.close()
  }

  readonly property var loggedOut: cliUsable && hostWidget ? hostWidget.loggedOut : []
  readonly property bool hasRows: servers.length > 0 || loggedOut.length > 0

  readonly property bool cliMissing: hostWidget ? hostWidget.cliMissing : false
  readonly property bool cliUsable: sessionState !== "unavailable" && sessionState !== "unsupported"
  readonly property string knownServer: hostWidget ? hostWidget.knownServer : ""

  // ---- Server address form: the first sign-in (no server known yet) or
  // another server. Submitting starts the usual browser sign-in.
  property bool connecting: false
  property string connectError: ""
  // The server whose row shows its other actions ("⋯"), if any.
  property string expandedServer: ""
  readonly property bool connectShown: cliUsable && pendingLogin === null
    && (connecting || (servers.length === 0 && knownServer === ""))
  // Something to go back to, so the form gets a cancel.
  readonly property bool connectCancellable: servers.length > 0 || knownServer !== ""

  function startConnect() {
    connecting = true
    connectError = ""
    if (!opened) open()
    Qt.callLater(function () { if (connectField) connectField.forceActiveFocus() })
  }

  // For the widget's debugState.
  readonly property bool connectFocused: connectField.activeFocus

  function stopConnect() {
    connecting = false
    connectError = ""
    connectField.text = ""
    Qt.callLater(function () { if (keyCatcher) keyCatcher.forceActiveFocus() })
  }

  // "https://varlatch.example.com" from what was typed; empty when it
  // cannot be a server address.
  function normalizedServer(text) {
    var s = String(text || "").replace(/\s+/g, "").replace(/\/+$/, "")
    if (s === "") return ""
    if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(s)) s = "https://" + s
    return /^https?:\/\/[^\/?#]+(\/[^?#]*)?$/i.test(s) ? s : ""
  }

  function submitConnect() {
    var url = normalizedServer(connectField.text)
    if (!url) {
      connectError = "Give the server's address, such as varlatch.example.com"
      return
    }
    stopConnect()
    startBrowserLogin(url)
  }

  component Chip: Rectangle {
    property string label: ""
    property bool danger: false
    signal clicked()
    radius: Style.space(6)
    // Disabled (enabled: false): dimmed, and its MouseArea takes no click.
    opacity: enabled ? 1 : 0.45
    color: chipMouse.containsMouse ? Qt.alpha(danger ? root.urgent : root.fg, 0.18) : Qt.alpha(root.fg, 0.08)
    implicitWidth: chipText.implicitWidth + Style.space(16)
    implicitHeight: chipText.implicitHeight + Style.space(10)
    Text {
      id: chipText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: parent.label
      color: parent.danger ? root.urgent : root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.clicked()
    }
  }

  // A choice's avatar: {install, profile, app} as the CLI gives it, or
  // install "system". A profile: its picture, else its letter on its color.
  // System default: a plain browser glyph. An installation without a
  // profile: the glyph with the installation ID's first letter. `showApp`
  // adds the app window mark in the corner (the rows, never the picker).
  component Avatar: Item {
    id: av
    property var choice: null
    property bool showApp: false
    property real size: Style.space(22)
    width: size
    height: size

    readonly property string kind: !choice || typeof choice.install !== "string" || choice.install === "system" ? "system"
      : (choice.profile ? "profile" : "install")
    readonly property var prof: kind === "profile" ? root.findProfile(choice.install, choice.profile) : null
    readonly property string pic: prof && typeof prof.avatar === "string" ? prof.avatar : ""
    readonly property color circle: kind !== "profile" ? Qt.alpha(root.fg, 0.14)
      : (prof && /^#[0-9a-f]{6}$/.test(String(prof.color || "")) ? prof.color : root.neutral)
    // The load check this avatar waits for (see wantAvatars).
    property int bornGen: 0
    onPicChanged: if (pic !== "") bornGen = root.wantAvatars()
    Component.onCompleted: if (pic !== "") bornGen = root.wantAvatars()
    readonly property bool picAllowed: root.opened && pic !== "" && root.avatarDone >= bornGen
      && root.avatarDone >= root.avatarFloor && root.avatarOk[pic] === true

    Rectangle {
      anchors.fill: parent
      radius: width / 2
      color: av.circle
      visible: !picture.shown
    }
    Text {
      anchors.centerIn: parent
      visible: av.kind === "profile" && !picture.shown
      textFormat: Text.PlainText
      text: root.avatarLetter(av.prof)
      color: root.letterColor(av.circle)
      font.family: root.fontFamily
      font.pixelSize: Math.round(av.size * 0.5)
      font.bold: true
    }
    Text {
      anchors.centerIn: parent
      visible: av.kind !== "profile"
      textFormat: Text.PlainText
      text: ""
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Math.round(av.size * 0.6)
    }
    // An installation without a profile: its ID's first letter.
    Rectangle {
      visible: av.kind === "install"
      width: Math.round(av.size * 0.5)
      height: width
      radius: width / 2
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.leftMargin: -Math.round(av.size * 0.08)
      anchors.bottomMargin: -Math.round(av.size * 0.08)
      color: root.fg
      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: av.kind === "install" ? String(av.choice.install).charAt(0).toUpperCase() : ""
        color: root.letterColor(root.fg)
        font.family: root.fontFamily
        font.pixelSize: Math.round(parent.width * 0.7)
        font.bold: true
      }
    }
    // The picture, decoded in memory only. A Canvas, not an Image: an Image
    // that fails to open or decode a file logs its path, and the path is
    // identifying data. A Canvas fails silently, and then the letter shows.
    Canvas {
      id: picture
      anchors.fill: parent
      readonly property string want: av.picAllowed ? root.fileUrl(av.pic) : ""
      property string held: ""
      property bool ok: false
      readonly property bool shown: ok && held !== ""
      visible: shown
      function swap() {
        if (held === want) return
        if (held !== "") unloadImage(held)
        ok = false
        held = want
        if (held !== "") {
          loadImage(held)
          settle()
        }
        requestPaint()
      }
      function settle() {
        if (held === "") return
        if (isImageError(held)) ok = false
        else if (isImageLoaded(held)) ok = true
        requestPaint()
      }
      onWantChanged: swap()
      Component.onCompleted: swap()
      Component.onDestruction: if (held !== "") unloadImage(held)
      onImageLoaded: settle()
      onVisibleChanged: if (visible) requestPaint()
      onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        if (!ok || held === "") return
        ctx.save()
        ctx.beginPath()
        ctx.arc(width / 2, height / 2, Math.min(width, height) / 2, 0, 2 * Math.PI)
        ctx.closePath()
        ctx.clip()
        ctx.drawImage(held, 0, 0, width, height)
        ctx.restore()
      }
    }
    // App window: a small window mark in the corner.
    Rectangle {
      visible: av.showApp
      width: Math.round(av.size * 0.48)
      height: Math.round(width * 0.8)
      radius: Math.max(1, Math.round(width * 0.15))
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.rightMargin: -Math.round(av.size * 0.1)
      anchors.bottomMargin: -Math.round(av.size * 0.06)
      color: root.fg
      border.width: 1
      border.color: Qt.alpha(root.letterColor(root.fg), 0.6)
      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 2
        height: Math.max(1, Math.round(parent.height * 0.22))
        color: root.letterColor(root.fg)
      }
    }
  }

  // One picker row: an avatar, the text as plain text, a check on the
  // current choice, and on hover an action (hide / unhide).
  component PickerRow: Rectangle {
    id: prow
    property var choice: null
    property string title: ""
    property string detail: ""
    property bool current: false
    property bool dimmed: false
    property string actionLabel: ""
    signal picked()
    signal actionClicked()
    width: parent ? parent.width : 0
    height: Math.max(prowAvatar.height, prowTexts.implicitHeight) + Style.space(8)
    radius: Style.space(4)
    color: prowHover.hovered ? Qt.alpha(root.fg, 0.10) : "transparent"
    HoverHandler { id: prowHover }
    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: prow.picked()
    }
    Avatar {
      id: prowAvatar
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      visible: prow.choice !== null
      size: prow.choice !== null ? Style.space(22) : 0
      choice: prow.choice
    }
    Column {
      id: prowTexts
      anchors.left: prowAvatar.right
      anchors.leftMargin: prow.choice !== null ? Style.space(8) : 0
      anchors.right: prowSide.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      Text {
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: prow.title
        color: prow.current ? root.fg : prow.dimmed ? root.dim : Qt.lighter(root.dim, 1.25)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        visible: prow.detail !== ""
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: prow.detail
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Math.round(Style.font.caption * 0.9)
      }
    }
    Row {
      id: prowSide
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)
      Chip {
        visible: prow.actionLabel !== "" && (prowHover.hovered || prow.dimmed)
        label: prow.actionLabel
        onClicked: prow.actionClicked()
      }
      Text {
        visible: prow.current
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "✓"
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  // The picker for a server (or "default"): "Inherit default" (a server
  // only), "System default", the choices in use, then "All profiles…" with
  // a filter and Hide / Show hidden; the app window switch at the bottom
  // when the edited choice has an installation. Amendment 2's order.
  component BrowserPicker: Column {
    id: picker
    property string server: ""
    readonly property bool isDefault: server === "default"
    readonly property var own: isDefault ? root.defaultChoice() : root.ownChoice(server)
    width: parent ? parent.width : 0
    spacing: Style.space(2)

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: picker.isDefault
        ? "Release notes, and servers without a choice of their own, open in:"
        : "This server's links open in:"
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      bottomPadding: Style.space(4)
    }

    PickerRow {
      visible: !picker.isDefault
      choice: root.resolvedChoice("default")
      title: "Inherit default"
      detail: root.choiceText(root.defaultChoice())
      current: picker.own === null
      onPicked: {
        root.act(["browser-choose"].concat(root.selector(picker.server), ["inherit"]))
        root.pickerServer = ""
      }
    }
    PickerRow {
      choice: ({ install: "system" })
      title: "System default"
      detail: "The system's default browser"
      current: picker.isDefault ? picker.own === null : (picker.own !== null && picker.own.install === "system")
      onPicked: {
        root.act(["browser-choose"].concat(root.selector(picker.server), ["system"]))
        root.pickerServer = ""
      }
    }
    Repeater {
      model: root.inUseChoices()
      delegate: PickerRow {
        required property var modelData
        choice: ({ install: modelData.install, profile: modelData.directory })
        title: root.rowTitle(modelData.install, modelData.directory)
        detail: root.rowDetail(modelData.install, modelData.directory)
        current: root.isCurrent(picker.own, modelData.install, modelData.directory)
        onPicked: root.choose(picker.server, modelData.install, modelData.directory)
      }
    }
    PickerRow {
      visible: root.installs.length > 0
      title: (root.pickerAll ? "▾  " : "▸  ") + "All profiles…"
      onPicked: {
        root.pickerAll = !root.pickerAll
        if (root.pickerAll) Qt.callLater(function () { filterField.forceActiveFocus() })
      }
    }

    Column {
      visible: root.pickerAll
      width: parent.width
      spacing: Style.space(4)

      TextField {
        id: filterField
        width: parent.width
        placeholderText: "Filter by browser, name, account or directory"
        foreground: root.fg
        font.family: root.fontFamily
        inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
        onTextChanged: root.pickerFilter = text
        onActiveFocusChanged: root.filterFocused = activeFocus
        Keys.onPressed: function (event) {
          if (event.key === Qt.Key_Escape) {
            if (text !== "") text = ""
            else root.pickerServer = ""
            event.accepted = true
          }
        }
      }

      ListView {
        id: allList
        width: parent.width
        height: Math.min(contentHeight, Style.space(240))
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.fullRows(root.pickerFilter, root.pickerShowHidden)
        delegate: PickerRow {
          required property var modelData
          width: allList.width
          choice: ({ install: modelData.install, profile: modelData.directory })
          title: root.rowTitle(modelData.install, modelData.directory)
          detail: root.rowDetail(modelData.install, modelData.directory)
          current: root.isCurrent(picker.own, modelData.install, modelData.directory)
          dimmed: modelData.hidden
          actionLabel: modelData.directory === "" ? "" : modelData.hidden ? "unhide" : "hide"
          onPicked: root.choose(picker.server, modelData.install, modelData.directory)
          onActionClicked: root.act([modelData.hidden ? "browser-unhide" : "browser-hide", modelData.install, modelData.directory])
        }
      }

      Text {
        visible: allList.count === 0
        width: parent.width
        textFormat: Text.PlainText
        text: "No profile matches."
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      Item {
        readonly property int hidden: root.hiddenCount()
        visible: hidden > 0
        width: parent.width
        height: Math.max(showHiddenText.implicitHeight, showHiddenSwitch.height)
        Text {
          id: showHiddenText
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "Show hidden (" + parent.hidden + ")"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        ToggleSwitch {
          id: showHiddenSwitch
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          trackHeight: Style.space(16)
          checked: root.pickerShowHidden
          foreground: root.fg
          onToggled: root.pickerShowHidden = !root.pickerShowHidden
        }
      }
    }

    // The app window switch: the edited choice has an installation. It
    // stores at once: the same installation and profile, with or without
    // --app.
    Item {
      visible: picker.own !== null && picker.own.install !== "system"
      width: parent.width
      height: Math.max(appText.implicitHeight, appSwitch.height) + Style.space(8)
      Text {
        id: appText
        anchors.left: parent.left
        anchors.leftMargin: Style.space(6)
        anchors.right: appSwitch.left
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: "Open in an app window"
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
      ToggleSwitch {
        id: appSwitch
        anchors.right: parent.right
        anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        trackHeight: Style.space(16)
        checked: picker.own !== null && picker.own.app === true
        foreground: root.fg
        onToggled: root.act(["browser-app"].concat(root.selector(picker.server), [checked ? "off" : "on"]))
      }
    }

    Flow {
      width: parent.width
      layoutDirection: Qt.RightToLeft
      spacing: Style.space(6)
      Chip {
        label: "done"
        onClicked: root.pickerServer = ""
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    // With the address form showing (no server known yet, or "add
    // server"), typing goes straight into it.
    focusTarget: root.connectShown ? connectField : keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(Math.min(mainColumn.implicitHeight + Style.space(24), Style.space(560)))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Keys go to the address field, or the picker's filter, while it has focus.
      blocked: connectField.activeFocus || root.filterFocused
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }

      // The panel has a maximum height; past it (an open profile list, many
      // servers) the content scrolls instead of spilling out of the frame.
      Flickable {
        id: mainFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: mainColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

      Column {
        id: mainColumn
        width: parent.width
        spacing: Style.space(10)

        // ---- Header: brand mark + title, verify on the right.
        Item {
          width: parent.width
          height: Style.space(30)

          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(8)

            Item {
              width: Style.space(18)
              height: Style.space(18)
              anchors.verticalCenter: parent.verticalCenter
              Image {
                id: headerMark
                anchors.fill: parent
                source: Qt.resolvedUrl("assets/varlatch-mark-symbolic.png")
                sourceSize: Qt.size(64, 64)
                fillMode: Image.PreserveAspectFit
                smooth: true
                visible: false
              }
              MultiEffect {
                anchors.fill: headerMark
                source: headerMark
                colorization: 1.0
                colorizationColor: root.fg
              }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "VARLATCH"
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.letterSpacing: 2
              color: root.dim
            }
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            // The default choice: release notes, and the servers without a
            // choice of their own. Its corner mark shows its own app window
            // setting, which those servers inherit.
            Item {
              visible: root.browserCapable && root.pendingLogin === null && !root.connectShown
              width: Style.space(22)
              height: width
              anchors.verticalCenter: parent.verticalCenter
              Avatar {
                anchors.fill: parent
                size: parent.width
                choice: root.resolvedChoice("default")
                showApp: root.defaultChoice() !== null && root.defaultChoice().app === true
              }
              MouseArea {
                id: defaultAvatarMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.togglePicker("default")
              }
              PanelToolTip {
                visible: defaultAvatarMouse.containsMouse
                text: root.defaultTooltip()
                fontFamily: root.fontFamily
              }
            }
            Chip {
              label: root.hostWidget && root.hostWidget.verifying ? "verifying…" : "verify"
              visible: root.servers.length > 0
              onClicked: { if (root.hostWidget && !root.hostWidget.verifying) root.hostWidget.verify() }
            }
            // With several servers, each row opens its own dashboard.
            Chip {
              label: "dashboard"
              visible: root.servers.length === 1
              onClicked: { root.act(["web", root.servers[0].server]); root.close() }
            }
          }
        }

        PanelSeparator { width: parent.width }

        Loader {
          active: root.browserCapable && root.pickerServer === "default" && root.pendingLogin === null && !root.connectShown
          visible: active
          width: parent.width
          sourceComponent: Component { BrowserPicker { server: "default" } }
        }

        Text {
          visible: root.hostWidget ? root.hostWidget.verifyError !== "" : false
          width: parent.width
          wrapMode: Text.WordWrap
          text: root.hostWidget ? root.hostWidget.verifyError : ""
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        // ---- Sign-in in flight. In the browser: the passkey prompt is
        // there, and the link is here in case it opened in the wrong browser
        // (or not at all). From another device: the address, the code to
        // type there, and a QR code of the address for a phone's camera.
        Column {
          id: pendingBlock
          readonly property var p: root.pendingLogin
          readonly property bool device: !!p && p.mode === "device"
          visible: p !== null
          width: parent.width
          spacing: Style.space(6)

          Text {
            width: parent.width
            elide: Text.ElideRight
            text: pendingBlock.p ? "Signing in to " + root.shortHost(pendingBlock.p.server) : ""
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: pendingBlock.device
              ? "From another device: open this address, sign in with your passkey, and enter the code."
              : "Finish in your browser."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Row {
            visible: pendingBlock.device
            width: parent.width
            spacing: Style.space(12)

            // White quiet zone around the code, whatever the theme.
            Rectangle {
              id: qrFrame
              visible: pendingBlock.device && !!pendingBlock.p.qr
              width: Style.space(112)
              height: width
              color: "white"
              radius: Style.space(4)
              Image {
                anchors.fill: parent
                anchors.margins: Style.space(4)
                source: qrFrame.visible ? "file://" + pendingBlock.p.qr : ""
                fillMode: Image.PreserveAspectFit
                smooth: false
                cache: false
              }
            }

            Column {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - (qrFrame.visible ? qrFrame.width + parent.spacing : 0)
              spacing: Style.space(4)

              Text {
                width: parent.width
                elide: Text.ElideRight
                text: pendingBlock.device ? String(pendingBlock.p.url).replace(/^https:\/\//, "") : ""
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                text: pendingBlock.device ? pendingBlock.p.code : ""
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Math.round(Style.font.body * 1.6)
                font.bold: true
                font.letterSpacing: 2
              }
              Text {
                text: pendingBlock.device ? root.codeLeft(pendingBlock.p.expiresAt) : ""
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          // Right-aligned and wrapping, so children are listed right to
          // left: cancel ends up last on the line.
          Flow {
            id: pendingChips
            width: parent.width
            layoutDirection: Qt.RightToLeft
            spacing: Style.space(6)
            Chip {
              label: "cancel"
              danger: true
              onClicked: root.act(["login-cancel"])
            }
            // The browser here has no passkey, or the wrong one: approve
            // from a phone or another computer instead.
            Chip {
              label: "other device"
              visible: !pendingBlock.device && !!root.hostWidget && root.hostWidget.deviceSignIn
              onClicked: root.act(["login-device", pendingBlock.p.server])
            }
            // The chosen profile lacks the passkey: this once, the
            // system's default browser (`browser open --system`).
            Chip {
              label: "open in default browser"
              visible: !pendingBlock.device && root.browserCapable && !!pendingBlock.p && !!pendingBlock.p.url
              onClicked: { root.act(["login-open", "--system"]); root.close() }
            }
            // In the browser chosen for the server. The helper hands the
            // link to the CLI on its standard input, never as an argument.
            Chip {
              label: "open link"
              visible: !!pendingBlock.p && !!pendingBlock.p.url
              onClicked: { root.act(["login-open"]); root.close() }
            }
            Chip {
              label: "copy code"
              visible: pendingBlock.device
              onClicked: Quickshell.execDetached(["wl-copy", pendingBlock.p.code])
            }
          }
        }

        // ---- Sessions. The host name opens that server's dashboard; the
        // avatar shows where its links open and opens the picker; "⋯" shows
        // the row's rarer actions: dashboard, copy address, signing in again
        // from another device, and log out.
        Repeater {
          model: root.servers
          delegate: Column {
            id: sessionRow
            required property var modelData
            width: mainColumn.width
            spacing: Style.space(4)

            // Red: expired, or a verify that did not pass. Amber: expiring.
            readonly property bool bad: modelData.expired === true
              || (modelData.probe !== undefined && modelData.probe !== null && modelData.probe.state !== "valid")
            readonly property bool expiring: !bad && modelData.state === "warning"
            readonly property bool expanded: root.expandedServer === modelData.server

            Item {
              width: parent.width
              height: Style.space(44)

              Rectangle {
                width: Style.space(8)
                height: width
                radius: width / 2
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                color: sessionRow.modelData.expired === true ? root.urgent
                  : sessionRow.modelData.state === "warning" ? root.amber
                  : "#7bc96f"
              }

              Column {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(18)
                anchors.right: rowAvatar.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                Text {
                  width: parent.width
                  elide: Text.ElideRight
                  text: root.shortHost(sessionRow.modelData.server)
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.underline: hostMouse.containsMouse
                  MouseArea {
                    id: hostMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { root.act(["web", sessionRow.modelData.server]); root.close() }
                  }
                }
                Text {
                  width: parent.width
                  elide: Text.ElideRight
                  text: {
                    var m = sessionRow.modelData
                    var base = m.expired === true
                      ? "Session expired, log in again"
                      : "Logged in, " + root.remaining(m)
                    var p = m.probe
                    if (p) base += p.state === "valid" ? " · ✓ verified"
                      : p.state === "invalid" ? " · ✕ " + (p.detail || "invalid")
                      : " · server unreachable"
                    return base
                  }
                  color: sessionRow.bad ? root.urgent
                    : sessionRow.expiring ? root.amber
                    : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              // Where this server's links open: its own choice, else the
              // default, else the system's. Clicking opens the picker.
              Item {
                id: rowAvatar
                visible: root.browserCapable
                width: visible ? Style.space(24) : 0
                height: Style.space(24)
                anchors.right: rowChips.left
                anchors.rightMargin: visible ? Style.space(8) : 0
                anchors.verticalCenter: parent.verticalCenter
                Avatar {
                  anchors.fill: parent
                  size: parent.width
                  choice: root.resolvedChoice(sessionRow.modelData.server)
                  showApp: choice.app === true
                }
                MouseArea {
                  id: rowAvatarMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.togglePicker(sessionRow.modelData.server)
                }
                PanelToolTip {
                  visible: rowAvatarMouse.containsMouse
                  text: root.rowTooltip(sessionRow.modelData.server)
                  fontFamily: root.fontFamily
                }
              }

              Row {
                id: rowChips
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)
                // Renew = log in again to the same server; the CLI revokes the
                // old credential only once the new one is saved, so a cancelled
                // sign-in loses nothing.
                Chip {
                  label: sessionRow.modelData.expired === true ? "log in" : "renew"
                  visible: root.pendingLogin === null
                  onClicked: root.startBrowserLogin(sessionRow.modelData.server)
                }
                Chip {
                  label: "⋯"
                  onClicked: root.expandedServer = sessionRow.expanded ? "" : sessionRow.modelData.server
                }
              }
            }

            // ---- Renewing from another device (ADR-0074): a waiting
            // request (click: its page, in the server's browser profile;
            // cancel), an enrollment to confirm, a pending sign-out, the
            // last answer, and ask on phone.
            Column {
              id: rrBlock
              readonly property var m: sessionRow.modelData
              readonly property var rr: m.remoteRenewal || ({ enrolled: false, disabled: false, pending: null, lastOutcome: null, retryAfter: null, chainEndPending: false, canAsk: null })
              readonly property var rec: root.renewalRecord(m.server)
              readonly property var run: rec.run || null
              readonly property var effPending: root.effectivePending(m, rec, root.seenPendingOf(m.server), root.statusStartedMs)
              readonly property bool confirming: !rr.disabled && !!run && run.kind === "enable"
              readonly property bool waiting: !confirming && (effPending !== null || (!!run && run.kind === "renew"))
              readonly property bool running: !!run && run.kind === "renew"
              readonly property string line: root.renewalLine(m, rec, running || confirming, root.statusStartedMs)
              readonly property string retryAfter: rr.retryAfter || ""
              readonly property bool later: isFinite(Date.parse(retryAfter)) && Date.parse(retryAfter) > root.nowMs
              readonly property bool canAsk: root.canAskRemote(m, waiting, confirming)
              visible: root.rrCapable && (waiting || confirming || rr.chainEndPending || line !== "" || canAsk)
              width: parent.width
              leftPadding: Style.space(18)
              spacing: Style.space(4)

              Text {
                visible: rrBlock.waiting || rrBlock.confirming
                width: parent.width - parent.leftPadding
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: rrBlock.confirming ? "Confirm remote renewal on your phone, with a passkey"
                  : "Waiting for approval on another device"
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.underline: rrPageMouse.containsMouse
                MouseArea {
                  id: rrPageMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: { root.act(["renewal-open", rrBlock.m.server]); root.close() }
                }
              }
              Text {
                readonly property string until: rrBlock.confirming ? (rrBlock.run.expiresAt || "")
                  : (rrBlock.effPending ? rrBlock.effPending.expiresAt || "" : "")
                visible: (rrBlock.waiting || rrBlock.confirming) && root.clockText(until) !== ""
                width: parent.width - parent.leftPadding
                textFormat: Text.PlainText
                text: (rrBlock.waiting && !rrBlock.running ? "Not waiting here any more · " : "")
                  + "expires " + root.clockText(until)
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                visible: rrBlock.rr.chainEndPending
                width: parent.width - parent.leftPadding
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: "Finishing sign-out when the server is reachable"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              Text {
                visible: rrBlock.line !== ""
                width: parent.width - parent.leftPadding
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: rrBlock.line
                color: root.amber
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              // Right to left: cancel ends up last on the line.
              Flow {
                width: parent.width - parent.leftPadding
                layoutDirection: Qt.RightToLeft
                spacing: Style.space(6)
                Chip {
                  label: "cancel"
                  danger: true
                  visible: rrBlock.waiting && root.rrCancel
                  onClicked: root.act(["renew-cancel", rrBlock.m.server])
                }
                Chip {
                  label: "stop"
                  visible: rrBlock.confirming
                  onClicked: root.act(["renewal-stop", rrBlock.m.server])
                }
                // The request waits, but nothing here waits for it (the
                // wait ran out): wait again (unless turned off for this session).
                Chip {
                  label: "keep waiting"
                  visible: rrBlock.waiting && !rrBlock.running && !rrBlock.rr.disabled
                  onClicked: root.act(["renew-remote", rrBlock.m.server])
                }
                Chip {
                  label: "open page"
                  visible: rrBlock.waiting || rrBlock.confirming
                  onClicked: { root.act(["renewal-open", rrBlock.m.server]); root.close() }
                }
                Chip {
                  label: "clean up now"
                  visible: rrBlock.rr.chainEndPending
                  onClicked: root.act(["renewal-cleanup"])
                }
                // Asking again by hand; not before the server's retryAfter.
                Chip {
                  label: rrBlock.later ? "ask on phone after " + root.clockText(rrBlock.retryAfter) : "ask on phone"
                  visible: rrBlock.canAsk
                  enabled: !rrBlock.later
                  onClicked: root.act(["renew-remote", rrBlock.m.server])
                }
              }
            }

            // Right-aligned and wrapping, so children are listed right to
            // left: log out ends up last on the line.
            Flow {
              visible: sessionRow.expanded
              width: parent.width
              layoutDirection: Qt.RightToLeft
              spacing: Style.space(6)

              Chip {
                label: "log out"
                danger: true
                onClicked: { root.act(["logout", sessionRow.modelData.server]); root.close() }
              }
              // Renew (or log in again) from a phone or another computer.
              Chip {
                label: "other device"
                visible: root.pendingLogin === null && !!root.hostWidget && root.hostWidget.deviceSignIn
                onClicked: root.act(["login-device", sessionRow.modelData.server])
              }
              Chip {
                id: copyChip
                property bool copied: false
                label: copied ? "copied" : "copy address"
                onClicked: {
                  Quickshell.execDetached(["wl-copy", sessionRow.modelData.server])
                  copied = true
                  copiedTimer.restart()
                }
                Timer { id: copiedTimer; interval: 1500; onTriggered: copyChip.copied = false }
              }
              // With one server, the header's dashboard is this one.
              Chip {
                label: "dashboard"
                visible: root.servers.length > 1
                onClicked: { root.act(["web", sessionRow.modelData.server]); root.close() }
              }
            }

            // Remote renewal on or off for this session (ADR-0074). Turning
            // it on shows the page to confirm on, above; turning it off
            // while that waits stops waiting. Once turned off for a session,
            // it stays off until the person signs in again.
            Item {
              id: rrSwitchRow
              readonly property var m: sessionRow.modelData
              readonly property var rec: root.renewalRecord(m.server)
              readonly property bool disabled: !root.switchEnabled(m)
              readonly property bool confirming: !disabled && !!rec.run && rec.run.kind === "enable"
              readonly property bool on: root.switchOn(m, false)
              readonly property string note: root.switchLine(m, rec)
              visible: sessionRow.expanded && root.rrCapable && root.switchRowVisible(m)
              width: parent.width
              height: visible ? rrSwitchColumn.implicitHeight : 0
              Column {
                id: rrSwitchColumn
                width: parent.width
                spacing: Style.space(2)
                Item {
                  width: parent.width
                  height: Math.max(rrSwitchText.implicitHeight, rrSwitch.height) + Style.space(4)
                  Text {
                    id: rrSwitchText
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(18)
                    anchors.right: rrSwitch.left
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: "Remote renewal: " + (rrSwitchRow.confirming ? "confirming" : rrSwitchRow.on ? "on" : "off")
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  ToggleSwitch {
                    id: rrSwitch
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    trackHeight: Style.space(16)
                    enabled: !rrSwitchRow.disabled
                    opacity: enabled ? 1 : 0.45
                    checked: root.switchOn(rrSwitchRow.m, rrSwitchRow.confirming)
                    foreground: root.fg
                    onToggled: {
                      if (rrSwitchRow.disabled) return
                      var server = rrSwitchRow.m.server
                      if (rrSwitchRow.confirming) root.act(["renewal-stop", server])
                      else if (rrSwitchRow.on) root.act(["renewal-disable", server])
                      else root.act(["renewal-enable", server])
                    }
                  }
                }
                Item {
                  visible: rrSwitchRow.note !== ""
                  width: parent.width
                  height: Math.max(rrSwitchNote.implicitHeight, rrRenewChip.visible ? rrRenewChip.implicitHeight : 0)
                  Text {
                    id: rrSwitchNote
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(18)
                    anchors.right: rrRenewChip.visible ? rrRenewChip.left : parent.right
                    anchors.rightMargin: rrRenewChip.visible ? Style.space(8) : 0
                    anchors.verticalCenter: parent.verticalCenter
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: rrSwitchRow.note
                    color: rrSwitchRow.disabled ? root.dim : root.amber
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Chip {
                    id: rrRenewChip
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    visible: rrSwitchRow.disabled && root.pendingLogin === null
                    label: rrSwitchRow.m.expired === true ? "log in" : "renew"
                    onClicked: root.startBrowserLogin(rrSwitchRow.m.server)
                  }
                }
              }
            }

            Loader {
              active: root.browserCapable && root.pickerServer === sessionRow.modelData.server
              visible: active
              width: parent.width
              sourceComponent: Component { BrowserPicker { server: sessionRow.modelData.server } }
            }
          }
        }

        Repeater {
          model: root.loggedOut
          delegate: Column {
            id: loggedOutRow
            required property string modelData
            width: mainColumn.width
            spacing: Style.space(4)
            Text {
              width: parent.width
              text: root.shortHost(loggedOutRow.modelData) + " · Logged out"
              elide: Text.ElideRight
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }
            Row {
              spacing: Style.space(6)
              Chip {
                label: "log in"
                visible: root.pendingLogin === null
                onClicked: root.startBrowserLogin(loggedOutRow.modelData)
              }
              Chip {
                label: "other device"
                visible: root.pendingLogin === null && !!root.hostWidget && root.hostWidget.deviceSignIn
                onClicked: root.act(["login-device", loggedOutRow.modelData])
              }
              Chip {
                label: "forget"
                visible: root.pendingLogin === null
                onClicked: root.act(["forget", loggedOutRow.modelData])
              }
            }
          }
        }

        // ---- Another server, below the sessions.
        Item {
          visible: root.hasRows && !root.connectShown && root.pendingLogin === null
          width: parent.width
          height: addServer.implicitHeight
          Chip {
            id: addServer
            anchors.right: parent.right
            label: "add server"
            onClicked: root.startConnect()
          }
        }

        // ---- No sessions: install or update the CLI, or log in again.
        Column {
          visible: !root.hasRows && root.pendingLogin === null && !root.connectShown
          width: parent.width
          spacing: Style.space(8)
          Text {
            width: parent.width
            elide: Text.ElideRight
            text: root.cliMissing ? "The varlatch CLI is not installed"
              : root.sessionState === "unsupported" ? "This varlatch CLI is too old"
              : root.sessionState === "unavailable" ? "varlatch CLI unavailable"
              : root.knownServer ? "Not logged in to " + root.shortHost(root.knownServer)
              : "Not logged in"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          Text {
            visible: text !== ""
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.cliMissing
              ? "Install the release CLI, checked against its checksums, to ~/.local/bin."
              : !root.cliUsable && root.hostWidget ? root.hostWidget.errorDetail : ""
            color: root.cliMissing ? root.dim : root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Row {
            spacing: Style.space(6)
            Chip {
              label: "install CLI"
              visible: root.cliMissing
              onClicked: { root.hostWidget.installCli(); root.close() }
            }
            Chip {
              label: "update CLI"
              visible: root.sessionState === "unsupported" && !!root.hostWidget && root.hostWidget.cliInstall === "release"
              onClicked: { root.hostWidget.upgradeCli(); root.close() }
            }
            Chip {
              label: "log in"
              visible: root.sessionState === "none" && root.knownServer !== "" && !root.connecting
              onClicked: root.startBrowserLogin(root.knownServer)
            }
            Chip {
              label: "other device"
              visible: root.sessionState === "none" && root.knownServer !== "" && !root.connecting
                && !!root.hostWidget && root.hostWidget.deviceSignIn
              onClicked: root.act(["login-device", root.knownServer])
            }
            Chip {
              label: "other server"
              visible: root.sessionState === "none" && root.knownServer !== "" && !root.connecting
              onClicked: root.startConnect()
            }
          }
        }

        // ---- Server address form.
        Column {
          visible: root.connectShown
          width: parent.width
          spacing: Style.space(6)

          Text {
            width: parent.width
            text: root.hasRows ? "Connect another server" : "Connect to your Varlatch server"
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          Item {
            width: parent.width
            height: Math.max(connectField.implicitHeight, connectChips.implicitHeight)

            TextField {
              id: connectField
              anchors.left: parent.left
              anchors.right: connectChips.left
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              placeholderText: "varlatch.example.com"
              foreground: root.fg
              font.family: root.fontFamily
              inputMethodHints: Qt.ImhUrlCharactersOnly | Qt.ImhNoAutoUppercase
              onTextChanged: root.connectError = ""
              Keys.onPressed: function (event) {
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  root.submitConnect()
                  event.accepted = true
                } else if (event.key === Qt.Key_Escape) {
                  if (root.connectCancellable) root.stopConnect()
                  else root.close()
                  event.accepted = true
                }
              }
            }

            Row {
              id: connectChips
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)
              Chip {
                label: "connect"
                onClicked: root.submitConnect()
              }
              Chip {
                label: "cancel"
                visible: root.connectCancellable
                onClicked: root.stopConnect()
              }
            }
          }

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.connectError !== "" ? root.connectError
              : "Your browser opens for the passkey sign-in."
            color: root.connectError !== "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // ---- Footer: newer plugin code waiting for a shell restart; the
        // CLI version, and a newer release when checkUpdates finds one.
        // "update" only for a release's CLI, which the plugin can replace; a
        // Homebrew copy, source checkout or custom command gets the notes.
        PanelSeparator {
          visible: footer.visible || pluginUpdate.visible
          width: parent.width
        }

        Item {
          id: pluginUpdate
          visible: !!root.hostWidget && root.hostWidget.pluginUpdated
          width: parent.width
          height: Math.max(pluginUpdateText.implicitHeight, restartChip.implicitHeight)

          Text {
            id: pluginUpdateText
            anchors.left: parent.left
            anchors.right: restartChip.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            wrapMode: Text.WordWrap
            text: root.hostWidget && root.hostWidget.installedVersion
              && root.hostWidget.installedVersion !== root.hostWidget.loadedVersion
              ? "Varlatch for Omarchy " + root.hostWidget.installedVersion + " is installed"
              : "A newer copy of this widget is installed"
            color: root.amber
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Chip {
            id: restartChip
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            label: "restart"
            onClicked: root.hostWidget.restartShell()
          }
        }

        Item {
          id: footer
          readonly property var host: root.hostWidget
          visible: !!host && host.cliVersion !== ""
          width: parent.width
          height: Math.max(footerText.implicitHeight, footerChips.implicitHeight)

          Text {
            id: footerText
            anchors.left: parent.left
            anchors.right: footerChips.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            textFormat: Text.StyledText
            text: {
              var h = footer.host
              if (!h) return ""
              // The plugin version the running shell loaded, which is what
              // this panel is; a newer copy on disk shows above, with restart.
              var t = (h.loadedVersion ? "Plugin " + h.loadedVersion + " · " : "") + "CLI " + h.cliVersion
              if (h.cliInstall === "checkout") t += " · source checkout"
              if (h.cliInstall === "homebrew") t += " · Homebrew"
              if (h.updateAvailable) t += " · <font color=\"" + root.amber + "\">" + h.latestVersion + " available</font>"
              return t
            }
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Row {
            id: footerChips
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            Chip {
              label: "notes"
              visible: !!footer.host && footer.host.updateAvailable
              // In the default choice (`browser open --default`) when the CLI
              // has it.
              onClicked: { root.act(["open-notes", footer.host.latestVersion]); root.close() }
            }
            Chip {
              label: "update"
              visible: !!footer.host && footer.host.canUpgrade
              onClicked: { footer.host.upgradeCli(); root.close() }
            }
          }
        }
      }
      }
    }
  }
}
