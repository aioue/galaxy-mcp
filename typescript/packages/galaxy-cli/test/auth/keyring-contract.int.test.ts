/**
 * The keyring contract: the built binary against the operating system's real credential store
 * (Secret Service, Credential Manager, Keychain), where every other test uses a fake or turns
 * the keyring off. It runs only when `GXY_KEYRING_CONTRACT=1`, on a machine whose keyring is
 * there to be written to: a CI runner, never a developer's own session by accident.
 *
 * `safe-env.ts` clears `DBUS_SESSION_BUS_ADDRESS` and points HOME at a temp directory in every
 * test file, so the session bus comes in as `GXY_KEYRING_CONTRACT_BUS` and the real home from
 * `os.userInfo()`. The config directory is still a temp directory: only the keyring is real.
 * Every test logs in to its own fake Galaxy, whose port makes the entry's name (`gxy:<url>`)
 * its own, and removes what it stored.
 */
import { afterAll, beforeAll, describe, expect, test as base } from "vitest";
import { execa } from "execa";
import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir, userInfo } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { startFakeGalaxy, type FakeGalaxy } from "../support/fake-galaxy";

const ON = process.env.GXY_KEYRING_CONTRACT === "1";
const LOCK = ON && process.platform === "linux" && process.env.GXY_KEYRING_CONTRACT_LOCK === "1";
const BUS = process.env.GXY_KEYRING_CONTRACT_BUS;
const LOGIN_COLLECTION = "/org/freedesktop/secrets/collection/login";

const pkgDir = fileURLToPath(new URL("../..", import.meta.url));
const outDir = join(pkgDir, "node_modules", ".cache", "gxy-keyring-contract");
const gxy = join(outDir, "gxy.js");

interface Ran {
  exitCode: number | undefined;
  stdout: string;
  stderr: string;
  ms: number;
}

/** What the run saw, for the job log: the point of the first runs is to learn what a runner does. */
const seen: Record<string, unknown>[] = [];
const note = (what: string, r: Ran | Record<string, unknown>) => seen.push({ what, ...r });

const test = base.extend<{
  configDir: string;
  env: Record<string, string>;
  galaxy: FakeGalaxy;
  run: (args: string[], opts?: { input?: string; env?: Record<string, string> }) => Promise<Ran>;
  tool: (cmd: string, args: string[], input?: string) => Promise<Ran>;
}>({
  configDir: async ({ onTestFinished }, use) => {
    const dir = await mkdtemp(join(process.env.GXY_TEST_ROOT ?? tmpdir(), "gxy-contract-"));
    onTestFinished(() => rm(dir, { recursive: true, force: true }));
    await use(join(dir, "config"));
  },
  env: async ({ configDir }, use) => {
    const home = userInfo().homedir;
    const env: Record<string, string> = {};
    for (const [k, v] of Object.entries(process.env)) if (v !== undefined) env[k] = v;
    Reflect.deleteProperty(env, "GXY_NO_KEYRING");
    Object.assign(env, { HOME: home, USERPROFILE: home, GXY_CONFIG_DIR: configDir });
    if (BUS) env.DBUS_SESSION_BUS_ADDRESS = BUS;
    await use(env);
  },
  galaxy: async ({ onTestFinished }, use) => {
    const g = await startFakeGalaxy();
    onTestFinished(() => g.close());
    await use(g);
  },
  tool: async ({ env }, use) =>
    use(async (cmd, args, input) => {
      const t0 = Date.now();
      const r = await execa(cmd, args, {
        extendEnv: false,
        env,
        reject: false,
        timeout: 30_000,
        ...(input === undefined ? { stdin: "ignore" as const } : { input }),
      });
      return { exitCode: r.exitCode, stdout: r.stdout, stderr: r.stderr, ms: Date.now() - t0 };
    }),
  run: async ({ env }, use) =>
    use(async (args, opts = {}) => {
      const t0 = Date.now();
      const r = await execa(process.execPath, [gxy, ...args], {
        cwd: tmpdir(),
        extendEnv: false,
        env: { ...env, ...opts.env },
        reject: false,
        timeout: 90_000,
        ...(opts.input === undefined ? { stdin: "ignore" as const } : { input: opts.input }),
      });
      return { exitCode: r.exitCode, stdout: r.stdout, stderr: r.stderr, ms: Date.now() - t0 };
    }),
});

/**
 * The secret the system's own tool finds for `user` at `url`, `null` when there is none. Not
 * through gxy, so a gxy that wrote somewhere else, or read back its own cache, is found out.
 * Windows has no tool that prints a secret, and macOS's asks in a dialog first: there it is
 * `"present"` when the entry is listed.
 */
