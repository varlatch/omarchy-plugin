<p align="center">
  <img src="assets/varlatch-mark.png" width="64" alt="">
</p>

<h1 align="center">Varlatch for Omarchy</h1>

<p align="center">
  Your <a href="https://github.com/varlatch/varlatch">Varlatch</a> sessions in the Omarchy bar:
  which servers you are signed in to, when each credential expires,
  and one-click sign-in, renewal, and sign-out.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License: Apache-2.0"></a>
  <a href="https://github.com/varlatch/varlatch/releases/latest"><img src="https://img.shields.io/github/v/release/varlatch/varlatch?label=varlatch%20CLI" alt="Latest Varlatch CLI release"></a>
</p>

<p align="center">
  <img src="assets/screenshot.png" alt="The Varlatch icon in the Omarchy bar, in amber, with its panel open: two sessions with time left, renew and log out buttons, and the CLI version">
</p>

```bash
omarchy plugin add https://github.com/varlatch/omarchy-plugin.git --enable
```

For session status, the widget runs `varlatch status --json`. See [Install](#install).

## What it shows

The Varlatch mark, icon only, with its state told by color:

- **theme foreground:** at least one live session
- **amber:** less than 20% of a credential's lifetime remains
- **red:** signed out, or a credential has expired
- **red, dimmed:** the `varlatch` CLI is missing or too old

Session rows in the panel use the same colors: green when live, amber when
close to expiry, red when expired.

A left click opens a panel under the widget with one row per session: a
live countdown, **renew** (or **log in** once expired), and **⋯** for the
row's other actions: **copy address**, **other device**, **log out**, and
with several servers **dashboard** for that server. The host name opens
that server's dashboard too. Above the rows, **verify** checks every stored
credential and **dashboard** opens your server (with one server); below
them, **add server** signs in to one more. A middle click opens
the **Varlatch** submenu of the Omarchy menu, which SUPER+SPACE also finds.
The widget keeps that submenu in step with your sessions.

After logout, including from the terminal, the panel keeps a dimmed row
for each server it has seen. Choose **log in**, **other device** when
supported, or **forget** to remove the address. These actions also appear
in the Omarchy menu. The widget saves addresses in
`~/.local/state/varlatch-omarchy/servers.json` across restarts, even
after the last logout. Remembered rows follow the localhost setting and
do not affect the icon or trigger expiry alerts.

## First run

Without the `varlatch` CLI, the panel offers **install CLI**. It opens a
terminal that asks for your server's address, so it can install the CLI
version that server runs (press Enter for the latest release). It then
downloads that release's CLI and checks it (see below), installs it as
`~/.local/bin/varlatch` once you confirm, and offers the first sign-in. When
`~/.local/bin` is not on your `PATH`, it points the widget at the file
instead. From Varlatch 0.50 on, the CLI is one native program and needs
nothing else. The CLI of an earlier release needs Node.js 22 or newer; on
Omarchy, `omarchy install dev-env node` installs it.

With the CLI but no server known yet, the panel asks for the server's
address, and **connect** starts the browser sign-in. The menu's
**Connect to a server** row opens the same form.

"Verify" runs `varlatch status --probe`: one authenticated request per
stored credential, to check that it is still valid and its server
reachable.

Moving into *expiring* or *expired* triggers one desktop notification each,
with a **Renew now** or **Log in** button.

Renewing means signing in again to the same server. From Varlatch 0.10.0 on,
the CLI revokes the credential it replaces only after the new one is
verified and saved, so a cancelled or failed browser sign-in never signs you
out.

The panel's footer shows the plugin's version and the CLI's. With
`checkUpdates` on, it also shows when a newer CLI release is out, with
**notes** and, when the plugin can replace your CLI, **update**. A new release also triggers one notification,
and an **Update CLI** row appears in the menu.

**update** opens a terminal and runs `varlatch self-update`, using `sudo`
when the CLI's directory is not writable. It shows what it verified, and
replaces the CLI only after you confirm. Two CLIs cannot update themselves,
so the plugin does it, the same way: one before 0.11.0, and the Node.js CLI
(0.23 and earlier) to a release with native programs (0.50 and later). That
replaces the old CLI in its place, puts it back when the new one does not
run there, and keeps your sign-ins and settings. On the host of a Compose
installation the old CLI stays beside the new one as `varlatch-ts`, because
that installation's host commands need it.

An install or update downloads over HTTPS from GitHub, takes the file that
the release's `SHA256SUMS` lists for this machine, and always checks its
SHA-256 against that list. When `cosign` is installed, it independently
verifies the Sigstore signature on `SHA256SUMS`. Without `cosign`, a native
CLI also runs its own `verify-release` bootstrap check (the same self-check
that Varlatch's `install.sh` runs; install `cosign` for an independent
signature check). Nothing is installed when a check fails.

This works only for a release's CLI. One installed with Homebrew
(`brew upgrade varlatch`), one built from a source checkout, or a
`varlatchCommand` with arguments gets the release notes instead, since you
update those yourself.

Signing in needs no terminal window. The CLI opens your browser for the
passkey prompt and the panel closes, so it never covers the browser. While
the CLI waits, reopening the panel shows "Signing in to …" with **open
link**, for when the page did not open, **open in default browser** (with a
CLI that has `varlatch browser`, see below), for when the chosen profile
lacks your passkey, **other device**, and **cancel**. The result arrives as
a notification.

## Choosing the browser profile

If you keep work and personal browser profiles apart, the passkey for a
server may live in another profile than the one your system opens. With a
Varlatch CLI that has `varlatch browser` (it chooses among Chrome, Chromium,
Edge and Brave profiles; see the CLI's
[browser profiles page](https://github.com/varlatch/varlatch/blob/main/docs/reference/browser-profiles.md)),
each server row shows where its links open: the profile's account picture,
else a circle in the profile's color with its first letter, or a globe for
the system's default browser. A small window mark in the corner means app
window. Hover it for the browser, name and account; click it to choose:

- **Inherit default**: the default choice (servers only).
- **System default**: the system's default browser, whatever the default
  choice says.
- the choices in use, by you or another server, first;
- **All profiles…**: every profile, by its local name, the account it is
  signed in to, and its directory (Chrome names a signed-in profile after
  its account, so two profiles can share a local name), plus each
  browser's last used profile. Type to filter. **hide** leaves a profile
  out of this list and the menu; **Show hidden** brings it back with
  **unhide**. A profile in use always shows.

At the bottom, **Open in an app window** opens the server's own pages (the
dashboard and the sign-in page) in a window without tabs or address bar,
like Omarchy's web apps. It stays on when you pick another profile. The
picture in the panel's header sets the default choice the same way: for
release notes (always a normal tab) and for servers without a choice of
their own. The menu has the same choices, with glyphs instead of pictures
and without hidden profiles, under **Open links in** and **Default
browser**.

Pictures are read from the profile's own directory only after a fresh
check that the file is a regular file (not a link) of at most 1 MiB, are
decoded in memory, and are never copied, cached on disk or logged. Hidden
profiles are this plugin's own preference, kept as browser and directory
pairs in `~/.local/state/varlatch-omarchy/hidden.json`; the CLI's settings
do not change. A CLI without pictures shows the letters.

The CLI keeps these choices (`varlatch browser set` and `unset`), so its own
sign-in follows them too, and the plugin opens every dashboard, sign-in and
release-notes link with `varlatch browser open`. When the chosen browser or
profile cannot be used, the link opens in the default browser and a notice
says why. With an older CLI, the choice is hidden and links open with
`xdg-open`, as before.

A sign-in link holds a one-time callback code. The plugin keeps it in memory
and in its private pending sign-in state, and hands it to the CLI on its
standard input: never in a log, a temporary file or a command line of its
own.

## Sign in from another device

When the browser on this machine has no passkey for your server, sign in
from another device instead: **other device** on the panel while a sign-in
waits, in a row's **⋯**, or next to **log in** when logged out; **Log in
from another device** in the menu; or **Use another device** on a failed
sign-in's notification (the expiry notifications have an **Another device**
button too). The panel shows an address, a code, and,
with `qrencode` installed, a QR code of the address for a phone's camera.
Open the address on any device, sign in with your passkey, enter the code,
and approve. The widget collects the new credential, and as with a browser
sign-in, the CLI revokes the credential it replaces only once the new one is
saved. The code lasts 10 minutes. This needs Varlatch CLI 0.14.0 or newer.

## Renew from your phone

With a Varlatch CLI that has `varlatch session renew --remote` and a
Varlatch server that supports it, a session you signed in to at this machine
(in the browser, or with a code) can be renewed from another device, such as
your phone, without signing in here again. Nothing of this shows with an
older CLI.

- **Turn it on** per session: **⋯** on its row, then **Remote renewal**
  (the menu has **Remote renewal: on/off** too). The row then asks you to
  confirm on your phone, with a passkey: click it, or **open page**, to open
  that page in the browser profile chosen for the server. When the server
  or the session cannot be enrolled (a session from a token or OIDC, one an
  older CLI stored, an admin who blocked it, a server too old for it), the
  reason shows under the switch. Once turned off for a session, it stays off
  until you sign in again.
- **When the session is about to expire**, or expired less than 24 hours
  ago, the widget asks once, on its own: the row says **Waiting for approval
  on another device**, with **cancel**. Approve on the request page (your
  server can send it to your phone; click the row to open it here). Once
  approved, the CLI installs the renewed session.
- **After an answer it never asks again on its own** for that session: the
  row says what happened (denied, expired, cancelled, refused and why, or
  that you need to sign in again) and offers **ask on phone**, which asks
  again.
- **ask on phone** is there once the session is about to end or has ended,
  for as long as the server lets this computer ask. When the server says when
  you may ask again, the button waits until then and shows the time. **renew** still signs in at this machine.
- A request left waiting when the widget starts is seen through.
- **Finishing sign-out when the server is reachable**: after signing out or
  in again while the server could not be reached, the CLI still has to end
  the old session's renewals there. **clean up now** tries at once.

The CLI does every step and keeps what was asked in its own journal. The
plugin keeps only what is running now and the last answer's words in
`~/.local/state/varlatch-omarchy/renewal.json`: no token, and the CLI's
JSON never goes to a file (while a step runs, only its stderr does, in a
temporary file readable by you only, removed after). See
[Renewing from your phone](https://github.com/varlatch/varlatch/blob/main/docs/reference/passkeys-and-sessions.md#renewing-from-your-phone)
in the Varlatch docs.

## Privacy

The widget polls `varlatch status --json` on a timer, which reads local
files only (`~/.config/varlatch/credentials.json` and repository-local
state). It never uses a stored credential on its own; the only network
requests are the ones you start with a click, a remote renewal request
once a session you enrolled for it is about to expire (see
[Renew from your phone](#renew-from-your-phone)), and, with `checkUpdates` on,
an anonymous check for the latest release, cached in
`~/.local/state/varlatch-omarchy/update.json`. That check runs twice a day
in the background, again when you open the panel and the last one is over
an hour old, and when the cache names an older release than the CLI you
have; never more than once an hour.

## Settings

Set these with `omarchy bar set varlatch <key> <value>` (add `--json` for
`refreshIntervalSec` and `sessionHours`), or on the widget's entry in
`~/.config/omarchy/shell.json`:

- `refreshIntervalSec`: how often to poll, in seconds (default 30, minimum
  15).
- `varlatchCommand`: the CLI to run (default `varlatch` on your `PATH`). For
  a development build, give its path, or a JSON array of the program and
  its arguments:
  `omarchy bar set varlatch varlatchCommand '["env", "VARLATCH_SERVER=https://vl.example.com", "/opt/varlatch/varlatch"]' --json`.
  A string that names an existing program as a whole is that program, even
  with spaces in its path; any other string is split on spaces into the
  program and its arguments. It never goes through a shell: quotes, `$`,
  `;` and `~` are plain characters, so give full paths.
- `sessionHours`: how long a new sign-in lasts, from 1 to 24 hours (default
  0: the server's default, 12 hours). Applies to every sign-in the widget
  starts, renewals included.
- `notifyExpiry`: `on` or `off`.
- `showWhenLoggedOut`: `on` or `off`. With `off`, the widget hides entirely
  when no credentials are stored.
- `checkUpdates`: `on` or `off` (default `off`). With `on`, the widget
  looks for new CLI releases on GitHub.
- `showLocalhost`: `on` or `off` (default `off`). With `off`, sessions on
  `localhost` or `127.*` are ignored everywhere: the bar color, the panel,
  the menu, notifications, and the sign-in and dashboard targets.

## Install

```bash
omarchy plugin add https://github.com/varlatch/omarchy-plugin.git --enable
```

This clones the plugin into `~/.config/omarchy/plugins/varlatch` and puts
the widget on the bar. The widget adds its **Varlatch** submenu to
`~/.config/omarchy/extensions/omarchy-menu.jsonc` by itself, as a managed
block between `// >>> varlatch plugin` and `// <<< varlatch plugin` that it
rewrites as your sessions change. Leave that block alone; everything
outside it stays yours.

Update with `omarchy plugin update varlatch`; remove with
`omarchy plugin remove varlatch`, then delete the managed block.

The shell keeps running the widget code it loaded until it restarts, even
after an update. The widget notices newer code on disk within a minute (or
when you open the panel) and shows "Varlatch for Omarchy 0.5.0 is
installed" with **restart**, a **Restart to load** row in the menu, and one
notification with **Restart now**; all three run `omarchy restart shell`.
A sign-in under way survives the restart.

Requires `jq`, `python3`, and the Varlatch CLI 0.8.0 or newer, which the
panel can install (see [First run](#first-run)). With a CLI before 0.10.0,
the widget works out the *expiring* state itself.

## Development

`tests/run.sh` tests the manifest and `bin/varlatch-menu` offline, each test
in a throwaway `HOME` with stand-ins for the CLI (`tests/fake-varlatch`),
`curl`, `notify-send`, and the omarchy commands. It needs `jq`, `python3`,
Node.js 22 or newer and a C compiler (for stand-ins of the CLI before and
from 0.50), and checks the QR code when `qrencode` is installed. CI runs it with `shellcheck` on every pull request. The QML is
checked by hand on a live bar: `omarchy restart shell` after editing it,
and `omarchy-shell varlatch debugState` for the widget's state.

See [`CHANGELOG.md`](CHANGELOG.md) for what changed in each release.

## License

Copyright © 2026 Robotsson. Licensed under the Apache License 2.0; see
[`LICENSE`](LICENSE).
