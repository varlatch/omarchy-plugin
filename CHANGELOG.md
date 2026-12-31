# Changelog

## 0.9.0 (2026-12-31)

Needs Varlatch CLI and server 0.75.0 or newer to know when a computer can no
longer ask.

- **Ask on phone goes away once this computer can no longer ask**, so only
  signing in is left. The server decides that, not the clock: a remembered
  computer that was off for weeks can still ask (Varlatch CLI with `canAsk`
  in `status --json`).

## 0.8.0 (2026-12-16)

- Logged-out servers stay in the panel and menu across restarts. Log in
  again or forget an address without affecting your other sessions.

## 0.7.1 (2026-12-07)

Needs Varlatch CLI 0.59.0 or newer for the turned-off state, `--cancel` outcomes and Edge pictures.

- **Remote renewal turned off stays off for the session.** When `varlatch
  status --json` reports `remoteRenewal.disabled` (or the CLI refuses with
  rule `disabled`), the switch stays off with the note "Turned off for this
  session. Sign in again to turn it on." next to **renew** / **log in**,
  automatic requests do not run, and **ask on phone** is hidden. A request
  that was already waiting still shows until it settles.
- **Waiting remote renewal requests settle after 69 or 75.** If a `--wait`
  run ends unreachable (69) or still pending (75), the row keeps its request
  page link and **cancel**, and the widget polls `varlatch whoami --server
  <addr> --json` with bounded backoff (stopping once the request clears,
  expires, or the server is removed, including for a disabled server) so the
  CLI settles the request without creating a new one. Stale 69/75 notes are
  pruned only by a status read started after that run finished.
- **Remote renewal `--cancel` and empty-outcome handling.** Cancelling when
  no request is waiting (`outcome: "none"`, exit 0) clears any waiting row
  quietly instead of showing an error; `denied` (77) and `expired` (80) from
  `--cancel` are handled like the same outcomes of a run. An empty or
  missing `outcome` / `status` in CLI JSON falls back to the exit code's
  wording, then the stderr summary line.
- **Edge profile pictures.** A signed-in Edge profile now shows its account
  picture instead of a letter, with a Varlatch CLI that gives it (Edge names
  the picture `Edge Profile Picture.png`).

## 0.7.0 (2026-12-05)

- **Renew a session from your phone** (Varlatch ADR-0074), with a CLI that
  has `varlatch session renew --remote`. Turn **Remote renewal** on in a
  row's **⋯** and confirm on your phone with a passkey. When the session is
  about to expire, or expired less than 24 hours ago, the widget asks once:
  the row says **Waiting for approval on another device**, opens the request
  page in the server's browser profile on a click, and offers **cancel**.
  After an answer it never asks again on its own: the row says what happened
  in plain words and offers **ask on phone**, which waits for the time the
  server gives before asking again. A request left waiting is seen through
  when the widget starts. A sign-out still being finished on the server
  shows, with **clean up now**. The menu has the same actions. With an older
  CLI nothing changes.
- **Open links in a chosen browser profile**, with a Varlatch CLI that has
  `varlatch browser` (0.58.0 or newer). Each server row shows where its
  links open: the profile's account picture, else its first letter on its
  color, or a globe for the system's default browser, with a corner mark
  for an app window. Click it to choose: inherit the default, the system's
  default browser, the choices already in use, or **All profiles…**, every
  Chrome, Chromium, Edge or Brave profile by local name, signed-in account
  and directory, with a filter. **Open in an app window** at the bottom
  opens the server's own pages in a window without tabs. The picture in
  the header sets the default for release notes and servers without their
  own. The menu has the same choices, with glyphs. The CLI stores them, so
  its own sign-in follows them too.
- **Hide profiles** you never use from the full list and the menu; **Show
  hidden** brings them back. This is the plugin's own preference: the CLI's
  settings do not change, and a profile in use always shows.
- Every dashboard, sign-in and release-notes link opens through
  `varlatch browser open`. When the chosen browser cannot be used, the link
  opens in the default browser and a notice says why. With an older CLI
  nothing changes: links open with `xdg-open`.
- A waiting sign-in also offers **open in default browser**, for when the
  chosen profile has no passkey.
- **The sign-in link stays out of files and command lines.** It carries a
  one-time callback code. The plugin used to keep the CLI's sign-in output,
  link included, in a temporary file, and passed the link to `jq` as an
  argument. It now reads the output through a pipe and keeps the link in
  memory and in its private pending sign-in state only. A failed sign-in's
  notice no longer repeats the link.
- **`varlatchCommand` never goes through a shell.** It is a JSON array of
  the program and its arguments, or a string: one naming an existing
  program as a whole is that program, and any other is split on spaces.
  Quotes, `$`, `;` and `~` are plain characters now, so a path written with
  `~` needs to be written in full. This applies everywhere the plugin runs
  the CLI, the widget's status and verify included, and menu actions quote
  every server address.

## 0.6.1 (2026-12-01)

- **A session close to expiry shows amber in the panel**, like the bar
  icon. Before, its row used a faded red that was hard to tell from an
  expired session. Red in the panel now means only an expired session or a
  verify that did not pass.
- **The panel's footer shows the plugin's version** next to the CLI's,
  as `Plugin 0.6.0 · CLI 0.54.1`: the version the running shell loaded.
