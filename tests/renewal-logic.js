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

// ---- BarWidget.qml: considerRenewals, renewalFields, renewalOf, mergeProbeResults, parse.
function widget(capable, info) {
  const calls = [];
  const ctx = {
    remoteRenewalCapable: capable, menuHelper: "H", renewalInfo: info || null,
    statusStartedMs: 0, _appliedRead: 0, showLocalhost: false, notifyExpiry: false,
    servers: [], sessionState: "unavailable", errorDetail: "", verifyError: "",
    _notified: {}, _renewSeen: {}, _renewAsked: {}, _pendingPoll: {}, _seenPending: {}, calls,
    isLocalhost: (u) => /^[a-z]+:\/\/(localhost|127\.)/.test(String(u || "")),
    pluginUpdated: false,
    Quickshell: { execDetached: (argv) => calls.push(argv.slice(1).join(" ")) },
  };
  ctx.root = ctx;
  vm.createContext(ctx);
  vm.runInContext(["syncMenuArgs", "loggedOutServers", "classify", "shortHost", "remainingText", "renewalFields", "renewalOf", "requestIdOf", "waitEndedOf", "actionInFlight", "seenPendingOf", "considerRenewals", "mergeProbeResults", "parse"].map((n) => fn("BarWidget.qml", n)).join("\n"), ctx);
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
const stored = ["https://one.example.com", "https://two.example.com", "http://localhost:8080"];
w.notifyExpiry = true;
w.parse(JSON.stringify({ servers: [{ server: stored[0], expired: false }] }), NOW, false, 1);
check("only missing visible servers are dimmed alongside a healthy session",
  w.sessionState === "ok" && w.loggedOutServers(stored).join() === stored[1]);
w.parse('{"servers":[]}', NOW + 1, false, 2);
check("remembered rows do not count as sessions or send notifications",
  w.sessionState === "none" && w.loggedOutServers(stored).length === 2 &&
  w.calls.length === 2 && w.calls[1] === "sync-menu");
check("the widget passes the poll start time with observed addresses",
  w.calls[0] === 'sync-menu --seen ["' + stored[0] + '"] --seen-at ' + NOW);
w.showLocalhost = true;
check("remembered localhost follows the setting", w.loggedOutServers(stored).length === 3);
w = widget(true);
check("a missing remoteRenewal means the defaults",
  JSON.stringify(w.renewalFields(undefined)) === JSON.stringify({ enrolled: false, disabled: false, pending: null, lastOutcome: null, retryAfter: null, chainEndPending: false, canAsk: null }));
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

// Start-up with disabled server + pending: routes through renewal-poll (whoami), never --resume.
w = widget(true);
w.considerRenewals([server({ state: "warning" }, { enrolled: true, disabled: true, pending: PENDING })], NOW);
check("start-up on disabled server with pending: dispatches renewal-poll, never --resume",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// Start-up with previous 69/75 result + pending: routes through renewal-poll, never --resume.
w = widget(true, { servers: { "https://vl.example.com": { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", at: (NOW - 90000) / 1000, finishedAtMs: NOW - 90000, hadPending: true } } } });
w.considerRenewals([server({ state: "warning" }, { enrolled: true, pending: PENDING })], NOW);
check("start-up after previous 69/75 with pending: dispatches renewal-poll, never --resume",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// Start-up with previous 69/75 result for rr_1, and NEW request rr_2 pending:
// old waitEnded does NOT apply to rr_2, so start-up dispatches --resume.
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: { req: "rr_1", url: PENDING.url, expiresAt: PENDING.expiresAt, code: 69, outcome: "unreachable", credentialId: "crd_1", at: (NOW - 90000) / 1000, finishedAtMs: NOW - 90000 } } } });
const PENDING_NEW = { requestedAt: "2026-12-06T12:00:00Z", expiresAt: "2026-12-06T12:10:00Z", url: "https://vl.example.com/me/renewals/rr_2" };
w.considerRenewals([server({ state: "warning" }, { enrolled: true, pending: PENDING_NEW })], NOW);
check("start-up with waitEnded.req=rr_1 and rr_2 pending: dispatches --resume for rr_2",
  w.calls.length === 1 && w.calls[0] === "renew-remote https://vl.example.com --resume", w.calls.join("; "));

// Request expires -> counted done only once helper records a poll that STARTED at or after expiresAt
// (pollStartedAtMs >= expiresAt); a poll started BEFORE expiresAt that returns pending after expiry
// does NOT consume the final settle attempt; bounded retries with backoff when lock was busy.
const W69 = { req: "rr_1", url: PENDING.url, expiresAt: PENDING.expiresAt, code: 69, outcome: "unreachable", text: "Server unreachable; the request is kept", credentialId: "crd_1", at: NOW / 1000, finishedAtMs: NOW };
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69 } } });
w._renewSeen["https://vl.example.com"] = true;
const expMs = Date.parse(PENDING.expiresAt);
// Poll started BEFORE expiry (expMs - 500) returned pending after expiry: must NOT consume final attempt.
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: W69, pollStartedAtMs: expMs - 500, pollReq: "rr_1" } } };
w.considerRenewals(pendingRow, expMs + 1000);
check("poll started before expiry crossing boundary does NOT consume final settle attempt",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));
// Helper lock was busy (pollStartedAtMs still < expMs): retries after backoff, capped at 3.
w.considerRenewals(pendingRow, expMs + 30000);
check("expiry busy retry waits for backoff", w.calls.length === 1, w.calls.join("; "));
w.considerRenewals(pendingRow, expMs + 61000);
check("expiry busy retry #2 fires after 60s when pollStartedAtMs < expiresAt", w.calls.length === 2, w.calls.join("; "));
w.considerRenewals(pendingRow, expMs + 181000);
check("expiry busy retry #3 fires after 120s", w.calls.length === 3, w.calls.join("; "));
w.considerRenewals(pendingRow, expMs + 600000);
w.considerRenewals(pendingRow, expMs + 1200000);
check("expiry busy retries are bounded (stops after 3)", w.calls.length === 3, w.calls.join("; "));

