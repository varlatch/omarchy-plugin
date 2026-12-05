// The QML's remote renewal decisions (ADR-0074), run under Node.js for
// tests/run.sh: the functions are read from BarWidget.qml and Panel.qml as
// they are and run against stand-ins for the shell. Prints one line per
// check: "ok <label>" or "FAIL <label>: <detail>".
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const root = path.join(__dirname, "..");
// A root-level `function name(...) { ... }` of a QML file, as source text.
function fn(file, name) {
  const text = fs.readFileSync(path.join(root, file), "utf8");
  const start = text.indexOf("\n  function " + name + "(");
  if (start < 0) throw new Error(name + " not found in " + file);
  const end = text.indexOf("\n  }\n", start);
  return text.slice(start + 1, end + 4);
}

let failed = 0;
function check(label, ok, detail) {
  if (ok) console.log("ok    " + label);
  else { failed++; console.log("FAIL  " + label + (detail ? ": " + detail : "")); }
}

// ---- BarWidget.qml: considerRenewals, renewalFields, renewalOf.
function widget(capable, info) {
  const calls = [];
  const ctx = {
    remoteRenewalCapable: capable, menuHelper: "H", renewalInfo: info || null,
    _renewSeen: {}, _renewAsked: {}, calls,
    Quickshell: { execDetached: (argv) => calls.push(argv.slice(1).join(" ")) },
  };
  vm.createContext(ctx);
  vm.runInContext(["renewalFields", "renewalOf", "considerRenewals"].map((n) => fn("BarWidget.qml", n)).join("\n"), ctx);
  return ctx;
}
const NOW = Date.parse("2026-12-06T12:00:00Z");
function server(over, rr) {
  const w = widget(true);
  return Object.assign({ server: "https://vl.example.com", credentialId: "crd_1", state: "ok", expired: false,
    expiresAt: "2026-12-06T14:00:00Z", remoteRenewal: w.renewalFields(rr) }, over);
}
const ON = { enrolled: true };

let w = widget(true);
check("a missing remoteRenewal means the defaults",
  JSON.stringify(w.renewalFields(undefined)) === JSON.stringify({ enrolled: false, pending: null, lastOutcome: null, retryAfter: null, chainEndPending: false }));
w.considerRenewals([server({ state: "warning" }, undefined)], NOW);
check("defaults: no run", w.calls.length === 0, w.calls.join("; "));

w = widget(true);
let list = [server({ state: "warning" }, ON)];
w.considerRenewals(list, NOW); w.considerRenewals(list, NOW); w.considerRenewals(list, NOW);
check("expiring and enrolled: --auto once per credential, however many polls",
  w.calls.length === 1 && w.calls[0] === "renew-remote https://vl.example.com --auto", w.calls.join("; "));
w.considerRenewals([server({ state: "warning", credentialId: "crd_2" }, ON)], NOW);
check("a new source credential: once more", w.calls.length === 2, w.calls.join("; "));

w = widget(true);
w.considerRenewals([server({ state: "warning" }, { enrolled: true, lastOutcome: "denied" })], NOW);
w.considerRenewals([server({ state: "warning" }, { enrolled: true, chainEndPending: true })], NOW);
w.considerRenewals([server({ state: "ok" }, ON)], NOW);
check("not after an answer, nor with a chain being ended, nor while not expiring", w.calls.length === 0, w.calls.join("; "));

w = widget(true);
w.considerRenewals([server({ expired: true, state: "expired", expiresAt: "2026-12-06T02:00:00Z" }, ON)], NOW);
check("expired 10 hours ago: asks", w.calls.length === 1, w.calls.join("; "));
w = widget(true);
w.considerRenewals([server({ expired: true, state: "expired", expiresAt: "2026-12-05T11:00:00Z" }, ON)], NOW);
check("expired 25 hours ago: does not", w.calls.length === 0, w.calls.join("; "));

const PENDING = { requestedAt: "2026-12-06T11:58:00Z", expiresAt: "2026-12-06T12:08:00Z", url: "https://vl.example.com/me/renewals/rr_1" };
w = widget(true);
list = [server({ state: "ok" }, { enrolled: true, pending: PENDING })];
w.considerRenewals(list, NOW); w.considerRenewals(list, NOW);
check("start-up with a waiting request: --resume, once", w.calls.length === 1 && w.calls[0].endsWith("--resume"), w.calls.join("; "));

// A run record left by a reboot or a killed helper: the helper's lock, not
// the record, decides whether a run is live, so the start-up resume still
// happens, once.
w = widget(true, { servers: { "https://vl.example.com": { run: { kind: "renew", pid: 1 } } } });
list = [server({ state: "warning" }, { enrolled: true, pending: PENDING })];
w.considerRenewals(list, NOW);
w.renewalInfo = null;
w.considerRenewals(list, NOW); w.considerRenewals(list, NOW);
check("a stale run record and a waiting request: one --resume",
  w.calls.length === 1 && w.calls[0] === "renew-remote https://vl.example.com --resume", w.calls.join("; "));

w = widget(false);
w.considerRenewals([server({ state: "warning" }, { enrolled: true, pending: PENDING })], NOW);
check("an older CLI: nothing", w.calls.length === 0, w.calls.join("; "));

// ---- Panel.qml: the row's last answer and the switch's note.
const panel = { nowMs: NOW, Qt: { formatTime: () => "12:00", formatDate: () => "Dec 6" } };
vm.createContext(panel);
vm.runInContext(["outcomeWords", "clockText", "renewalLine", "switchLine"].map((n) => fn("Panel.qml", n)).join("\n"), panel);
const row = (rr) => ({ credentialId: "crd_1", remoteRenewal: widget(true).renewalFields(rr) });
const at = NOW / 1000 - 60;
check("no answer: nothing", panel.renewalLine(row(ON), {}, false) === "");
check("the journal's denial, in plain words", panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), {}, false) === "Denied on the other device");
check("with the helper's words when it saw that answer",
  panel.renewalLine(row({ enrolled: true, lastOutcome: "refused" }), { result: { kind: "renew", outcome: "refused", credentialId: "crd_1", text: "Refused: blocked by the server's admin", at } }, false)
    === "Refused: blocked by the server's admin");
check("another credential's answer is not shown",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", credentialId: "crd_0", text: "Server unreachable; the request is kept", at } }, false) === "");
check("a recent answer the journal does not keep (unreachable)",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", credentialId: "crd_1", text: "Server unreachable; the request is kept", at } }, false)
    === "Server unreachable; the request is kept");
check("nothing while a request waits", panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), {}, true) === "");
for (const [o, words] of [["expired", "The request expired before anyone answered"], ["cancelled", "Request cancelled"],
  ["lapsed", "The approved session expired unused; sign in again"], ["chain-ended", "Remote renewal ended; sign in again"],
  ["sign-in-again", "Cannot renew remotely any more; sign in again"]]) {
  check("lastOutcome " + o, panel.renewalLine(row({ enrolled: true, lastOutcome: o }), {}, false) === words);
}
check("a failed enable shows under the switch",
  panel.switchLine(row({}), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Blocked by the server's admin", at } }) === "Blocked by the server's admin");
check("a successful one does not",
  panel.switchLine(row(ON), { result: { kind: "enable", code: 0, credentialId: "crd_1", text: "Remote renewal is on", at } }) === "");

process.exit(failed ? 1 : 0);
