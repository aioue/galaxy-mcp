// Starts the repo's own fake Galaxy (test/support/fake-galaxy.ts, run under Node's type stripping)
// plus a loopback CONTROL server, and prints one JSON line {"baseUrl": ..., "ctlUrl": ...}.
// Runs until killed (SIGTERM/SIGINT or POST /quit).
//
// Usage: node fake-galaxy-server.mjs [flags] <path to fake-galaxy.ts> [<token:username>...]
//   --approve-on-visit     a GET to <prefix>/oauth/device with a browser-like User-Agent
//                          (Mozilla|Firefox|Chrome|Safari|Edg) approves the oldest pending code
//   --approve-delay S      with --approve-on-visit: approve S seconds after the visit, not at once (default 0). A case that
//                          screenshots the browser the visit opened needs the login to still be waiting then
//   --interval S           poll interval the fake asks for (default 0.01; use 1+ on a real desktop)
//   --expires-in S         lifetime of a user code (default 600)
//   --path-prefix /p       serve Galaxy under a path prefix
//   --no-revocation        metadata without revocation_endpoint
// Every token is obviously fake and is issued to the username after the colon.
//
// Node: type stripping is on by default from 22.18 (so 22.19 needs no flag, it prints an
// ExperimentalWarning on stderr only); older 22.x needs --experimental-strip-types.
// The fake imports `vitest` (afterEach) at top level, so run from a built checkout with devDependencies
// installed; if that import fails, a copy without the vitest lines is used instead.
//
// Control port (127.0.0.1, random port; never reveals device codes or tokens):
//   GET  /pending                    {"pending":["FAKE-0001",...]}   oldest first
//   POST /approve[?code=X][&admin=1][&username=U][&expires_in=S]     first pending when no code
//   POST /deny[?code=X]   POST /expire[?code=X]
//   POST /device-flow?on=0|1
//   POST /metadata-mode?m=ok|not-found|not-json|malformed|wrong-issuer|unavailable
//   POST /version-mode?m=ok|redirect|html
//   POST /fail-token-polls?n=N&status=CODE   the next N token polls answer CODE (default 1 and 503)
//   GET  /requests[?since=N]         [{n,method,path,userAgent,time}] path without query
//   GET  /health   POST /quit
import { createServer } from "node:http";
import { pathToFileURL } from "node:url";
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const flags = { approveOnVisit: false, noRevocation: false, approveDelayS: 0 };
const positional = [];
const argv = process.argv.slice(2);
const opts = {};
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === "--approve-on-visit") flags.approveOnVisit = true;
  else if (a === "--approve-delay") flags.approveDelayS = Number(argv[++i]);
  else if (a === "--no-revocation") opts.revocationEndpoint = false;
  else if (a === "--interval") opts.interval = Number(argv[++i]);
  else if (a === "--expires-in") opts.deviceExpiresIn = Number(argv[++i]);
  else if (a === "--path-prefix") opts.pathPrefix = argv[++i];
  else if (a.startsWith("--")) {
    console.error(`unknown flag ${a}`);
    process.exit(2);
  } else positional.push(a);
}
const [file, ...specs] = positional;
if (!file) {
  console.error("usage: fake-galaxy-server.mjs [flags] <fake-galaxy.ts> [token:user...]");
  process.exit(2);
}

let mod, tmp;
try {
  mod = await import(pathToFileURL(file).href);
} catch (e) {
  // vitest not resolvable (no devDependencies): drop the import and the helper that uses it.
  const src = readFileSync(file, "utf8")
    .replace(/^import \{ afterEach \} from "vitest";\s*$/m, "")
    .replace(/\/\*\*\s*\n \* For a test file that needs fake Galaxies[\s\S]*$/, "");
  tmp = mkdtempSync(join(tmpdir(), "fake-galaxy-"));
  const p = join(tmp, "fake-galaxy.ts");
  writeFileSync(p, src);
  mod = await import(pathToFileURL(p).href);
  console.error(`[fake-galaxy-server] note: used a copy without vitest (${e.code ?? e.message})`);
}
const g = await mod.startFakeGalaxy(opts);
for (const s of specs) {
  const i = s.indexOf(":");
  g.issueToken({ accessToken: s.slice(0, i), username: s.slice(i + 1) });
}

