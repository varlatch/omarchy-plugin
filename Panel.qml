import QtQuick
import QtQuick.Effects
import Quickshell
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
    } else {
      connecting = false
      connectError = ""
      expandedServer = ""
      pickerServer = ""
    }
  }

  // ---- Which browser profile opens links (Varlatch ADR-0073): each
  // server's own choice, or the default one. Read from the helper's
  // browser.json; changed with `varlatch browser set` and `unset` through
  // the helper. Local names and accounts are shown as plain text only.
  readonly property bool browserCapable: hostWidget ? hostWidget.browserCapable : false
  readonly property var browserInfo: hostWidget ? hostWidget.browserInfo : null
  readonly property var installs: browserInfo && Array.isArray(browserInfo.installations) ? browserInfo.installations : []
  // The picker showing: a server address, "default", or "" for none.
  property string pickerServer: ""

  function installName(id) {
    var names = { chrome: "Chrome", chromium: "Chromium", edge: "Edge", brave: "Brave" }
    return names[id] || String(id)
  }
  // Local name, account when signed in, and directory: Chrome names
  // profiles after their account, so local names repeat.
  function profileText(install, directory) {
    for (var i = 0; i < installs.length; i++) {
      if (installs[i].install !== install) continue
      var profiles = installs[i].profiles || []
      for (var j = 0; j < profiles.length; j++) {
        var p = profiles[j]
        if (p.directory !== directory) continue
        var parts = [String(p.localName || ""), String(p.account || "")].filter(function (x) { return x !== "" })
        return parts.join(" · ") + " (" + directory + ")"
      }
    }
    return directory + " (not found here)"
  }
  function choiceText(c) {
    if (!c || c.install === "system") return "System default"
    var t = installName(c.install)
    if (c.profile) t += " · " + profileText(c.install, c.profile)
    if (c.app === true) t += " · app window"
    return t
  }
  function defaultChoice() {
    var d = browserInfo ? browserInfo.default : null
    return d && d.source === "default" ? d : null
  }
  function ownChoice(server) {
    var m = browserInfo && browserInfo.servers ? browserInfo.servers[server] : null
    return m && m.source === "server" ? m : null
  }
  function selector(server) { return server === "default" ? ["--default"] : ["--server", server] }
  // The choices offered: "Inherit default" (a server only), "System
  // default", then each installation's profiles; each with the helper's
  // arguments and whether it is the current one.
  function pickerOptions(server) {
    var isDefault = server === "default"
    var own = isDefault ? defaultChoice() : ownChoice(server)
    var out = []
    if (!isDefault) out.push({ label: "Inherit default (" + choiceText(defaultChoice()) + ")", args: ["inherit"], current: own === null })
    out.push({ label: "System default", args: ["system"], current: isDefault ? own === null : (own !== null && own.install === "system") })
    for (var i = 0; i < installs.length; i++) {
      var inst = installs[i].install
      var profiles = installs[i].profiles || []
      if (profiles.length === 0)
        out.push({ label: installName(inst) + " (last-used profile)", args: [inst],
          current: own !== null && own.install === inst && !own.profile })
      for (var j = 0; j < profiles.length; j++)
        out.push({ label: installName(inst) + " · " + profileText(inst, profiles[j].directory), args: [inst, profiles[j].directory],
          current: own !== null && own.install === inst && own.profile === profiles[j].directory })
    }
    return out
  }
  function choose(server, args) {
    act(["browser-choose"].concat(selector(server), args))
    pickerServer = ""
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

  readonly property var expiredServers: servers.filter(function (s) { return s.expired === true })
  readonly property bool loginUseful: servers.length === 0 || expiredServers.length > 0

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

  // The "Open in" choice for a server (or "default"): the current one, the
  // options with a check on it, and the app window toggle beside a chosen
  // profile, as Omarchy's own web apps open.
  component BrowserPicker: Column {
    id: picker
    property string server: ""
    readonly property var own: server === "default" ? root.defaultChoice() : root.ownChoice(server)
    spacing: Style.space(4)

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: picker.server === "default"
        ? "Release notes, and servers without a choice of their own, open in:"
        : "This server's links open in:"
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    Repeater {
      model: root.pickerOptions(picker.server)
      delegate: Rectangle {
        id: option
        required property var modelData
        width: picker.width
        height: optionText.implicitHeight + Style.space(8)
        radius: Style.space(4)
        color: optionMouse.containsMouse ? Qt.alpha(root.fg, 0.12) : "transparent"
        Text {
          id: optionText
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.space(6)
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: (option.modelData.current ? "✓  " : "    ") + option.modelData.label
          color: option.modelData.current ? root.fg : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        MouseArea {
          id: optionMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.choose(picker.server, option.modelData.args)
        }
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
      // Beside a chosen browser only: the system's opener has no app windows.
      Chip {
        visible: picker.own !== null && picker.own.install !== "system"
        label: picker.own !== null && picker.own.app === true ? "app window: on" : "app window: off"
        onClicked: root.act(["browser-app"].concat(root.selector(picker.server),
          [picker.own !== null && picker.own.app === true ? "off" : "on"]))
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
      // Keys go to the address field while it has focus.
      blocked: connectField.activeFocus
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }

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

        // ---- Sessions. The host name opens that server's dashboard; "⋯"
        // shows the row's other actions: dashboard, copy address, signing
        // in again from another device, and log out.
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
                anchors.right: rowChips.left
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
              // Which browser profile opens this server's links.
              Chip {
                label: "open in"
                visible: root.browserCapable
                onClicked: root.pickerServer = root.pickerServer === sessionRow.modelData.server ? "" : sessionRow.modelData.server
              }
            }

            BrowserPicker {
              visible: sessionRow.expanded && root.browserCapable && root.pickerServer === sessionRow.modelData.server
              width: parent.width
              server: sessionRow.modelData.server
            }
          }
        }

        // ---- Another server, below the sessions.
        Item {
          visible: root.servers.length > 0 && !root.connectShown && root.pendingLogin === null
          width: parent.width
          height: addServer.implicitHeight
          Chip {
            id: addServer
            anchors.right: parent.right
            label: "add server"
            onClicked: root.startConnect()
          }
        }

        // ---- The default browser choice: release notes, and the servers
        // without a choice of their own.
        Item {
          visible: root.browserCapable && root.pendingLogin === null && !root.connectShown
          width: parent.width
          height: Math.max(defaultText.implicitHeight, defaultChip.implicitHeight)
          Text {
            id: defaultText
            anchors.left: parent.left
            anchors.right: defaultChip.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: "Default browser: " + root.choiceText(root.defaultChoice())
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Chip {
            id: defaultChip
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            label: "change"
            onClicked: root.pickerServer = root.pickerServer === "default" ? "" : "default"
          }
        }
        BrowserPicker {
          visible: root.browserCapable && root.pickerServer === "default" && root.pendingLogin === null && !root.connectShown
          width: parent.width
          server: "default"
        }

        // ---- No sessions: install or update the CLI, or log in again.
        Column {
          visible: root.servers.length === 0 && root.pendingLogin === null && !root.connectShown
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
            text: root.servers.length > 0 ? "Connect another server" : "Connect to your Varlatch server"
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