// Clamping scheduled nextAt to expiresAt - 5 s (initial, backoff, and after a failed action).
// 1. Initial: wait returns 69 with 30 s left -> must dispatch at expiresAt - 5 s, not 60 s later.
const shortExpMs = NOW + 30000;
const SHORT_PENDING = { requestedAt: "2026-12-06T12:00:00Z", expiresAt: new Date(shortExpMs).toISOString(), url: "https://vl.example.com/me/renewals/rr_short" };
const shortRow = [server({ state: "warning" }, { enrolled: true, pending: SHORT_PENDING })];
const W69_SHORT = { req: "rr_short", url: SHORT_PENDING.url, expiresAt: SHORT_PENDING.expiresAt, code: 69, outcome: "unreachable", credentialId: "crd_1", at: NOW / 1000, finishedAtMs: NOW };
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69_SHORT } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(shortRow, NOW + 1000, NOW + 1000);
w.considerRenewals(shortRow, shortExpMs - 6000, shortExpMs - 6000);
check("30 s left after 69: waits until expiresAt - 5 s", w.calls.length === 0, w.calls.join("; "));
w.considerRenewals(shortRow, shortExpMs - 5000, shortExpMs - 5000);
check("30 s left after 69: dispatches renewal-poll at expiresAt - 5 s",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));
w.considerRenewals(shortRow, shortExpMs - 2000, shortExpMs - 2000);
check("after pre-expiry poll at expiresAt - 5 s: does not spam before expiresAt",
  w.calls.length === 1, w.calls.join("; "));