// ---- request log with arrival times, and approve-on-visit -------------------------------------
const times = []; // times[n] = ISO time first seen
const prefix = (opts.pathPrefix ?? "").replace(/\/+$/, "");
const BROWSER_UA = /Mozilla|Firefox|Chrome|Safari|Edg\//i;
let seen = 0;
const scheduled = new Set(); // codes a delayed approve-on-visit is already waiting to approve
function scan() {
  for (; seen < g.requests.length; seen++) {
    times[seen] = new Date().toISOString();
    const r = g.requests[seen];
    const path = new URL(r.url, "http://x").pathname;
    const ua = String(r.headers["user-agent"] ?? "");
    if (
      flags.approveOnVisit &&
      r.method === "GET" &&
      path === `${prefix}/oauth/device` &&
      BROWSER_UA.test(ua)
    ) {
      const code = g.pendingCodes().find((c) => !scheduled.has(c));
      if (code && !(flags.approveDelayS > 0)) g.approve(code);
      else if (code) {
        scheduled.add(code);
        setTimeout(() => {
          try {
            g.approve(code);
          } catch {
            // the code was approved, denied or expired in the meantime
          }
        }, flags.approveDelayS * 1000);
      }
    }
  }
}
setInterval(scan, 25);

// ---- control server ----------------------------------------------------------------------------
const reply = (res, status, body) => {
  res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify(body));
};
const ctl = createServer((req, res) => {
  scan();
  const u = new URL(req.url ?? "/", "http://x");
  const q = u.searchParams;
  const m = req.method;
  const code = () => q.get("code") ?? g.pendingCodes()[0];
  try {
    if (m === "GET" && u.pathname === "/health") return reply(res, 200, { ok: true });
    if (m === "GET" && u.pathname === "/pending")
      return reply(res, 200, { pending: g.pendingCodes() });
    if (m === "GET" && u.pathname === "/requests") {
      const since = Number(q.get("since") ?? 0);
      return reply(
        res,
        200,
        g.requests
          .map((r, n) => ({
            n,
            method: r.method,
            path: new URL(r.url, "http://x").pathname,
            userAgent: String(r.headers["user-agent"] ?? ""),
            time: times[n],
          }))
          .filter((r) => r.n >= since),
      );
    }
    if (m !== "POST") return reply(res, 404, { error: "not found" });
    if (u.pathname === "/approve") {
      const c = code();
      if (!c) return reply(res, 409, { error: "no pending code" });
      const a = {};
      if (q.get("admin") === "1") a.admin = true;
      if (q.get("username")) a.username = q.get("username");
      if (q.get("expires_in")) a.expiresIn = Number(q.get("expires_in"));
      g.approve(c, a);
      return reply(res, 200, { approved: c });
    }
    if (u.pathname === "/deny" || u.pathname === "/expire") {
      const c = code();
      if (!c) return reply(res, 409, { error: "no pending code" });
      (u.pathname === "/deny" ? g.deny : g.expire)(c);
      return reply(res, 200, { [u.pathname.slice(1)]: c });
    }
    if (u.pathname === "/device-flow") {
      g.setDeviceFlow(q.get("on") !== "0");
      return reply(res, 200, { deviceFlow: q.get("on") !== "0" });
    }
    if (u.pathname === "/metadata-mode") {
      const v = q.get("m");
      if (!["ok", "not-found", "not-json", "malformed", "wrong-issuer", "unavailable"].includes(v))
        return reply(res, 400, { error: "bad mode" });
      g.setMetadataMode(v);
      return reply(res, 200, { metadataMode: v });
    }
    if (u.pathname === "/version-mode") {
      const v = q.get("m");
      if (!["ok", "redirect", "html"].includes(v)) return reply(res, 400, { error: "bad mode" });
      g.setVersionMode(v);
      return reply(res, 200, { versionMode: v });
    }
    if (u.pathname === "/fail-token-polls") {
      const n = Number(q.get("n") ?? 1);
      const status = Number(q.get("status") ?? 503);
      g.failTokenPolls(n, { status });
      return reply(res, 200, { failTokenPolls: n, status });
    }
    if (u.pathname === "/quit") {
      reply(res, 200, { bye: true });
      setTimeout(shutdown, 20);
      return;
    }
    return reply(res, 404, { error: "not found" });
  } catch (e) {
    return reply(res, 400, { error: String(e.message ?? e) });
  }
});
await new Promise((r) => ctl.listen(0, "127.0.0.1", r));
const ctlUrl = `http://127.0.0.1:${ctl.address().port}`;

async function shutdown() {
  try {
    await g.close();
  } catch {
    // already closed
  }
  ctl.close();
  if (tmp) rmSync(tmp, { recursive: true, force: true });
  process.exit(0);
}
process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);
console.log(JSON.stringify({ baseUrl: g.baseUrl, ctlUrl }));
setInterval(() => undefined, 1 << 30); // keep the process alive
