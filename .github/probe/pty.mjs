// What a Windows pseudo-console (ConPTY, what Windows Terminal uses) can do for the console cases,
// with no desktop, no focus and no SendKeys.
import pty from "node-pty";
import { execFileSync } from "node:child_process";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
function start(childJs) {
  const p = pty.spawn(process.execPath, ["-e", childJs], { cols: 100, rows: 30, cwd: process.cwd(), env: process.env });
  const s = { p, out: "", chunks: [], exit: null };
  p.onData((d) => { s.out += d; s.chunks.push(d); });
  s.done = new Promise((res) => p.onExit((e) => { s.exit = e.exitCode; res(); }));
  return s;
}
async function waitFor(s, re, ms = 15000) {
  const t = Date.now();
  while (!re.test(s.out)) {
    if (Date.now() - t > ms || s.exit !== null) return false;
    await sleep(50);
  }
  return true;
}
const finish = (s, ms = 8000) => Promise.race([s.done, sleep(ms)]);
const show = (name, s, extra = {}) =>
  console.log(JSON.stringify({ name, exit: s.exit, ...extra, out: s.out.replace(/\x1b/g, "<ESC>").slice(0, 400) }));

const SIG = `process.on('SIGINT',()=>{console.log('GOT SIGINT');process.exit(130)});console.log('waiting');setInterval(()=>{},1000)`;
const RAW = `process.stdin.setRawMode(true);process.on('SIGINT',()=>{console.log('SIGNAL not byte');process.exit(131)});process.stdout.write('Key: ');let b=[];process.stdin.on('data',d=>{for(const c of d){if(c===3){console.log('RAW ctrl-c byte');process.exit(130)}if(c===13){console.log('LEN '+b.length+' HEX '+Buffer.from(b).toString('hex'));process.exit(0)}if(c===127||c===8){b.pop()}else b.push(c)}})`;
const REDRAW = `let n=0;const t=setInterval(()=>{process.stdout.write('\\r\\x1b[2KWaiting (0:0'+(9-n)+')');if(++n>4){clearInterval(t);console.log('\\ndone')}},400)`;

// D10, W5b, W5e shape: cooked input, Ctrl-C typed at the terminal is a signal.
let s = start(SIG);
await waitFor(s, /waiting/);
s.p.write("\x03");
await finish(s);
show("cooked: \\x03 written to the pty", s);

// W5a, W8 shape: a raw no-echo prompt. Typed bytes with a backspace, then Enter; nothing echoed.
s = start(RAW);
await waitFor(s, /Key: /);
s.p.write("secretX\x7fY\r");
await finish(s);
show("raw: typed key with a backspace", s, { echoed: /secret/.test(s.out) });

s = start(RAW);
await waitFor(s, /Key: /);
s.p.write("part\x03");
await finish(s);
show("raw: \\x03 written to the pty", s, { echoed: /part/.test(s.out) });

// W5c shape: the signal path at the raw prompt, AttachConsole + GenerateConsoleCtrlEvent from another process.
const CS = `
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Ctl {
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool FreeConsole();
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool AttachConsole(uint pid);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetConsoleCtrlHandler(IntPtr h, bool add);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool GenerateConsoleCtrlEvent(uint ev, uint grp);
}
'@
[Ctl]::FreeConsole() | Out-Null
$a = [Ctl]::AttachConsole([uint32]$env:PROBE_PID)
[Ctl]::SetConsoleCtrlHandler([IntPtr]::Zero, $true) | Out-Null
$g = [Ctl]::GenerateConsoleCtrlEvent(0, 0)
Start-Sleep -Milliseconds 500
[IO.File]::WriteAllText("$env:TEMP\\ctl.txt", "attach=$a generate=$g")
`;
for (const [name, js] of [["cooked", SIG], ["raw", RAW]]) {
  s = start(js);
  await waitFor(s, /waiting|Key: /);
  try {
    execFileSync("powershell", ["-NoProfile", "-NonInteractive", "-EncodedCommand", Buffer.from(CS, "utf16le").toString("base64")], {
      env: { ...process.env, PROBE_PID: String(s.p.pid) }, stdio: "ignore", timeout: 60000,
    });
  } catch (e) { console.log("helper: " + e.message); }
  await finish(s);
  show(`${name}: GenerateConsoleCtrlEvent from a helper`, s);
}

// GO4 shape: a line redrawn in place. How many frames does the reader see?
s = start(REDRAW);
await finish(s, 6000);
const frames = [...s.out.matchAll(/Waiting \(0:0(\d)\)/g)].map((m) => m[1]);
show("redraw", s, { frames, chunks: s.chunks.length });
process.exit(0);