// 2. Backoff: first poll at +60 s with 150 s total (next backoff +120 s = +180 s > expiresAt - 5 s) -> clamped to expiresAt - 5 s.
const medExpMs = NOW + 150000;
const MED_PENDING = { requestedAt: "2026-12-06T12:00:00Z", expiresAt: new Date(medExpMs).toISOString(), url: "https://vl.example.com/me/renewals/rr_med" };
const medRow = [server({ state: "warning" }, { enrolled: true, pending: MED_PENDING })];
const W69_MED = { req: "rr_med", url: MED_PENDING.url, expiresAt: MED_PENDING.expiresAt, code: 69, outcome: "unreachable", credentialId: "crd_1", at: NOW / 1000, finishedAtMs: NOW };
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69_MED } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(medRow, NOW + 60000, NOW + 60000);
w.considerRenewals(medRow, medExpMs - 5000, medExpMs - 5000);
check("backoff clamped to expiresAt - 5 s: dispatches second renewal-poll before expiry",
  w.calls.length === 2 && w.calls[1] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// 3. Failed action (Cancel 69 with 30 s left): must not push nextAt past expiresAt - 5 s.
const actExpMs = NOW + 40000;
const ACT_PENDING = { requestedAt: "2026-12-06T12:00:00Z", expiresAt: new Date(actExpMs).toISOString(), url: "https://vl.example.com/me/renewals/rr_act" };
const actRow = [server({ state: "warning" }, { enrolled: true, pending: ACT_PENDING })];
const W69_ACT = { req: "rr_act", url: ACT_PENDING.url, expiresAt: ACT_PENDING.expiresAt, code: 69, outcome: "unreachable", credentialId: "crd_1", at: NOW / 1000, finishedAtMs: NOW };
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69_ACT } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(actRow, NOW + 1000, NOW + 1000);
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: Object.assign({}, W69_ACT, { finishedAtMs: NOW + 10000 }) } } };
w.considerRenewals(actRow, NOW + 11000, NOW + 11000);
w.considerRenewals(actRow, actExpMs - 5000, actExpMs - 5000);
check("failed action (Cancel 69) does not push nextAt past expiresAt - 5 s",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// Once helper took the lock and started a poll at or after expiresAt (pollStartedAtMs >= expiresAt): stops immediately.
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69 } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, expMs + 1000);
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: W69, pollStartedAtMs: expMs + 1000, pollReq: "rr_1" } } };
w.considerRenewals(pendingRow, expMs + 120000);
w.considerRenewals(pendingRow, expMs + 600000);
check("past request expiry with pollStartedAtMs >= expiresAt: stops immediately after 1 attempt",
  w.calls.length === 1, w.calls.join("; "));

// Server removed -> stops polling and drops poll state.
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69 } } });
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

// Active --wait, poll, or disable/cancel action: tick SKIPS without tearing down schedule.
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69, run: { kind: "renew", pid: 42 } } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW);
w.considerRenewals(pendingRow, NOW + 120000);
check("while --wait is active: no renewal-poll", w.calls.length === 0, w.calls.join("; "));
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69, run: { kind: "poll", pid: 43 } } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW);
w.considerRenewals(pendingRow, NOW + 120000);
check("while a poll is active: no second renewal-poll", w.calls.length === 0, w.calls.join("; "));

