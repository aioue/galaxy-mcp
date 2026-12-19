// The keyring module gxy uses, called the way gxy's helper calls it (keyring-child.ts).
import { execSync } from "node:child_process";
const [op, svc, acct, secret] = process.argv.slice(2);
const t0 = Date.now();
const out = { op };
if (process.platform === "win32") {
  try {
    let kl = "";
    try { kl = execSync("klist", { stdio: ["ignore", "pipe", "ignore"] }).toString(); } catch (e) { kl = String(e.stdout ?? ""); }
    out.logon = kl.match(/LogonId is (\S+)/)?.[1] ?? "?";
    out.user = execSync("whoami").toString().trim();
  } catch (e) {
    out.logon = String(e.message);
  }
}
try {
  const { AsyncEntry } = await import("@napi-rs/keyring");
  const e = new AsyncEntry(svc, acct, { linux: { store: "secret-service" } });
  if (op === "set") {
    await e.setPassword(secret);
    out.v = true;
  } else if (op === "get") out.v = (await e.getPassword()) ?? null;
  else out.v = await e.deletePassword();
  out.ok = true;
} catch (err) {
  out.ok = false;
  out.err = String(err?.message ?? err);
}
out.ms = Date.now() - t0;
console.log(JSON.stringify(out));