async function stored(
  tool: (cmd: string, args: string[]) => Promise<Ran>,
  url: string,
  user: string,
): Promise<string | null> {
  const service = `gxy:${url}`;
  if (process.platform === "linux") {
    const r = await tool("secret-tool", ["lookup", "service", service, "username", user]);
    return r.exitCode === 0 ? r.stdout : null;
  }
  if (process.platform === "darwin") {
    // Without `-w`: the entry is node's, and reading its secret from `security` asks the person
    // for leave in a dialog, which on a runner nobody answers.
    const r = await tool("security", ["find-generic-password", "-s", service, "-a", user]);
    return r.exitCode === 0 ? "present" : null;
  }
  const r = await tool("cmdkey", ["/list"]);
  const blocks = r.stdout.split(/\r?\n\s*\n/).filter((b) => b.includes(service));
  note("cmdkey blocks", { service, blocks });
  // The target is `<user>.<service>`: the whole name, so `fake-user` is not found in `fake-user2`'s.
  return blocks.some((b) =>
    b.split(/\r?\n/).some((l) => l.trim().endsWith(`target=${user}.${service}`)),
  )
    ? "present"
    : null;
}

const hosts = (configDir: string) => readFile(join(configDir, "hosts.yml"), "utf8");

describe.skipIf(!ON)("gxy against the system's real keyring", () => {
  beforeAll(async () => {
    await execa("tsup", [], { cwd: join(pkgDir, "..", "galaxy-ops"), preferLocal: true });
    await execa("tsup", ["--out-dir", outDir], { cwd: pkgDir, preferLocal: true });
    await writeFile(join(outDir, "package.json"), '{"type":"module"}\n');
  }, 240_000);

  afterAll(async () => {
    // One line per observation, so the job log is the record of what this runner's keyring did.
    for (const s of seen) process.stderr.write(`CONTRACT ${JSON.stringify(s)}\n`);
    await rm(outDir, { recursive: true, force: true });
  });

  test("login, token, status, doctor and logout go through the keyring", async ({
    galaxy,
    run,
    tool,
    configDir,
    onTestFinished,
  }) => {
    const url = galaxy.baseUrl;
    onTestFinished(async () => {
      await run(["auth", "logout", "--host", url]);
    });
    const token = galaxy.issueToken({ accessToken: "fake-contract-1f0e9d8c7b6a" });
    const login = await run(["auth", "login", "--host", url, "--with-token"], {
      input: `${token}\n`,
    });
    note("login", login);
    expect(login.exitCode, login.stderr).toBe(0);
    expect(login.stderr).toContain("Token stored in the system keyring");
    expect(login.stdout + login.stderr).not.toContain(token);
    const file = await hosts(configDir);
    expect(file).toContain("storage: keyring");
    expect(file).not.toContain("token");
    for (const f of await readdir(configDir))
      expect(await readFile(join(configDir, f), "utf8"), f).not.toContain(token);
    const kept = await stored(tool, url, "fake-user");
    expect(kept).toBe(process.platform === "linux" ? token : "present");

    const tok = await run(["auth", "token"]);
    expect(tok.exitCode, tok.stderr).toBe(0);
    expect(tok.stdout.trim()).toBe(token);
    const status = await run(["auth", "status"]);
    note("status", status);
    expect(status.exitCode, status.stderr).toBe(0);
    expect(status.stdout + status.stderr).toMatch(/Storage\s+system keyring/);
    const doctor = await run(["doctor", "--json", "--host", url]);
    note("doctor", doctor);
    expect(doctor.exitCode, doctor.stderr).toBe(0);
    const checks = JSON.parse(doctor.stdout) as { id: string; status: string }[];
    expect(checks.find((c) => c.id === "logins")?.status).toBe("ok");
    expect(checks.find((c) => c.id === "login")?.status).toBe("ok");

    const logout = await run(["auth", "logout"]);
    expect(logout.exitCode, logout.stderr).toBe(0);
    expect(await stored(tool, url, "fake-user")).toBeNull();
    expect(await hosts(configDir)).not.toContain(url);
    expect((await run(["auth", "token"])).exitCode).not.toBe(0);
  }, 120_000);

  test("a second login as the same user replaces the token in the one entry", async ({
    galaxy,
    run,
    tool,
    configDir,
    onTestFinished,
  }) => {
    const url = galaxy.baseUrl;
    onTestFinished(async () => {
      await run(["auth", "logout", "--host", url]);
    });
    const first = galaxy.issueToken({ accessToken: "fake-contract-a-000000000001" });
    const second = galaxy.issueToken({ accessToken: "fake-contract-b-000000000002" });
    for (const t of [first, second]) {
      const r = await run(["auth", "login", "--host", url, "--with-token"], { input: `${t}\n` });
      expect(r.exitCode, r.stderr).toBe(0);
      expect(r.stderr).not.toMatch(/may remain|may still be in the system keyring/);
    }
    expect((await run(["auth", "token"])).stdout.trim()).toBe(second);
    expect(await stored(tool, url, "fake-user")).toBe(
      process.platform === "linux" ? second : "present",
    );
    expect(await hosts(configDir)).not.toContain("token");
  }, 120_000);

  test("a second login as another user moves the entry to that user", async ({
    galaxy,
    run,
    tool,
    onTestFinished,
  }) => {
    const url = galaxy.baseUrl;
    onTestFinished(async () => {
      await run(["auth", "logout", "--host", url]);
    });
    const first = galaxy.issueToken({ accessToken: "fake-contract-b-000000000003" });
    const other = galaxy.issueToken({
      accessToken: "fake-contract-c-000000000004",
      username: "fake-user2",
    });
    for (const t of [first, other]) {
      const r = await run(["auth", "login", "--host", url, "--with-token"], { input: `${t}\n` });
      expect(r.exitCode, r.stderr).toBe(0);
    }
    expect(await stored(tool, url, "fake-user")).toBeNull();
    expect(await stored(tool, url, "fake-user2")).toBe(
      process.platform === "linux" ? other : "present",
    );
    const logout = await run(["auth", "logout"]);
    expect(logout.exitCode, logout.stderr).toBe(0);
    expect(await stored(tool, url, "fake-user2")).toBeNull();
  }, 120_000);

  test("GXY_DEBUG traces the keyring on stderr and never shows the token", async ({
    galaxy,
    run,
    onTestFinished,
  }) => {
    const url = galaxy.baseUrl;
    onTestFinished(async () => {
      await run(["auth", "logout", "--host", url]);
    });
    const token = galaxy.issueToken({ accessToken: "fake-contract-d-000000000005" });
    const forms = [token, Buffer.from(token).toString("base64"), encodeURIComponent(token)];
    const debug = { GXY_DEBUG: "1" };
    const login = await run(["auth", "login", "--host", url, "--with-token"], {
      input: `${token}\n`,
      env: debug,
    });
    note("debug login", login);
    expect(login.exitCode, login.stderr).toBe(0);
    expect(login.stderr).toMatch(/\[debug \+\d+ms\] (keyring|store): /);
    expect(login.stdout).not.toMatch(/\[debug \+\d+ms\]/);
    const status = await run(["auth", "status"], { env: debug });
    for (const f of forms) {
      expect(login.stdout + login.stderr).not.toContain(f);
      expect(status.stdout + status.stderr).not.toContain(f);
    }
    const tok = await run(["auth", "token"], { env: debug });
    expect(tok.stdout.trim()).toBe(token);
    expect(tok.stderr).toMatch(/\[debug \+\d+ms\]/);
    for (const f of forms) expect(tok.stderr).not.toContain(f);
  }, 120_000);

  // Credential Manager keeps at most 2560 bytes, and the token is stored as UTF-16.
  test.runIf(process.platform === "win32")(
    "a token too big for Credential Manager goes to the file, and the login says so",
    async ({ galaxy, run, tool, configDir, onTestFinished }) => {
      const url = galaxy.baseUrl;
      onTestFinished(async () => {
        await run(["auth", "logout", "--host", url]);
      });
      const token = galaxy.issueToken({ accessToken: `fake-long-${"x".repeat(1500)}` });
      const login = await run(["auth", "login", "--host", url, "--with-token"], {
        input: `${token}\n`,
      });
      note("big token login", { ...login, stderr: login.stderr.slice(0, 2000) });
      expect(login.exitCode, login.stderr).toBe(0);
      expect(login.stderr).toMatch(/plain ?text/);
      expect(await hosts(configDir)).toContain("storage: file");
      expect(await stored(tool, url, "fake-user")).toBeNull();
    },
    120_000,
  );

  // A locked collection cannot be unlocked again without its prompt (`gnome-keyring-daemon
  // --unlock` only works at start-up), so this runs last, in a session of its own, and as one
  // test: every step is recorded, and every expectation is soft, so one run says all of it.
  describe.runIf(LOCK)("with the login collection locked, and nobody to unlock it", () => {
    const dbus = (...args: string[]) => ["--session", "--print-reply", ...args];
    const locked = async (tool: (cmd: string, args: string[]) => Promise<Ran>) => {
      const r = await tool(
        "dbus-send",
        dbus(
          "--dest=org.freedesktop.secrets",
          LOGIN_COLLECTION,
          "org.freedesktop.DBus.Properties.Get",
          "string:org.freedesktop.Secret.Collection",
          "string:Locked",
        ),
      );
      return /boolean true/.test(r.stdout) ? true : /boolean false/.test(r.stdout) ? false : null;
    };

    test("token, status, doctor, logout and login say the keyring is unavailable, and none hangs", async ({
      galaxy,
      run,
      tool,
      configDir,
    }) => {
      const url = galaxy.baseUrl;
      const token = galaxy.issueToken({ accessToken: "fake-contract-e-000000000006" });
      const seed = await run(["auth", "login", "--host", url, "--with-token"], {
        input: `${token}\n`,
      });
      expect(seed.exitCode, seed.stderr).toBe(0);
      expect(await hosts(configDir)).toContain("storage: keyring");
      expect(await locked(tool)).toBe(false);

      const lock = await tool(
        "dbus-send",
        dbus(
          "--dest=org.freedesktop.secrets",
          "/org/freedesktop/secrets",
          "org.freedesktop.Secret.Service.Lock",
          `array:objpath:${LOGIN_COLLECTION}`,
        ),
      );
      note("lock", lock);
      expect(await locked(tool), "the collection is locked").toBe(true);

      const tok = await run(["auth", "token"]);
      note("locked: auth token", { ...tok, lockedAfter: await locked(tool) });
      expect.soft(tok.exitCode, tok.stderr).toBe(77);
      expect.soft(tok.stdout).toBe("");
      expect.soft(tok.ms).toBeLessThan(9_000);

      const status = await run(["auth", "status"]);
      note("locked: auth status", { ...status, lockedAfter: await locked(tool) });
      expect.soft(status.exitCode, status.stderr).toBe(1);
      expect.soft(status.stdout + status.stderr).toContain("token unavailable");

      const doctor = await run(["doctor", "--json", "--host", url]);
      note("locked: doctor", { ...doctor, lockedAfter: await locked(tool) });
      const checks = JSON.parse(doctor.stdout || "[]") as { id: string; status: string }[];
      note("locked: doctor checks", { checks: checks.map((c) => `${c.id}=${c.status}`) });
      expect.soft(checks.find((c) => c.id === "logins")?.status).toBe("warn");
      expect.soft(doctor.ms).toBeLessThan(10_000);

      // The login is still the keyring's, so there is an entry logout cannot reach.
      const logout = await run(["auth", "logout"]);
      note("locked: auth logout", { ...logout, lockedAfter: await locked(tool) });
      expect.soft(logout.exitCode, logout.stderr).toBe(1);
      expect.soft(logout.stderr).toMatch(/may remain|may still be in the system keyring/);
      expect.soft(logout.stderr).toContain(`gxy:${url}`);
      note("locked: hosts.yml after the logout", {
        text: await hosts(configDir).catch(() => "(none)"),
      });

      const second = galaxy.issueToken({ accessToken: "fake-contract-f-000000000007" });
      const over = await run(["auth", "login", "--host", url, "--with-token"], {
        input: `${second}\n`,
      });
      note("locked: login over a keyring login", { ...over, lockedAfter: await locked(tool) });
      expect.soft(over.exitCode, over.stderr).toBe(0);
      expect.soft(over.stderr).toMatch(/may remain|may still be in the system keyring/);
      expect.soft(over.stderr).toContain(`gxy:${url}`);
      note("locked: hosts.yml after the second login", {
        storage: /storage: (\w+)/.exec(await hosts(configDir))?.[1],
      });

      // A first login to another Galaxy: nothing stored for it yet, so the keyring is asked to write.
      const g2 = await startFakeGalaxy();
      try {
        const fresh = g2.issueToken({ accessToken: "fake-contract-g-000000000008" });
        const login = await run(["auth", "login", "--host", g2.baseUrl, "--with-token"], {
          input: `${fresh}\n`,
        });
        note("locked: first login", { ...login, lockedAfter: await locked(tool) });
        expect.soft(login.exitCode, login.stderr).toBe(0);
        expect.soft(login.stderr).toMatch(/plain ?text/);
        expect.soft(login.ms).toBeLessThan(9_000);
        expect.soft(await hosts(configDir)).toContain("storage: file");
      } finally {
        await g2.close();
      }
    }, 240_000);
  });
});
