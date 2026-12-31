import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Varlatch session disclosure. Everything shown here
// comes from `varlatch status --json`, which reads local files only: the
// widget never makes ambient authenticated calls with a stored credential,
// except one remote renewal request (ADR-0074) per source credential for a
// session the user enrolled for it, when that session is about to expire.
// The one ambient network read is the opt-in release check (checkUpdates),
// which is anonymous and cached by the helper.
// Actions (login/renew, logout, verify with --probe) live in the panel,
// the omarchy menu, and the expiry notifications.
BarWidget {
  id: root
  moduleName: "varlatch"

  // "ok" | "warning" | "expired" | "none" | "unsupported" | "unavailable"
  property string sessionState: "unavailable"
  property var servers: []
  property string errorDetail: ""
  // server url -> last state notified for it, so each transition into
  // warning/expired notifies exactly once.
  property var _notified: ({})

  // The CLI, from varlatchCommand: a JSON array is the program and its
  // arguments; a string naming an existing executable is that program (a
  // path may hold spaces); any other string is split on whitespace. Either
  // way it reaches the CLI as an argument vector through a fixed script in
  // a login shell (for your PATH, ~/.local/bin): never shell text, so
  // quotes, `$`, `;` and `~` are plain characters. bin/varlatch-menu
  // follows the same rule.
  readonly property var commandSetting: setting("varlatchCommand", "varlatch")
  readonly property string _runArgs: 'exec "$@"'
  readonly property string _runString: 'c=$1; shift; if [ -x "$c" ] && [ ! -d "$c" ]; then exec "$c" "$@"; fi; '
    + 'read -rd "" -a w <<<"$c" || true; [ ${#w[@]} -gt 0 ] || w=(varlatch); exec "${w[@]}" "$@"'
  function cliCommand(args) {
    var v = commandSetting
    if (v !== null && v !== undefined && typeof v === "object" && typeof v.length === "number") {
      var argv = []
      for (var i = 0; i < v.length; i++) {
        if (typeof v[i] !== "string") { argv = []; break }
        argv.push(v[i])
      }
      if (argv.length > 0 && argv[0] !== "") return ["bash", "-lc", _runArgs, "varlatch"].concat(argv, args)
      v = "varlatch"
    }
    return ["bash", "-lc", _runString, "varlatch", typeof v === "string" ? v : "varlatch"].concat(args)
  }
  readonly property int refreshSec: Math.max(15, parseInt(String(setting("refreshIntervalSec", 30)), 10) || 30)
  readonly property bool notifyExpiry: setting("notifyExpiry", "on") !== "off"
  readonly property bool showWhenLoggedOut: setting("showWhenLoggedOut", "on") !== "off"
  // A localhost dev server should not count as "logged in" (or color the
  // bar) unless explicitly asked for.
  readonly property bool showLocalhost: setting("showLocalhost", "off") === "on"

  function isLocalhost(url) {
    return /^[a-z]+:\/\/(localhost|127\.)/.test(String(url || ""))
  }

  // A refresh requested mid-run (settings arriving after the first timer
  // tick) re-runs once the current process exits, so the widget never sits
  // on output from a stale command.
  property bool _refreshQueued: false
  // Order reads independently of the clock. Verify and a refresh can
  // start in the same millisecond and complete in either order.
  property int _nextRead: 0
  property int _statusRead: 0
  property int _verifyRead: 0
  property int _appliedRead: 0
  property double _statusStartedMs: 0
  property double _verifyStartedMs: 0
  property double statusStartedMs: 0
  function refresh() {
    loginFile.reload()
    // A sign-in whose process died without cleaning up would otherwise
    // stay on the panel; the helper forgets it.
    if (pendingLogin !== null) Quickshell.execDetached([menuHelper, "login-check"])
    // Likewise a remote renewal step whose process is gone.
    if (renewalRunning()) Quickshell.execDetached([menuHelper, "renewal-check"])
    if (statusProc.running) { _refreshQueued = true; return }
    _statusRead = ++_nextRead
    _statusStartedMs = Date.now()
    statusProc.running = true
  }

  onSettingsChanged: { refresh(); refreshVersion(); injectPanel() }

  // ---- CLI version and updates, from `varlatch-menu version-info`: the
  // installed version, how it is installed (a "release" CLI can be replaced
  // by the plugin; "homebrew", "checkout" and "custom" cannot), and with
  // checkUpdates on, the latest release (the helper caches the check).
  property string cliVersion: ""
  property string cliInstall: ""
  property string latestVersion: ""
  property bool updateAvailable: false
  property string releaseUrl: ""
  readonly property bool canUpgrade: updateAvailable && cliInstall === "release"

  // maxAge (seconds, optional): check for a release when the last check
  // is older than that. Without it, the helper's background default
  // applies. The helper never checks more than once an hour.
  property bool _versionQueued: false
  property int _queuedMaxAge: 0
  property int _versionMaxAge: 0
  function refreshVersion(maxAge) {
    var age = maxAge > 0 ? maxAge : 0
    if (versionProc.running) {
      _versionQueued = true
      if (age > 0 && (_queuedMaxAge === 0 || age < _queuedMaxAge)) _queuedMaxAge = age
      return
    }
    _versionMaxAge = age
    versionProc.running = true
  }

  function shellQuote(s) {
    return "'" + String(s || "").replace(/'/g, "'\\''") + "'"
  }

  function validVersion(v) {
    var s = String(v || "")
    return s.length > 0 && s.length <= 64 && /^v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$/.test(s)
  }

  function upgradeCli() {
    var cmd = shellQuote(root.menuHelper) + " upgrade-cli"
    if (validVersion(root.latestVersion)) cmd += " " + shellQuote(root.latestVersion)
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", cmd])
  }

  // ---- Which browser profile opens links (Varlatch ADR-0073). Whether the
  // CLI has `browser` comes with version-info, which asks once per CLI
  // version; the installations, profiles and choices are in browser.json,
  // which the helper re-reads when the panel opens and after a change. The
  // status poll never asks. Without the command, links open as before.
  property bool cliBrowser: false
  property var browserInfo: null
  FileView {
    id: browserFile
    path: Quickshell.env("HOME") + "/.local/state/varlatch-omarchy/browser.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var doc = null
      try { doc = JSON.parse(text()) } catch (e) {}
      root.browserInfo = doc && typeof doc === "object" ? doc : null
    }
    onLoadFailed: root.browserInfo = null
  }
  // Profiles hidden from the panel's full list and the menu: pairs of
  // installation ID and directory key, the plugin's own display preference
  // (browser-hide / browser-unhide; the CLI's settings are not touched).
  property var hiddenPairs: []
  FileView {
    id: hiddenFile
    path: Quickshell.env("HOME") + "/.local/state/varlatch-omarchy/hidden.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var doc = null
      try { doc = JSON.parse(text()) } catch (e) {}
      root.hiddenPairs = Array.isArray(doc) ? doc : []
    }
    onLoadFailed: root.hiddenPairs = []
  }
  readonly property bool browserCapable: cliBrowser && browserInfo !== null && browserInfo.capable === true
    && browserInfo.version === cliVersion && sessionState !== "unavailable" && sessionState !== "unsupported"
  function refreshBrowsers() { if (browserCapable) Quickshell.execDetached([menuHelper, "browser-info"]) }

  // ---- Renewing a session from your phone (Varlatch ADR-0074). Whether
  // the CLI has `session renew --remote` comes with version-info (asked once
  // per CLI version). Where each server stands is its `remoteRenewal` in
  // the status poll, which the CLI leaves out when there is nothing to
  // report; the helper's renewal.json holds only what runs now and the last
  // answer's words. Without the command, none of this shows.
  property bool cliRemoteRenewal: false
  // `session renew --remote --cancel`: Cancel shows only when help lists it.
  property bool cliRenewalCancel: false
  readonly property bool remoteRenewalCapable: cliRemoteRenewal
    && sessionState !== "unavailable" && sessionState !== "unsupported"
  property var renewalInfo: null
  FileView {
    id: renewalFile
    path: Quickshell.env("HOME") + "/.local/state/varlatch-omarchy/renewal.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var doc = null
      try { doc = JSON.parse(text()) } catch (e) {}
      root.renewalInfo = doc && typeof doc === "object" && doc.servers && typeof doc.servers === "object" ? doc : null
      if (root.remoteRenewalCapable && root.servers.length > 0) root.considerRenewals(root.servers, Date.now(), root.statusStartedMs)
    }
    onLoadFailed: root.renewalInfo = null
  }
  // A server's record in renewal.json: {run, result}, either may be missing.
  function renewalOf(server) {
    var r = renewalInfo ? renewalInfo.servers[server] : null
    return r && typeof r === "object" ? r : ({})
  }
  function renewalRunning() {
    if (!renewalInfo) return false
    if (renewalInfo.cleanupBusy) return true
    for (var k in renewalInfo.servers) {
      var r = renewalInfo.servers[k]
      if (r && (r.run || r.busy)) return true
    }
    return false
  }
  // Extract a stable request identifier from a pending object or URL.
  function requestIdOf(p) {
    if (!p || typeof p !== "object") return ""
    if (typeof p.req === "string" && p.req !== "") return p.req
    var u = typeof p.url === "string" ? p.url : ""
    if (u !== "") {
      var m = u.match(/\/me\/renewals\/([^/?#]+)/)
      if (m && m[1]) return m[1]
      return u
    }
    return String(p.requestedAt || p.expiresAt || "")
  }
  // The 69/75 wait-ended record for this server+credential, if any.
  function waitEndedOf(rec, credId) {
    if (!rec || typeof rec !== "object") return null
    var w = rec.waitEnded
    if (w && typeof w === "object" && (w.credentialId || null) === (credId || null)) return w
    var r = rec.result
    if (r && (r.kind === "renew" || r.kind === "cancel")
        && (r.code === 69 || r.code === 75 || r.outcome === "unreachable" || r.outcome === "pending")
        && (r.credentialId || null) === (credId || null)) {
      return r
    }
    return null
  }
  // True while any wait, poll, enable, cancel, disable, or cleanup step runs
  // for this server: the level-triggered tick skips without tearing down its
  // retry schedule.
  function actionInFlight(rec) {
    if (renewalInfo && renewalInfo.cleanupBusy) return true
    return !!(rec && (rec.run || rec.busy))
  }
  // Remembered pending (req + url + expiresAt) seen during a --wait run, so a
  // 69 with a null URL still shows Waiting with its link.
  property var _seenPending: ({})
  function seenPendingOf(server) {
    var p = _seenPending[server]
    return p && typeof p === "object" ? p : null
  }
  // remoteRenewal as the CLI means a missing one: not enrolled, not
  // disabled, nothing pending, recorded or being ended.
  function renewalFields(r) {
    r = r && typeof r === "object" ? r : {}
    return {
      enrolled: r.enrolled === true,
      disabled: r.disabled === true,
      pending: r.pending && typeof r.pending === "object" ? r.pending : null,
      lastOutcome: typeof r.lastOutcome === "string" && r.lastOutcome !== "" ? r.lastOutcome : null,
      retryAfter: typeof r.retryAfter === "string" && r.retryAfter !== "" ? r.retryAfter : null,
      chainEndPending: r.chainEndPending === true,
      // What the server said when it last refused this session; null until then.
      canAsk: typeof r.canAsk === "boolean" ? r.canAsk : null
    }
  }

  // The automatic runs and level-triggered whoami resume:
  // - At start-up (first poll seeing a server), a non-disabled server with a
  //   waiting request and no previous 69/75 result for that request id uses
  //   `renew-remote --resume`.
  // - Level-triggered on every applied status read, timer tick, and
  //   renewal.json update: while `pending` is set and either the server is
  //   disabled or a --wait/cancel run for that request id ended 69/75, one
  //   per-server schedule keyed by request id runs `renewal-poll`
  //   (`varlatch whoami --server <addr> --json`) with backoff 60s..600s.
  //   While any wait/cancel/enable/disable/cleanup/poll action runs, the tick
  //   SKIPS without tearing the schedule down, so a stale status read or a
  //   failed Cancel/Disable (e.g. 69) never loses the retry. Past expiresAt,
  //   the final settle attempt counts done only once the helper records a
  //   poll that STARTED at or after expiresAt (`pollStartedAtMs >= expiresAt`),
  //   with bounded retries when busy.
  // - Otherwise once per source credential, when expiring or expired <= 24h,
  //   enrolled, not disabled, no recorded outcome, and no chainEndPending,
  //   starts `renew-remote --auto`.
  property var _renewSeen: ({})
  property var _renewAsked: ({})
  property var _pendingPoll: ({})
  function considerRenewals(list, now, statusStarted) {
    if (!remoteRenewalCapable) return
    var snapMs = typeof statusStarted === "number" ? statusStarted : statusStartedMs
    var live = {}
    for (var j = 0; j < list.length; j++) live[list[j].server] = true
    for (var k in _pendingPoll) if (!live[k]) delete _pendingPoll[k]
    for (var sk in _seenPending) if (!live[sk]) delete _seenPending[sk]
    for (var i = 0; i < list.length; i++) {
      var s = list[i]
      var rr = s.remoteRenewal || renewalFields(null)
      var rec = renewalOf(s.server)
      var w = waitEndedOf(rec, s.credentialId)
      var wFin = w && typeof w.finishedAtMs === "number" && w.finishedAtMs > 0 ? w.finishedAtMs : 0
      var credId = s.credentialId || null
      // Remember pending (req + url) seen while waiting or in status.
      if (rr.pending !== null && typeof rr.pending.url === "string" && rr.pending.url !== "") {
        _seenPending[s.server] = {
          req: requestIdOf(rr.pending), url: rr.pending.url,
          expiresAt: rr.pending.expiresAt || "", credentialId: credId
        }
      } else if (rec.run && rec.run.kind === "renew" && typeof rec.run.url === "string" && rec.run.url !== "") {
        _seenPending[s.server] = {
          req: requestIdOf(rec.run), url: rec.run.url,
          expiresAt: rec.run.expiresAt || "", credentialId: credId
        }
      } else if (rr.pending !== null && (!rr.pending.url || rr.pending.url === "")) {
        var mem = _seenPending[s.server]
        var fillUrl = (mem && mem.credentialId === credId && mem.url)
          || (w && typeof w.url === "string" && w.url !== "" ? w.url : "")
        if (fillUrl) {
          rr.pending = Object.assign({}, rr.pending, { url: fillUrl })
        }
      } else if (rr.pending === null) {
        var mem0 = _seenPending[s.server]
        if (mem0 && (mem0.credentialId !== credId || snapMs === 0 || snapMs > wFin)) {
          delete _seenPending[s.server]
        }
      }
      var reqId = rr.pending !== null ? requestIdOf(rr.pending) : ""
      var wReq = w && typeof w.req === "string" && w.req !== "" ? w.req
        : (w && typeof w.url === "string" && w.url !== "" ? requestIdOf(w) : "")
      var waitMatchesReq = !!(w && (reqId === "" || wReq === "" || wReq === reqId))
      var isStartup = _renewSeen[s.server] !== true
      if (isStartup) {
        _renewSeen[s.server] = true
        if (rr.pending !== null && !rr.disabled && !waitMatchesReq) {
          Quickshell.execDetached([menuHelper, "renew-remote", s.server, "--resume"])
          continue
        }
      }
      if (rr.pending !== null) {
        var needsResume = rr.disabled || waitMatchesReq
        if (!needsResume) continue
        var pollStartedMs = (typeof rec.pollStartedAtMs === "number" && rec.pollStartedAtMs > 0
          && (!rec.pollReq || reqId === "" || rec.pollReq === reqId)) ? rec.pollStartedAtMs : 0
        var reqFinMs = waitMatchesReq ? wFin : 0
        var expMs = Date.parse(rr.pending.expiresAt || "")
        var hasExp = isFinite(expMs)
        var p = _pendingPoll[s.server]
        if (!p || p.reqId !== reqId) {
          var nextAt = reqFinMs > 0 ? reqFinMs + 60000 : (isStartup ? now : now + 60000)
          if (hasExp) nextAt = Math.min(nextAt, expMs - 5000)
          p = { reqId: reqId, nextAt: nextAt, delayMs: 60000, attempts: 0, expiredRetries: 0, lastFinishedMs: reqFinMs }
          _pendingPoll[s.server] = p
        } else if (reqFinMs > p.lastFinishedMs) {
          p.lastFinishedMs = reqFinMs
          p.delayMs = 60000
          var afterAction = reqFinMs + 60000
          if (hasExp) afterAction = Math.min(afterAction, expMs - 5000)
          if (afterAction > p.nextAt) p.nextAt = afterAction
        }
        // While any action runs for this server, SKIP without tearing down the schedule.
        if (actionInFlight(rec)) continue
        var expired = hasExp && now >= expMs
        if (expired) {
          if (pollStartedMs >= expMs || p.expiredRetries >= 3) continue
          if (p.expiredRetries === 0 || now >= p.nextAt) {
            var retryDelay = Math.min(60000 * Math.pow(2, p.expiredRetries), 600000)
            p.expiredRetries += 1
            p.nextAt = now + retryDelay
            Quickshell.execDetached([menuHelper, "renewal-poll", s.server])
          }
          continue
        }
        if (p.attempts >= 12) continue
        if (now >= p.nextAt) {
          p.attempts += 1
          p.delayMs = Math.min(p.delayMs * 2, 600000)
          var nextCandidate = now + p.delayMs
          if (hasExp && now < expMs - 5000) nextCandidate = Math.min(nextCandidate, expMs - 5000)
          p.nextAt = nextCandidate
          Quickshell.execDetached([menuHelper, "renewal-poll", s.server])
        }
        continue
      }
      // Do not tear down the schedule on a stale status read started before waitEnded finished.
      if (w && wFin > 0 && snapMs > 0 && snapMs <= wFin) continue
      delete _pendingPoll[s.server]
      if (!rr.enrolled || rr.disabled || rr.lastOutcome !== null || rr.chainEndPending) continue
      var due = s.state === "warning"
      if (s.expired === true) {
        var ms = now - Date.parse(s.expiresAt)
        due = isFinite(ms) && ms <= 24 * 3600 * 1000
      }
      if (!due) continue
      var key = s.server + "\n" + (s.credentialId || s.expiresAt || "")
      if (_renewAsked[key] === true) continue
      _renewAsked[key] = true
      Quickshell.execDetached([menuHelper, "renew-remote", s.server, "--auto"])
    }
  }
  onRemoteRenewalCapableChanged: if (remoteRenewalCapable) considerRenewals(servers, Date.now(), statusStartedMs)

  // Device sign-in (login --start / --wait) arrived in CLI 0.14.0.
  readonly property bool deviceSignIn: {
    var parts = String(cliVersion).split("-")[0].split(".").map(function (n) { return parseInt(n, 10) })
    if (parts.length < 3 || parts.some(isNaN)) return false
    return parts[0] > 0 || parts[1] > 14 || (parts[1] === 14 && parts[2] >= 0)
  }

  // First run: no CLI on PATH. The helper installs a release's CLI in a
  // terminal, after the same checks as an update.
  readonly property bool cliMissing: sessionState === "unavailable" && cliInstall === "missing"
  function installCli() {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation",
      shellQuote(root.menuHelper) + " install-cli"])
  }

  Process {
    id: versionProc
    running: false
    command: ["bash", "-lc", root.shellQuote(root.menuHelper) + " version-info"
      + (root._versionMaxAge > 0 ? " --max-age " + root._versionMaxAge : "")]
    stdout: StdioCollector { id: versionStdout; waitForEnd: true }
    onExited: function (exitCode) {
      var doc = null
      if (exitCode === 0) { try { doc = JSON.parse(String(versionStdout.text || "")) } catch (e) {} }
      root.cliVersion = doc ? doc.current || "" : ""
      root.cliInstall = doc ? doc.install || "" : ""
      root.latestVersion = (doc && root.validVersion(doc.latest)) ? doc.latest : ""
      root.updateAvailable = doc ? (doc.updateAvailable === true && root.latestVersion !== "") : false
      root.releaseUrl = doc ? doc.releaseUrl || "" : ""
      root.cliBrowser = doc ? doc.browser === true : false
      root.cliRemoteRenewal = doc ? doc.remoteRenewal === true : false
      root.cliRenewalCancel = doc ? doc.remoteRenewalCancel === true : false
      if (root._versionQueued) {
        var age = root._queuedMaxAge
        root._versionQueued = false
        root._queuedMaxAge = 0
        Qt.callLater(function () { root.refreshVersion(age) })
      }
    }
  }

  // ---- This plugin's own updates. `omarchy plugin update` puts newer
  // code on disk, but the shell keeps running what it loaded until it
  // restarts (it re-creates the widget, from its cached copy). The helper
  // fingerprints the manifest and QML on disk and remembers the
  // fingerprint the running shell loaded. A difference offers a restart:
  // in the panel, in the menu, and in one notification per newer copy. A
  // sign-in under way survives the restart, since its helper runs outside
  // the shell.
  property string loadedCode: ""
  property string loadedVersion: ""
  property string installedCode: ""
  property string installedVersion: ""
  property string _notifiedCode: ""
  readonly property bool pluginUpdated: loadedCode !== "" && installedCode !== "" && installedCode !== loadedCode

  function checkPluginUpdate() { if (!pluginProc.running) pluginProc.running = true }
  function restartShell() { Quickshell.execDetached(["omarchy", "restart", "shell"]) }
  function syncMenuArgs(observed) {
    var args = [menuHelper, "sync-menu"]
    // A terminal logout can happen before the helper reads status again.
    if (observed && observed.length)
      args.push("--seen", JSON.stringify(observed.map(function (s) { return s.server })),
        "--seen-at", String(root.statusStartedMs))
    return args.concat(pluginUpdated ? ["--restart", installedVersion || "update"] : [])
  }

  Process {
    id: pluginProc
    running: false
    command: [root.menuHelper, "plugin-info"]
    stdout: StdioCollector { id: pluginStdout; waitForEnd: true }
    onExited: function (exitCode) {
      var doc = null
      if (exitCode === 0) { try { doc = JSON.parse(String(pluginStdout.text || "")) } catch (e) {} }
      if (!doc || !doc.code || !doc.loadedCode) return
      root.loadedCode = doc.loadedCode
      root.loadedVersion = doc.loadedVersion || ""
      root.installedCode = doc.code
      root.installedVersion = doc.version || ""
      if (root.pluginUpdated && root._notifiedCode !== doc.code) {
        root._notifiedCode = doc.code
        Quickshell.execDetached([root.menuHelper, "notify-plugin-update", root.installedVersion])
        Quickshell.execDetached(root.syncMenuArgs())
      }
    }
  }

  Timer {
    interval: 60 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.checkPluginUpdate()
  }

  // Hourly; the helper only goes to the network once its cache is stale.
  Timer {
    interval: 3600 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshVersion()
  }

  // The CLI decides "expiring" (under 20% of the credential's lifetime
  // left); older CLIs lack the field, so fall back to the same rule here.
  function classify(server, now) {
    if (server.expired === true) return "expired"
    if ("expiring" in server) return server.expiring === true ? "warning" : "ok"
    if (server.issuedAt && server.expiresAt) {
      var issued = Date.parse(server.issuedAt)
      var expires = Date.parse(server.expiresAt)
      if (isFinite(issued) && isFinite(expires) && expires > issued
          && (expires - now) < (expires - issued) * 0.2) return "warning"
    }
    return "ok"
  }

  function shortHost(url) {
    return String(url || "").replace(/^[a-z]+:\/\//, "").replace(/[/].*$/, "")
  }

  function remainingText(expiresAt, now) {
    var ms = Date.parse(expiresAt) - now
    if (!isFinite(ms)) return ""
    if (ms <= 0) return "expired"
    var h = Math.floor(ms / 3600000)
    var m = Math.floor((ms % 3600000) / 60000)
    return h > 0 ? h + "h" + (m > 0 ? " " + m + "m" : "") + " left" : m + "m left"
  }

  // Apply `probe` fields from an older `status --probe --json` response onto
  // matching server+credential rows when a newer offline `status --json`
  // completed while Verify was in flight, keeping the newer renewal snapshot.
  function mergeProbeResults(currentServers, probedServers) {
    var byServer = {}
    for (var i = 0; i < probedServers.length; i++) {
      var ps = probedServers[i]
      if (ps && typeof ps.server === "string" && ps.probe !== undefined && ps.probe !== null) {
        byServer[ps.server] = ps
      }
    }
    var out = []
    for (var j = 0; j < currentServers.length; j++) {
      var cur = currentServers[j]
      var match = byServer[cur.server]
      if (match && (match.credentialId || null) === (cur.credentialId || null)) {
        var copy = Object.assign({}, cur)
        copy.probe = match.probe
        out.push(copy)
      } else {
        out.push(cur)
      }
    }
    return out
  }

  function parse(stdout, startedMs, isProbe, sequence) {
    var doc
    try { doc = JSON.parse(stdout) } catch (e) {}
    if (!doc || !Array.isArray(doc.servers) || !doc.servers.every(function (s) {
      return s && typeof s.server === "string" && s.server !== ""
    })) {
      if (isProbe) {
        root.verifyError = "unparseable verify output"
      } else if (sequence >= root._appliedRead) {
        root._appliedRead = sequence
        root.servers = []
        root.sessionState = "unavailable"
        root.errorDetail = "unparseable status output"
        Quickshell.execDetached(root.syncMenuArgs())
      }
      return
    }
    if (sequence < root._appliedRead) {
      if (isProbe) {
        root.servers = mergeProbeResults(root.servers, doc.servers)
      }
      return
    }
    var now = Date.now()
    var list = doc.servers.filter(function (s) {
      return root.showLocalhost || !root.isLocalhost(s.server)
    })
    var worst = list.length === 0 ? "none" : "ok"
    var notified = {}
    for (var i = 0; i < list.length; i++) {
      var s = list[i]
      s.state = classify(s, now)
      s.remoteRenewal = renewalFields(s.remoteRenewal)
      if (s.state === "expired") worst = "expired"
      else if (s.state === "warning" && worst !== "expired") worst = "warning"
      if (s.state === "warning" || s.state === "expired") {
        notified[s.server] = s.state
        if (root.notifyExpiry && root._notified[s.server] !== s.state) {
          // Routed through the helper so the notification's action button
          // ("Renew now" / "Log in") can start the login.
          Quickshell.execDetached([root.menuHelper, "notify-session", s.server, s.state,
            s.state === "expired"
              ? "Credential for " + shortHost(s.server) + " has expired; log in again."
              : "Credential for " + shortHost(s.server) + " expires soon (" + remainingText(s.expiresAt, now) + ")."])
        }
      }
    }
    if (!isProbe) {
      // Preserve probe results from an earlier Verify on matching
      // server+credential rows when a newer offline refresh completes after it.
      list = mergeProbeResults(list, root.servers || [])
    }
    root._appliedRead = sequence
    root._notified = notified
    root.statusStartedMs = startedMs > 0 ? startedMs : now
    root.servers = list
    root.sessionState = worst
    root.errorDetail = ""
    considerRenewals(list, now, root.statusStartedMs)
    // Keep the omarchy-menu submenu in step with session state (it no-ops
    // and skips the menu refresh when nothing changed).
    Quickshell.execDetached(root.syncMenuArgs(list))
  }

  readonly property string menuHelper:
    Quickshell.env("HOME") + "/.config/omarchy/plugins/varlatch/bin/varlatch-menu"

  // In-panel verification: same `status --probe --json` the menu route uses,
  // but the results land on the session rows instead of a notification.
  property bool verifying: false
  property string verifyError: ""
  function verify() {
    if (verifyProc.running) return
    verifying = true
    verifyError = ""
    _verifyRead = ++_nextRead
    _verifyStartedMs = Date.now()
    verifyProc.running = true
  }

  Process {
    id: verifyProc
    running: false
    command: root.cliCommand(["status", "--probe", "--json"])
    stdout: StdioCollector { id: verifyStdout; waitForEnd: true }
    stderr: StdioCollector { id: verifyStderr; waitForEnd: true }
    onExited: function (exitCode) {
      root.verifying = false
      if (exitCode === 0) {
        // The probe payload is a full status document whose servers carry
        // `probe` results (and freshly backfilled expiry metadata).
        root.parse(String(verifyStdout.text || ""), root._verifyStartedMs, true, root._verifyRead)
      } else {
        root.verifyError = String(verifyStderr.text || "").trim() || "verify failed"
      }
    }
  }

  // Browser sign-in in flight ({server, url, pid}) or null. The helper runs
  // the login without a terminal and records it here, so the panel can
  // offer "open link" / "cancel" instead of a window showing the URL.
  property var pendingLogin: null
  FileView {
    id: loginFile
    path: Quickshell.env("HOME") + "/.local/state/varlatch-omarchy/login.json"
    watchChanges: true
    printErrors: false
    // `text()` is stale inside the change signal; reload and parse on load.
    onFileChanged: reload()
    onLoaded: {
      var doc = null
      try { doc = JSON.parse(text()) } catch (e) {}
      root.pendingLogin = doc && doc.state === "pending" ? doc : null
    }
    onLoadFailed: root.pendingLogin = null
  }

  // Keep remembered addresses out of the session list used for expiry,
  // verification, notifications and remote renewal.
  function loggedOutServers(known) {
    var current = servers.map(function (s) { return s.server })
    return known.filter(function (u, i) {
      return typeof u === "string" && u !== "" && known.indexOf(u) === i
        && current.indexOf(u) < 0 && (root.showLocalhost || !root.isLocalhost(u))
    })
  }
  readonly property var loggedOut: loggedOutServers(rememberedServers)
  property var rememberedServers: []
  FileView {
    id: serversFile
    path: Quickshell.env("HOME") + "/.local/state/varlatch-omarchy/servers.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var list = null
      try { list = JSON.parse(text()) } catch (e) {}
      root.rememberedServers = Array.isArray(list) ? list : []
    }
    onLoadFailed: root.rememberedServers = []
  }

  // Where "log in" goes when no session is stored: a server seen before
  // (a real deployment first), else $VARLATCH_SERVER. Empty means the
  // panel asks for an address.
  readonly property string knownServer: {
    var list = rememberedServers.filter(function (u) {
      return typeof u === "string" && (root.showLocalhost || !root.isLocalhost(u))
    })
    list.sort(function (a, b) { return (root.isLocalhost(a) ? 1 : 0) - (root.isLocalhost(b) ? 1 : 0) })
    return list.length > 0 ? list[0] : String(Quickshell.env("VARLATCH_SERVER") || "")
  }

  Process {
    id: statusProc
    running: false
    // Login shell so the user's PATH (~/.local/bin) resolves the CLI.
    command: root.cliCommand(["status", "--json"])
    stdout: StdioCollector { id: statusStdout; waitForEnd: true }
    stderr: StdioCollector { id: statusStderr; waitForEnd: true }
    onExited: function (exitCode) {
      var out = String(statusStdout.text || "")
      var err = String(statusStderr.text || "")
      if (root._refreshQueued) { root._refreshQueued = false; Qt.callLater(root.refresh) }
      if (root._statusRead < root._appliedRead) return
      if (exitCode === 0) {
        root.parse(out, root._statusStartedMs, false, root._statusRead)
        return
      }
      root._appliedRead = root._statusRead
      root.servers = []
      if ((out + err).indexOf("Usage:") >= 0) {
        // The CLI resolved but predates the `status` command.
        root.sessionState = "unsupported"
        root.errorDetail = "varlatch CLI has no `status`; update it"
      } else {
        root.sessionState = "unavailable"
        root.errorDetail = err.trim() || "varlatch not found"
      }
      // The menu offers installing the CLI while it is missing.
      Quickshell.execDetached(root.syncMenuArgs())
    }
  }

  Timer {
    interval: root.refreshSec * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---- Panel wiring (shape contract for shell popout routing).
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function togglePanel() { if (panelLoader.item) panelLoader.item.toggle() }
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  function closeForPopoutSwitch() { if (panelLoader.item) panelLoader.item.closeForPopoutSwitch() }

  readonly property real openPanelIndicatorWidth: content.implicitWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  onBarChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  IpcHandler {
    target: "varlatch"
    function refresh(): void { root.broadcast("refresh") }
    function refreshVersion(): void { root.broadcast("refreshVersion") }
    function verify(): void { root.verify() }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    // Open the panel on its server address form.
    function connect(): void { if (panelLoader.item) panelLoader.item.startConnect() }
    // Open the panel with a server's other actions showing (for checks).
    function showActions(server: string): void {
      if (!panelLoader.item) return
      panelLoader.item.open()
      panelLoader.item.expandedServer = server
    }
    // Open the panel on a server's browser picker ("default" for the
    // default one), for checks; showAllProfiles also opens its full list.
    function showPicker(server: string): void {
      if (!panelLoader.item) return
      panelLoader.item.open()
      panelLoader.item.pickerServer = server
    }
    function showAllProfiles(server: string): void {
      if (!panelLoader.item) return
      panelLoader.item.open()
      panelLoader.item.pickerServer = server
      panelLoader.item.pickerAll = true
    }
    function debugState(): string {
      return JSON.stringify({ sessionState: root.sessionState, servers: root.servers, pendingLogin: root.pendingLogin, cliVersion: root.cliVersion, cliInstall: root.cliInstall, browserCapable: root.browserCapable, pickerServer: panelLoader.item ? panelLoader.item.pickerServer : "", pickerAll: panelLoader.item ? panelLoader.item.pickerAll : false, hiddenCount: root.hiddenPairs.length, avatarsChecked: panelLoader.item ? Object.keys(panelLoader.item.avatarOk).length : 0, latestVersion: root.latestVersion, updateAvailable: root.updateAvailable, errorDetail: root.errorDetail, opened: root.opened, hasPanel: !!panelLoader.item, connecting: panelLoader.item ? panelLoader.item.connecting : false, connectFocused: panelLoader.item ? panelLoader.item.connectFocused : false, expandedServer: panelLoader.item ? panelLoader.item.expandedServer : "", loadedVersion: root.loadedVersion, installedVersion: root.installedVersion, pluginUpdated: root.pluginUpdated, remoteRenewalCapable: root.remoteRenewalCapable, renewalInfo: root.renewalInfo })
    }
  }

  readonly property string tooltipText: {
    if (cliMissing) return "Varlatch: the CLI is not installed; click to install it"
    if (sessionState === "unavailable") return "Varlatch: CLI unavailable (" + errorDetail + ")"
    if (sessionState === "unsupported") return "Varlatch: " + errorDetail
    if (sessionState === "none") return knownServer
      ? "Varlatch: not logged in; click to log in"
      : "Varlatch: not logged in; click to connect to a server"
    var now = Date.now()
    var lines = []
    for (var i = 0; i < servers.length; i++) {
      var s = servers[i]
      lines.push(shortHost(s.server) + ": " + (s.state === "expired" ? "EXPIRED"
        : s.expiresAt ? remainingText(s.expiresAt, now) : "no expiry recorded")
        + (remoteRenewalCapable && s.remoteRenewal && s.remoteRenewal.pending ? ", waiting for approval on another device" : ""))
    }
    if (updateAvailable) lines.push("CLI " + latestVersion + " available")
    if (pluginUpdated) lines.push("Restart the shell to load Varlatch for Omarchy " + (installedVersion || "update"))
    return "Varlatch\n" + lines.join("\n")
  }

  visible: sessionState !== "none" || showWhenLoggedOut
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // The visual is our own Row (brand mark + label); suppress the built-in
    // label but keep the button's chrome, tooltip and click handling.
    text: ""
    hasVisualContent: true
    labelVisible: false
    fixedWidth: content.implicitWidth + button.scaledHorizontalMargin * 2
    active: root.sessionState === "warning" || root.sessionState === "expired"
    tooltipText: root.tooltipText
    onPressed: function (b) {
      // Left click: anchored panel. Middle click: the searchable menu route.
      if (b === Qt.MiddleButton) {
        if (root.bar) root.bar.run("omarchy menu summon varlatch")
        return
      }
      root.togglePanel()
    }

    // Icon-only, state told by color: theme foreground when the session is
    // healthy, amber when close to expiry, theme urgent (red) when logged
    // out, expired, or the CLI is unusable. Detail lives in the tooltip.
    readonly property color contentColor: root.sessionState === "ok" ? button.foreground
      : root.sessionState === "warning" ? "#e0993e"
      : button.activeColor
    readonly property real markSize: Math.max(12, Math.round(button.barSize * 0.5))

    Item {
      id: content
      implicitWidth: button.markSize
      implicitHeight: button.markSize
      anchors.centerIn: parent
      // Brand mark, colorized like the tray's symbolic icons (the source is
      // white-on-transparent: MultiEffect colorization preserves luminance).
      Image {
        id: markImage
        anchors.fill: parent
        source: Qt.resolvedUrl("assets/varlatch-mark-symbolic.png")
        sourceSize: Qt.size(64, 64)
        fillMode: Image.PreserveAspectFit
        smooth: true
        visible: false
      }
      MultiEffect {
        anchors.fill: markImage
        source: markImage
        colorization: 1.0
        colorizationColor: button.contentColor
        opacity: root.sessionState === "unavailable" || root.sessionState === "unsupported" ? 0.6 : 1
      }
    }
  }
}
