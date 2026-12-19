// Drive a command on a Windows pseudo console (ConPTY, through node-pty): no window, no focus.
// node drive.mjs '<json>'  with {cmd, args, env?, unsetEnv?, steps: [{wait: regex} | {send: str} |
// {sleep: ms} | {post: url}], timeout?}. Prints one JSON line: exit, elapsed, out (escaped), and
// the distinct countdown frames seen.
import { createRequire } from "node:module";
const require = createRequire("C:/probe/package.json");
const pty = require("node-pty");

const spec = JSON.parse(process.argv[2]);
const env = { ...process.env, ...(spec.env ?? {}) };
for (const k of spec.unsetEnv ?? []) delete env[k];
const t0 = Date.now();
const p = pty.spawn(spec.cmd, spec.args ?? [], { name: "xterm-256color", cols: 120, rows: 30, cwd: "C:/probe", env });
let out = "";
let exited = null;
p.onData((d) => (out += d));
p.onExit((e) => (exited = e));
const log = [];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const deadline = t0 + (spec.timeout ?? 60) * 1000;
for (const s of spec.steps ?? []) {
  if (exited) break;
  if (s.wait) {
    const rx = new RegExp(s.wait);
    while (!rx.test(out) && !exited && Date.now() < deadline) await sleep(50);
    log.push(`wait ${s.wait}: ${rx.test(out)} at ${Date.now() - t0} ms`);
  } else if (s.send !== undefined) {
    p.write(s.send);
    log.push(`sent ${JSON.stringify(s.send)} at ${Date.now() - t0} ms`);
  } else if (s.sleep) await sleep(s.sleep);
  else if (s.post) {
    const r = await fetch(s.post, { method: "POST" });
    log.push(`post ${s.post}: ${r.status} at ${Date.now() - t0} ms`);
  }
}
while (!exited && Date.now() < deadline) await sleep(50);
if (!exited) {
  log.push("TIMEOUT: killed");
  p.kill();
  await sleep(500);
}
await sleep(300);
const plain = out.replace(/\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07/g, "");
const frames = [...new Set([...out.matchAll(/expires in (\d+:\d\d)/g)].map((m) => m[1]))];
console.log(
  JSON.stringify({
    exit: exited?.exitCode ?? null,
    elapsed: (Date.now() - t0) / 1000,
    log,
    frames,
    plain: plain.slice(-1500),
    raw: out.slice(0, 600).replace(/\x1b/g, "<ESC>"),
  }),
);
process.exit(0);