// Design rule tests:
// 1. Stale delayed status read (pending: null, started BEFORE waitEnded) does NOT tear down schedule;
//    next fresh read with pending set fires renewal-poll (whoami).
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69 } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW + 1000, NOW + 500);
// Stale delayed status read (started at NOW - 500 < W69.finishedAtMs) arrives with pending: null.
w.considerRenewals([server({ state: "warning" }, { enrolled: true, pending: null })], NOW + 30000, NOW - 500);
check("stale delayed status read does NOT tear down the schedule", !!w._pendingPoll["https://vl.example.com"] && w.calls.length === 0, JSON.stringify(w._pendingPoll));
// Next fresh read at NOW + 60000 fires renewal-poll.
w.considerRenewals(pendingRow, NOW + 60000, NOW + 60000);
check("after stale delayed read, fresh read still dispatches renewal-poll",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// 2. Cancel returning 69 with request still pending, then level-triggered resume settles it;
//    new request id resets the schedule.
w = widget(true, { servers: { "https://vl.example.com": { busy: { kind: "cancel", pid: 99 }, waitEnded: W69 } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW + 60000, NOW + 60000);
check("while Cancel runs: tick skips without tearing down schedule", w.calls.length === 0 && !!w._pendingPoll["https://vl.example.com"]);
const cancel69 = Object.assign({}, W69, { finishedAtMs: NOW + 61000 });
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: cancel69, result: { kind: "cancel", code: 69, outcome: "unreachable", credentialId: "crd_1", at: (NOW + 61000) / 1000, finishedAtMs: NOW + 61000 } } } };
w.considerRenewals(pendingRow, NOW + 121000, NOW + 121000);
check("after Cancel returns 69 with pending kept: level-triggered resume fires renewal-poll",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));
const PENDING2 = { requestedAt: "2026-12-06T12:05:00Z", expiresAt: "2026-12-06T12:15:00Z", url: "https://vl.example.com/me/renewals/rr_2" };
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: Object.assign({}, W69, { req: "rr_2", url: PENDING2.url, finishedAtMs: NOW + 122000 }) } } };
w.considerRenewals([server({ state: "warning" }, { enrolled: true, pending: PENDING2 })], NOW + 122500, NOW + 122500);
check("schedule resets when request id changes (rr_1 -> rr_2)",
  w._pendingPoll["https://vl.example.com"] && w._pendingPoll["https://vl.example.com"].reqId === "rr_2" && w._pendingPoll["https://vl.example.com"].attempts === 0,
  JSON.stringify(w._pendingPoll));

