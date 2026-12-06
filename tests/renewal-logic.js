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
    _renewSeen: {}, _renewAsked: {}, _pendingPoll: {}, calls,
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
  JSON.stringify(w.renewalFields(undefined)) === JSON.stringify({ enrolled: false, disabled: false, pending: null, lastOutcome: null, retryAfter: null, chainEndPending: false }));
check("empty lastOutcome in status normalizes to null",
  w.renewalFields({ enrolled: true, lastOutcome: "", retryAfter: "" }).lastOutcome === null);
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

// Disabled server: never --auto, even while enrolled and expiring; still
// resumes a pending request at start-up and polls it until settled.
w = widget(true);
w.considerRenewals([server({ state: "warning" }, { enrolled: true, disabled: true })], NOW);
w.considerRenewals([server({ expired: true, state: "expired", expiresAt: "2026-12-06T10:00:00Z" }, { enrolled: true, disabled: true })], NOW);
check("disabled server: never runs --auto", w.calls.length === 0, w.calls.join("; "));

// Bounded renewal-poll (whoami) after a --wait run ends 69/75 with pending set.
w = widget(true, { servers: { "https://vl.example.com": { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", at: NOW / 1000, finishedAtMs: NOW, hadPending: true } } } });
w._renewSeen["https://vl.example.com"] = true;
const pendingRow = [server({ state: "warning" }, { enrolled: true, pending: PENDING })];
w.considerRenewals(pendingRow, NOW + 1000);
w.considerRenewals(pendingRow, NOW + 30000);
check("after 69/75: waits ~60s before first renewal-poll", w.calls.length === 0, w.calls.join("; "));
w.considerRenewals(pendingRow, NOW + 60000);
check("at 60s: fires renewal-poll (not renew-remote)", w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));
w.considerRenewals(pendingRow, NOW + 120000);
check("backoff: no second poll after 60s (waits 120s)", w.calls.length === 1, w.calls.join("; "));
w.considerRenewals(pendingRow, NOW + 180000);
check("at +180s (120s gap): second renewal-poll", w.calls.length === 2 && w.calls[1] === "renewal-poll https://vl.example.com", w.calls.join("; "));
// Pending clears -> stops polling.
w.considerRenewals([server({ state: "ok", credentialId: "crd_2" }, { enrolled: true, pending: null })], NOW + 600000);
check("when pending clears: stops polling", w.calls.length === 2 && !w._pendingPoll["https://vl.example.com"], w.calls.join("; "));

// Request expires -> one final settle poll, then stops completely.
w = widget(true);
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW + 60000);
w.considerRenewals(pendingRow, Date.parse(PENDING.expiresAt) + 1000);
const beforeStop = w.calls.length;
w.considerRenewals(pendingRow, Date.parse(PENDING.expiresAt) + 600000);
w.considerRenewals(pendingRow, Date.parse(PENDING.expiresAt) + 1200000);
check("past request expiry: one final settle poll, then stops",
  beforeStop >= 1 && w.calls.length === beforeStop, "calls=" + w.calls.length + " before=" + beforeStop);

// Server removed -> stops polling and drops poll state.
w = widget(true);
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW);
w.considerRenewals([], NOW + 120000);
check("server removed: stops polling and clears state", w.calls.length === 0 && !w._pendingPoll["https://vl.example.com"], w.calls.join("; "));

// Disabled server with pending request still runs bounded renewal-poll (never --auto).
w = widget(true);
w._renewSeen["https://vl.example.com"] = true;
const disabledPending = [server({ state: "warning" }, { enrolled: true, disabled: true, pending: PENDING })];
w.considerRenewals(disabledPending, NOW);
w.considerRenewals(disabledPending, NOW + 60000);
check("disabled server with pending: runs renewal-poll so it settles",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// Active --wait run: does not run renewal-poll alongside it.
w = widget(true, { servers: { "https://vl.example.com": { run: { kind: "renew", pid: 42 } } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW);
w.considerRenewals(pendingRow, NOW + 120000);
check("while --wait is active: no renewal-poll", w.calls.length === 0, w.calls.join("; "));

// ---- Panel.qml: the row's last answer, disabled toggle, ask-on-phone, and switch note.
const panel = { nowMs: NOW, Qt: { formatTime: () => "12:00", formatDate: () => "Dec 6" } };
vm.createContext(panel);
vm.runInContext(["outcomeWords", "clockText", "renewalLine", "switchLine", "canAskRemote", "switchEnabled", "switchOn"].map((n) => fn("Panel.qml", n)).join("\n"), panel);
const row = (rr, over) => Object.assign({ credentialId: "crd_1", state: "warning", expired: false, remoteRenewal: widget(true).renewalFields(rr) }, over || {});
const at = NOW / 1000 - 60;
const finMs = NOW - 60000;
check("no answer: nothing", panel.renewalLine(row(ON), {}, false, NOW) === "");
check("the journal's denial, in plain words", panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), {}, false, NOW) === "Denied on the other device");
check("with the helper's words when it saw that answer",
  panel.renewalLine(row({ enrolled: true, lastOutcome: "refused" }), { result: { kind: "renew", outcome: "refused", credentialId: "crd_1", text: "Refused: blocked by the server's admin", at } }, false, NOW)
    === "Refused: blocked by the server's admin");
check("another credential's answer is not shown",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", credentialId: "crd_0", text: "Server unreachable; the request is kept", at } }, false, NOW) === "");
check("a recent answer the journal does not keep (unreachable, no pending)",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs } }, false, NOW)
    === "Server unreachable; the request is kept");
