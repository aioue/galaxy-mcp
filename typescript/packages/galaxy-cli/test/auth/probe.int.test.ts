// Throwaway: builds gxy, starts a fake Galaxy and hands both to a shell script (PROBE_SCRIPT).
import { expect, test } from "vitest";
import { execa } from "execa";
import { mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir, userInfo } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { startFakeGalaxy } from "../support/fake-galaxy";

const pkgDir = fileURLToPath(new URL("../..", import.meta.url));
const outDir = join(pkgDir, "node_modules", ".cache", "gxy-probe");

test.skipIf(!process.env.PROBE_SCRIPT)(
  "probe",
  async () => {
    await execa("tsup", [], { cwd: join(pkgDir, "..", "galaxy-ops"), preferLocal: true });
    await execa("tsup", ["--out-dir", outDir], { cwd: pkgDir, preferLocal: true });
    await writeFile(join(outDir, "package.json"), '{"type":"module"}\n');
    const g = await startFakeGalaxy();
    const work = await mkdtemp(join(tmpdir(), "gxy-probe-"));
    const env: Record<string, string> = {};
    for (const [k, v] of Object.entries(process.env)) if (v !== undefined) env[k] = v;
    for (const k of ["GXY_NO_KEYRING", "XDG_CONFIG_HOME", "GXY_CONFIG_DIR"]) Reflect.deleteProperty(env, k);
    Object.assign(env, {
      HOME: userInfo().homedir,
      DBUS_SESSION_BUS_ADDRESS: process.env.PROBE_BUS ?? "",
      GXY: `${process.execPath} ${join(outDir, "gxy.js")}`,
      URL: g.baseUrl,
      TOK_A: g.issueToken({ accessToken: "fake-probe-token-A-0123456789" }),
      TOK_B: g.issueToken({ accessToken: "fake-probe-token-B-0123456789" }),
      WORK: work,
    });
    const r = await execa(
      "bash",
      ["-c", 'bash "$PROBE_SCRIPT" "$PROBE_DESKTOP" > /tmp/gxy-probe.log 2>&1'],
      { env, extendEnv: false, reject: false, timeout: 900_000 },
    );
    await g.close();
    expect(r.exitCode).toBe(0);
  },
  1_000_000,
);