// 3. Disable failing (69) during a tick: tick skips while busy without tearing down schedule;
//    after disable fails (overwriting .result with kind=disable, keeping waitEnded), next tick still fires renewal-poll.
w = widget(true, { servers: { "https://vl.example.com": { waitEnded: W69, busy: { kind: "disable", pid: 77 } } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW + 60000, NOW + 60000);
check("while Disable runs during a tick: tick skips without tearing down schedule", w.calls.length === 0 && !!w._pendingPoll["https://vl.example.com"]);
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: W69, result: { kind: "disable", code: 69, outcome: "error", credentialId: "crd_1", text: "Server unreachable; remote renewal is unchanged", at: (NOW + 61000) / 1000 } } } };
w.considerRenewals(pendingRow, NOW + 62000, NOW + 62000);
check("after Disable fails (69): next tick still fires renewal-poll",
  w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com", w.calls.join("; "));

// 4. Remembering pending (req + url) seen during --wait so 69 with null URL keeps link,
//    then denial recorded elsewhere clears Waiting and shows denied.
w = widget(true, { servers: { "https://vl.example.com": { run: { kind: "renew", pid: 42, url: PENDING.url, expiresAt: PENDING.expiresAt } } } });
w._renewSeen["https://vl.example.com"] = true;
w.considerRenewals(pendingRow, NOW, NOW);
check("remembers pending (req + url) seen during --wait",
  w.seenPendingOf("https://vl.example.com") && w.seenPendingOf("https://vl.example.com").url === PENDING.url);
const nullUrlRow = [server({ state: "warning" }, { enrolled: true, pending: { requestedAt: PENDING.requestedAt, expiresAt: PENDING.expiresAt, url: null } })];
w.renewalInfo = { servers: { "https://vl.example.com": { waitEnded: Object.assign({}, W69, { url: null }) } } };
w.considerRenewals(nullUrlRow, NOW + 60000, NOW + 60000);
check("69 with null URL fills remembered URL on pending and still schedules renewal-poll",
  nullUrlRow[0].remoteRenewal.pending.url === PENDING.url && w.calls.length === 1 && w.calls[0] === "renewal-poll https://vl.example.com",
  JSON.stringify(nullUrlRow[0].remoteRenewal.pending) + " calls=" + w.calls.join("; "));

// Exercise parse() in BOTH completion orders when Verify (started first, t=1000)
// overlaps a newer offline status read (started second, t=1500).
const verifyDoc = JSON.stringify({
  version: 1,
  servers: [
    { server: "https://vl.example.com", credentialId: "crd_1", expired: false, expiring: false, expiresAt: "2099-01-01T00:00:00Z", remoteRenewal: { enrolled: true, pending: PENDING }, probe: { state: "valid" } },
    { server: "https://two.example.com", credentialId: "crd_old", expired: false, expiring: false, expiresAt: "2099-01-01T00:00:00Z", probe: { state: "invalid", detail: "revoked" } },
  ],
});
const offlineDoc = JSON.stringify({
  version: 1,
  servers: [
    { server: "https://vl.example.com", credentialId: "crd_1", expired: false, expiring: false, expiresAt: "2099-01-01T00:00:00Z", remoteRenewal: { enrolled: true, disabled: true, pending: null } },
    { server: "https://two.example.com", credentialId: "crd_new", expired: false, expiring: false, expiresAt: "2099-01-01T00:00:00Z" },
  ],
});
// Two commands can start in the same millisecond.
w = widget(false);
w.parse('{"servers":[]}', 1000, false, 2);
w.parse(verifyDoc, 1000, true, 1);
check("a late Verify after logout cannot restore sessions or queue another sync",
  w.servers.length === 0 && w.sessionState === "none" && w.calls.length === 1);
w = widget(false);
w.parse('{}', 1500, false, 2);
w.parse(verifyDoc, 1000, true, 1);
check("an incomplete status keeps the panel unavailable even after a late Verify",
  w.sessionState === "unavailable" && w.servers.length === 0);
// Order A: newer offline read completes first, older Verify completes second.
w = widget(false);
w.parse(offlineDoc, 1500, false, 2);
w.parse(verifyDoc, 1000, true, 1);
check("parse() order A (offline first, Verify second): keeps newer renewal snapshot and merges probe on matching server+credential",
  w.statusStartedMs === 1500
  && w.servers[0].probe && w.servers[0].probe.state === "valid"
  && w.servers[0].remoteRenewal.disabled === true && w.servers[0].remoteRenewal.pending === null
  && w.servers[1].probe === undefined,
  JSON.stringify(w.servers));
// Order B: older Verify completes first, newer offline read completes second.
w = widget(false);
w.parse(verifyDoc, 1000, true, 1);
w.parse(offlineDoc, 1500, false, 2);
check("parse() order B (Verify first, newer offline second): keeps probe on matching server+credential and applies newer renewal snapshot",
  w.statusStartedMs === 1500
  && w.servers[0].probe && w.servers[0].probe.state === "valid"
  && w.servers[0].remoteRenewal.disabled === true && w.servers[0].remoteRenewal.pending === null
  && w.servers[1].probe === undefined,
  JSON.stringify(w.servers));

// ---- Panel.qml: the row's last answer, disabled toggle, ask-on-phone, and switch note.
const panel = { nowMs: NOW, Qt: { formatTime: () => "12:00", formatDate: () => "Dec 6" } };
vm.createContext(panel);
vm.runInContext(["outcomeWords", "clockText", "effectivePending", "renewalLine", "switchLine", "canAskRemote", "switchRowVisible", "switchEnabled", "switchOn"].map((n) => fn("Panel.qml", n)).join("\n"), panel);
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
check("69/75 explanation shows under waiting row once --wait ends (matching request id only)",
  panel.renewalLine(row({ enrolled: true, pending: PENDING }), { waitEnded: { req: "rr_1", code: 69, outcome: "unreachable", credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs } }, false, NOW)
    === "Server unreachable; the request is kept"
  && panel.renewalLine(row({ enrolled: true, pending: PENDING_NEW }), { waitEnded: { req: "rr_1", code: 69, outcome: "unreachable", credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs } }, false, NOW)
    === "");
check("older snapshot's lastOutcome does NOT hide a newer same-credential 69/75 explanation",
  panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs, hadPending: true } }, false, finMs - 500)
    === "Server unreachable; the request is kept"
  && panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), { result: { kind: "renew", outcome: "pending", code: 75, credentialId: "crd_1", text: "Still waiting for approval; the request stays open", at, finishedAtMs: finMs, hadPending: true } }, false, finMs - 500)
    === "Still waiting for approval; the request stays open"
  && panel.renewalLine(row({ enrolled: true, lastOutcome: "denied" }), { result: { kind: "renew", outcome: "unreachable", code: 69, credentialId: "crd_1", text: "Server unreachable; the request is kept", at, finishedAtMs: finMs, hadPending: true } }, false, finMs + 500)
    === "Denied on the other device");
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
check("ask on phone stays, however long ago the session ended, until the server says it can no longer ask",
  [undefined, true, false].map((canAsk) => panel.canAskRemote(row({ enrolled: true, canAsk }, { expired: true, state: "expired" }), false, false)).join() === "true,true,false"
  && panel.canAskRemote(row({ enrolled: true, canAsk: false, lastOutcome: "denied" }), false, false) === false);