check("nothing while a request waits (active --wait)", panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), {}, true, NOW) === "");
check("69/75 explanation shows under waiting row once --wait ends",
  panel.renewalLine(row({ enrolled: true, pending: PENDING }), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs, hadPending: true } }, false, NOW)
    === "Server unreachable; the request is kept");
check("stale 69 explanation is NOT pruned by a status read started before the run finished",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs, hadPending: true } }, false, finMs - 500)
    === "Server unreachable; the request is kept");
check("stale 69 explanation IS pruned by a status read started after the run finished",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs, hadPending: true } }, false, finMs + 500)
    === "");
check("stale 75 explanation IS pruned only by a status read started after the run finished",
  panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "pending", code: 75, credentialId: "crd_1", text: "Still waiting for approval; the request stays open", at, finishedAtMs: finMs, hadPending: true } }, false, finMs - 1)
    === "Still waiting for approval; the request stays open"
  && panel.renewalLine(row(ON), { result: { kind: "renew", outcome: "pending", code: 75, credentialId: "crd_1", text: "Still waiting for approval; the request stays open", at, finishedAtMs: finMs, hadPending: true } }, false, finMs + 1)
    === "");
check("--cancel outcome none is never shown as an error",
  panel.renewalLine(row(ON), { result: { kind: "cancel", outcome: "none", code: 0, credentialId: "crd_1", text: "No request was waiting", at } }, false, NOW) === "");
check("disabled + lastOutcome refused shows the disabled wording, not generic Refused",
  panel.renewalLine(row({ enrolled: true, disabled: true, lastOutcome: "refused" }), {}, false, NOW) === "Turned off for this session. Sign in again to turn it on.");
for (const [o, words] of [["expired", "The request expired before anyone answered"], ["cancelled", "Request cancelled"],
  ["lapsed", "The approved session expired unused; sign in again"], ["chain-ended", "Remote renewal ended; sign in again"],
  ["sign-in-again", "Cannot renew remotely any more; sign in again"]]) {
  check("lastOutcome " + o, panel.renewalLine(row({ enrolled: true, lastOutcome: o }), {}, false, NOW) === words);
}
check("a failed enable shows under the switch",
  panel.switchLine(row({}), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Blocked by the server's admin", at } }) === "Blocked by the server's admin");
check("a successful one does not",
  panel.switchLine(row(ON), { result: { kind: "enable", code: 0, credentialId: "crd_1", text: "Remote renewal is on", at } }) === "");
check("disabled server: toggle is off and disabled, note says sign in again, ask on phone hidden",
  panel.switchOn(row({ enrolled: true, disabled: true }), false) === false
  && panel.switchEnabled(row({ enrolled: true, disabled: true })) === false
  && panel.switchLine(row({ enrolled: true, disabled: true }), {}) === "Turned off for this session. Sign in again to turn it on."
  && panel.canAskRemote(row({ enrolled: true, disabled: true }), false, false) === false
  && panel.canAskRemote(row({ enrolled: true, disabled: false }), false, false) === true);
check("enable refusal (rule disabled) is tied to its credential and dropped on a fresh sign-in",
  panel.switchLine(row({ enrolled: false }, { credentialId: "crd_1" }), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Turned off for this session. Sign in again to turn it on.", at } })
    === "Turned off for this session. Sign in again to turn it on."
  && panel.switchLine(row({ enrolled: false }, { credentialId: "crd_2" }), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Turned off for this session. Sign in again to turn it on.", at } })
    === "");

process.exit(failed ? 1 : 0);
