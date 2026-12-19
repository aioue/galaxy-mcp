// Run gxy in this console (a real window), ignore Ctrl-C here, and write gxy's exit code to a file.
// node wrap.mjs <rc file> <gxy.js> args...
import { spawn } from "node:child_process";
import { writeFileSync } from "node:fs";
const [rc, gxy, ...args] = process.argv.slice(2);
process.on("SIGINT", () => {});
const c = spawn(process.execPath, [gxy, ...args], { stdio: "inherit" });
c.on("exit", (code, sig) => {
  writeFileSync(rc, `exit=${code} signal=${sig}`);
  setTimeout(() => process.exit(0), 3000);
});