check("expired disabled server keeps the disabled switch row and sign-in note (toggle unavailable)",
  panel.switchRowVisible(row({ enrolled: true, disabled: true }, { expired: true, state: "expired" })) === true
  && panel.switchEnabled(row({ enrolled: true, disabled: true }, { expired: true, state: "expired" })) === false
  && panel.switchOn(row({ enrolled: true, disabled: true }, { expired: true, state: "expired" }), false) === false
  && panel.switchLine(row({ enrolled: true, disabled: true }, { expired: true, state: "expired" }), {}) === "Turned off for this session. Sign in again to turn it on."
  && panel.switchRowVisible(row({ enrolled: true, disabled: false }, { expired: true, state: "expired" })) === false);
check("enable refusal (rule disabled) is tied to its credential and dropped on a fresh sign-in",
  panel.switchLine(row({ enrolled: false }, { credentialId: "crd_1" }), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Turned off for this session. Sign in again to turn it on.", at } })
    === "Turned off for this session. Sign in again to turn it on."
  && panel.switchLine(row({ enrolled: false }, { credentialId: "crd_2" }), { result: { kind: "enable", code: 79, credentialId: "crd_1", text: "Turned off for this session. Sign in again to turn it on.", at } })
    === "");
// 69 with a null URL still shows Waiting with its remembered link; then a denial
// recorded elsewhere (fresh status read with pending: null, lastOutcome: denied) shows denied.
const seenMem = { req: "rr_1", url: PENDING.url, expiresAt: PENDING.expiresAt, credentialId: "crd_1" };
const recNullUrl69 = { waitEnded: { req: "rr_1", url: null, expiresAt: PENDING.expiresAt, code: 69, outcome: "unreachable", text: "Server unreachable; the request is kept", credentialId: "crd_1", at, finishedAtMs: finMs } };
const epNull = panel.effectivePending(row({ enrolled: true, pending: { requestedAt: PENDING.requestedAt, expiresAt: PENDING.expiresAt, url: null } }), recNullUrl69, seenMem, NOW);
const epDeniedElsewhere = panel.effectivePending(row({ enrolled: true, pending: null, lastOutcome: "denied" }), recNullUrl69, seenMem, finMs + 500);
check("69 with null URL keeps Waiting + link from remembered pending, then denial elsewhere clears Waiting and shows denied",
  epNull && epNull.url === PENDING.url
  && epDeniedElsewhere === null
  && panel.renewalLine(row({ enrolled: true, pending: null, lastOutcome: "denied" }), recNullUrl69, false, finMs + 500) === "Denied on the other device");

process.exit(failed ? 1 : 0);