- **Fix: the plugin could stop telling when it was updated.** Once its
  record of what the shell had loaded was left empty, every later check
  failed, so neither "restart to load" nor the new footer version showed.
  An empty or broken record now counts as none, and it is written whole.

## 0.6.0 (2026-11-25)

Ready for Varlatch 0.50.0, whose CLI is a native program instead of a file
that Node.js runs. Works with both, and with servers of both.

- **install CLI** takes the native program of a release that has one, and
  the Node.js file of one that has not, by what the release's `SHA256SUMS`
  lists. Node.js is asked for only with the latter. A server on a prerelease
  gets that prerelease.
- **update** from the Node.js CLI to a release with native programs replaces
  the CLI in place: its own self-update cannot. The old CLI comes back when
  the new one does not run, sign-ins are kept, and on a Compose host it stays
  as `varlatch-ts`.
- A native CLI is recognized and offered **update** (its own self-update). A
  Homebrew copy is named as such, and its update is `brew upgrade varlatch`.
- A prerelease CLI (`0.50.0-rc.3`) is offered its release; before, it
  counted as newer.

## 0.5.3 (2026-11-20)

- **Fix: a denied or expired sign-in from another device** showed as a
  generic "Sign-in failed" with the CLI's error lines. The CLI prints its
  answer as JSON over several lines, and the plugin read only the last one.
  It now reads the whole answer, so the notification says the sign-in was
  denied, or that its code expired before it was approved.

## 0.5.2 (2026-11-09, not released separately)

- **Fix: the bar and the Omarchy menu stopped responding** after a browser
  sign-in from the panel, until the shell was restarted (or the laptop
  forced off). The panel is a full-screen overlay that holds keyboard focus,
  and it stayed open over the browser for the whole sign-in. **log in**,
  **renew** and **connect** now close it; reopen it to see the sign-in under
  way. Signing in from another device keeps it open for the code.
- **The menu file is rewritten far less often.** The menu showed time left
  to the minute, so a live session rewrote `omarchy-menu.jsonc` and reloaded
  the menu every minute. It now counts whole hours ("Logged in, 3h left");
  the panel keeps the minutes.
- **No half-written files.** The menu file and the plugin's state files are
  written to a temporary file and renamed into place, so the shell never
  reads one mid-write, and menu updates run one at a time instead of
  interleaving. A symlinked `omarchy-menu.jsonc` stays a symlink.

## 0.5.1 (2026-10-24)

- **Fix: Verify did nothing** when the Varlatch CLI printed a warning, as
  the CLI does from 0.19.0 when Node.js lacks its security fixes. Verify now
  reads only the CLI's output as the status, and on a failure the
  notification shows what the CLI said. Update before moving to Varlatch
  0.19.0.

## 0.5.0 (2026-10-07)

- **Restart after an update:** the shell keeps running the widget code it
  loaded until it restarts, even after `omarchy plugin update`. The widget
  now notices newer code on disk and offers **restart** in the panel, a
  **Restart to load** row in the menu, and one notification with **Restart
  now** (`omarchy restart shell`). A sign-in under way survives it.
- **Each row has "⋯"** for its other actions: **copy address**, **other
  device** (sign in again from a phone or another computer), **log out**,
  and with several servers that server's **dashboard**. The host name opens
  the dashboard too. The header's **dashboard** shows only with one server;
  before, it opened the first server whatever you meant.
- Logged out, **other device** sits next to **log in**.
- The menu has one dashboard row per server.
- Visible text reads "Logged in, 3h 12m left" instead of using a dash.

## 0.4.0 (2026-10-07)

- **First run.** Without the `varlatch` CLI, the panel and the menu offer
  to install it: a terminal asks for your server's address to install the
  CLI version it runs, checks the download like an update, installs it as
  `~/.local/bin/varlatch`, and offers the first sign-in. With no server known
  yet, the panel asks for its address; **add server** signs in to another.
- **Sign in from another device** (CLI 0.14.0 or newer), for when the
  browser here has no passkey: the panel shows an address, a code, and a QR
  code of the address. Start it with **other device** on a waiting sign-in,
  **Log in from another device** in the menu, or the buttons on a failed
  sign-in's and the expiry notifications.
- **Session length:** the `sessionHours` setting (1 to 24; 0 keeps the
  server's default of 12 hours) applies to every sign-in the widget starts.
- **Fresher release check:** opening the panel checks again when the last
  check is over an hour old, and a cache older than the installed CLI is
  checked again; never more than once an hour.
- **Fix:** a sign-in whose process died before it could clean up (killed,
  or from before a reboot) no longer stays on the panel with a cancel that
  did nothing.
- The renew rows in the menu have a glyph.
- Offline tests (`tests/run.sh`) and CI: shellcheck, the manifest, and the
  helper's menu, sign-in, device sign-in, release check, and install paths.

## 0.3.0 (2026-10-07)

- Install with `omarchy plugin add`; the widget adds its own submenu to the
  Omarchy menu and keeps it in step with your sessions.
- The repository is public; release checks and downloads are anonymous.

## 0.2.0 (2026-09-28)

- The panel shows the CLI version and, with `checkUpdates` on, newer
  releases, with release notes and a checked update of the release CLI.
- The CLI version is read again when the panel opens.

## 0.1.0 (2026-09-25)

- First release: sessions, expiry, and sign-in, renewal, and sign-out in the
  Omarchy bar, read offline from `varlatch status --json`.
