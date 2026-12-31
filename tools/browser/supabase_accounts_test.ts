// Explicit local integration: generated apps, actual GoTrue/PostgREST, captured
// SMTP and persistent stores. No hosted project or user credentials are read.
import { assert, assertEquals } from '@std/assert';
import type { Browser, BrowserContext, BrowserType, Page } from 'playwright';
import { engines, exists, join, launch, sleep, until } from './harness.ts';
import { freePort, root } from './fixtures/erlang.ts';
import { startSupabaseFixture } from './fixtures/supabase.ts';

type Fixture = Awaited<ReturnType<typeof startSupabaseFixture>>;
type Mode = 'supabase' | 'local';
type Environment = Record<string, string>;
const initialPassword = 'Synthetic initial password 157!';
const replacementPassword = 'Synthetic replacement password 157!';

class SafeFailure extends Error {}
function status(actual: number | undefined, expected: number, label: string) {
  if (actual !== expected) throw new SafeFailure(`${label}: HTTP ${actual}, expected ${expected}`);
}

function environment(repository: string, caFile: string): Environment {
  const settings: Environment = {
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_TERMINAL_PROMPT: '0',
    GIT_CONFIG_COUNT: '2',
    GIT_CONFIG_KEY_0: `url.file://${repository}/.insteadOf`,
    GIT_CONFIG_VALUE_0: 'git@github.com:hegyessy/zev.git',
    GIT_CONFIG_KEY_1: `url.file://${repository}/.insteadOf`,
    GIT_CONFIG_VALUE_1: 'https://github.com/hegyessy/zev.git',
    ERL_FLAGS: `+S 2:2 -public_key cacerts_path '"${caFile}"'`,
  };
  for (const name of ['PATH', 'HOME', 'TMPDIR', 'LANG']) {
    const value = Deno.env.get(name);
    if (value !== undefined) settings[name] = value;
  }
  if (exists(join(root, '.rebar3'))) settings.REBAR_CACHE_DIR = join(root, '.rebar3');
  return settings;
}

async function command(executable: string, args: string[], cwd: string, env: Environment) {
  const child = new Deno.Command(executable, {
    args,
    cwd,
    env,
    clearEnv: true,
    stdin: 'null',
    stdout: 'piped',
    stderr: 'piped',
  }).spawn();
  const timer = setTimeout(() => {
    try {
      child.kill('SIGKILL');
    } catch { /* exited */ }
  }, 240000);
  try {
    const result = await child.output();
    // Child diagnostics may contain account terms or verification URLs. Keep
    // failures useful without printing their contents or command arguments.
    assert(result.success, `command failed: ${executable.split('/').at(-1)} (exit ${result.code})`);
    return new TextDecoder().decode(result.stdout);
  } finally {
    clearTimeout(timer);
  }
}

async function paths(directory: string): Promise<string[]> {
  const result: string[] = [];
  for await (const item of Deno.readDir(directory)) {
    if (!item.isDirectory) continue;
    const path = join(directory, item.name, 'ebin');
    if (exists(path)) result.push(path);
    // git_subdir dependencies retain their repository-relative package paths.
    const apps = join(directory, item.name, 'apps');
    if (exists(apps)) {
      for await (const app of Deno.readDir(apps)) {
        const nested = join(apps, app.name, 'ebin');
        if (exists(nested)) result.push(nested);
      }
    }
  }
  return result;
}

async function operator(
  cwd: string,
  name: string,
  env: Environment,
  release: boolean,
  expression: string,
) {
  const libraries = await paths(release ? join(cwd, 'lib') : join(cwd, '_build/default/lib'));
  const identity = release
    ? ['-sname', `${name}@localhost`, '-setcookie', name, '-kernel', 'inet_dist_use_interface', '{127,0,0,1}']
    : [];
  await command(
    'erl',
    [
      '-noshell',
      ...identity,
      '-pa',
      ...libraries,
      '-eval',
      `try {ok,_}=application:ensure_all_started(crypto), ${expression}, halt(0) catch _:_ -> halt(1) end.`,
    ],
    cwd,
    env,
  );
}

async function server(cwd: string, name: string, env: Environment, origin: string, release: boolean) {
  const libraries = release ? [] : await paths(join(cwd, '_build/default/lib'));
  const executable = release ? join(cwd, 'bin', name) : 'erl';
  const args = release ? ['foreground'] : [
    '-noshell',
    '-pa',
    ...libraries,
    '-eval',
    `{ok,_}=application:ensure_all_started(${name}), receive stop -> ok end.`,
  ];
  const child = new Deno.Command(executable, {
    args,
    cwd,
    env,
    clearEnv: true,
    stdin: 'null',
    stdout: 'piped',
    stderr: 'piped',
  }).spawn();
  let exited = false;
  const status = child.status.then((result) => {
    exited = true;
    return result;
  });
  // Classify only fixed startup atoms. Never print exception terms, which may
  // include encryption keys or provider credentials.
  let tail = '';
  const startupReasons = new Set<string>();
  const reasons = ['directory_conflict', 'startup_failed', 'invalid_environment', 'undef', 'enoent'];
  const drain = async (stream: ReadableStream<Uint8Array>) => {
    const decoder = new TextDecoder();
    for await (const chunk of stream) {
      const text = tail + decoder.decode(chunk, { stream: true });
      for (const reason of reasons) if (text.includes(reason)) startupReasons.add(reason);
      tail = text.slice(-200);
    }
  };
  const output = Promise.all([drain(child.stdout), drain(child.stderr)]);
  const stop = async () => {
    if (!exited) child.kill('SIGTERM');
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      await Promise.race([status, new Promise<void>((resolve) => timer = setTimeout(resolve, 5000))]);
    } finally {
      clearTimeout(timer);
    }
    if (!exited) child.kill('SIGKILL');
    await status;
    await output;
    await until(
      async () => {
        try {
          const response = await fetch(origin + '/login', { signal: AbortSignal.timeout(500) });
          await response.body?.cancel();
          return false;
        } catch {
          return true;
        }
      },
      'owned application is still listening after its VM stopped',
      5000,
    );
  };
  try {
    await until(
      async () => {
        assert(!exited, 'generated application exited before HTTP became ready');
        try {
          const response = await fetch(origin + '/login', { signal: AbortSignal.timeout(1000) });
          await response.body?.cancel();
          return response.status === 200;
        } catch {
          return false;
        }
      },
      'generated application did not become ready',
      30000,
    );
  } catch {
    await stop();
    throw new SafeFailure(
      `generated application startup: ${
        reasons.find((reason) => startupReasons.has(reason)) || 'unavailable'
      }`,
    );
  }
  return { stop };
}

function runtime(fixture: Fixture, mode: Mode, origin: string, data: string, keyFile: string): Environment {
  return {
    AUTH_MODE: mode,
    SUPABASE_URL: fixture.url,
    ...(mode === 'supabase'
      ? { SUPABASE_PUBLISHABLE_KEY: fixture.publishableKey, SUPABASE_TOKEN_KEY_FILE: keyFile }
      : { SUPABASE_SECRET_KEY: fixture.secretKey, LOCAL_ACCOUNT_DIR: data }),
    SESSION_STORE: 'mnesia',
    SESSION_DATA_DIR: data,
    APP_ORIGIN: origin,
    DEVELOPMENT_HTTP: 'true',
    PORT: new URL(origin).port,
  };
}

async function csrf(page: Page): Promise<string> {
  return await page.locator('input[name="csrf"]').first().inputValue();
}
async function cookie(context: BrowserContext, origin: string): Promise<string> {
  return (await context.cookies(origin)).map(({ name, value }) => `${name}=${value}`).join('; ');
}
async function privateStatus(context: BrowserContext, origin: string, expected: number, value?: string) {
  const response = await context.request.get(origin + '/todos', {
    maxRedirects: 0,
    ...(value === undefined ? {} : { headers: { Cookie: value } }),
  });
  assertEquals(response.status(), expected, 'private page status');
  if (expected === 303) assertEquals(response.headers().location, '/login');
}

async function signIn(page: Page, origin: string, username: string, password: string, accepted = true) {
  await page.goto(origin + '/login');
  await page.getByLabel('Email or username', { exact: true }).fill(username);
  await page.getByLabel('Password', { exact: true }).fill(password);
  const response = page.waitForResponse((r) =>
    r.request().method() === 'POST' && new URL(r.url()).pathname === '/login'
  );
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  assertEquals((await response).status(), accepted ? 303 : 422, 'password sign-in result');
  if (accepted) await page.waitForURL(origin + '/todos');
}

async function register(
  page: Page,
  fixture: Fixture,
  origin: string,
  address: string,
  verifyWrongBrowser = false,
) {
  status((await page.goto(origin + '/register'))?.status(), 200, 'registration form');
  const before = await cookie(page.context(), origin);
  const oldCsrf = await csrf(page);
  await page.getByLabel('Email', { exact: true }).fill(address);
  await page.getByLabel('New password', { exact: true }).fill(initialPassword);
  await page.getByLabel('Confirm password', { exact: true }).fill(initialPassword);
  const submission = page.waitForResponse((response) =>
    response.request().method() === 'POST' && new URL(response.url()).pathname === '/register'
  );
  await page.getByRole('button', { name: 'Register', exact: true }).click();
  status((await submission).status(), 200, 'registration acknowledgement');
  await page.getByText('If registration can proceed', { exact: false }).waitFor();
  assert(
    (await cookie(page.context(), origin)) !== before,
    'registration did not rotate the pending browser session',
  );
  assertEquals(await page.locator('form').count(), 0, 'acknowledgement must not show a stale POST form');
  await page.getByRole('link', { name: 'Start a new request', exact: true }).click();
  assert((await csrf(page)) !== oldCsrf, 'new request GET did not load the rotated CSRF token');
  const link = await fixture.emailLink(address);
  let callback = '';
  if (verifyWrongBrowser) {
    // Consume GoTrue's actual default link through the initiating browser's
    // request context. The code remains unexchanged while another browser tries
    // the callback. No redirect response or callback HTML is fabricated.
    const verification = await page.context().request.get(link, { maxRedirects: 0 });
    status(verification.status(), 303, 'provider email verification');
    callback = verification.headers().location;
    assert(new URL(callback).origin === origin && new URL(callback).pathname === '/auth/callback');
    // Try the still-unconsumed code from another browser before allowing the
    // initiating browser's real callback request to proceed.
    const wrongContext = await page.context().browser()!.newContext({ ignoreHTTPSErrors: true });
    try {
      const wrong = await wrongContext.newPage();
      await wrong.goto(callback);
      await wrong.waitForURL(origin + '/login');
      await privateStatus(wrongContext, origin, 303);
      // Provider email verification already confirmed the address even though
      // this browser has no pending PKCE flow. Password sign-in must work.
      await signIn(wrong, origin, address, initialPassword);
    } finally {
      await wrongContext.close();
    }
    await page.goto(callback);
  } else {
    // Follow the unmodified default email link in a real browser. Observe the
    // request synchronously; redirect interception differs across engines.
    const observe = (request: { url(): string }) => {
      const url = new URL(request.url());
      if (url.origin === origin && url.pathname === '/auth/callback') callback = url.href;
    };
    page.on('request', observe);
    try {
      await page.goto(link);
    } finally {
      page.off('request', observe);
    }
  }
  await page.waitForURL(origin + '/todos');
  assert(callback, 'real email confirmation did not produce a PKCE callback');
  const replay = await page.context().request.get(callback, { maxRedirects: 0 });
  assertEquals(replay.status(), 303);
  assertEquals(replay.headers().location, '/login');
  assertEquals(replay.headers()['cache-control'], 'no-store');
  assertEquals(replay.headers()['referrer-policy'], 'no-referrer');
  assert(new URL(page.url()).search === '', 'confirmation did not remove the code from the address bar');
}

async function crud(page: Page, other: Page, origin: string): Promise<string> {
  const title = `Private record ${crypto.randomUUID()}`;
  await page.goto(origin + '/todos/new');
  await page.getByLabel('title', { exact: true }).fill(title);
  await page.locator('select[name="completed"]').selectOption('false');
  await page.getByRole('button', { name: 'Create', exact: true }).click();
  await page.waitForURL(/\/todos\/[^/]+$/);
  const path = new URL(page.url()).pathname;
  const otherResponse = await other.goto(origin + path);
  assertEquals(otherResponse?.status(), 404, 'another account cannot read this record');
  await page.goto(origin + path + '/edit');
  await page.getByLabel('title', { exact: true }).fill(title + ' edited');
  await page.getByRole('button', { name: 'Save', exact: true }).click();
  await page.waitForURL(origin + path);
  assert((await page.locator('main').innerText()).includes(title + ' edited'));
  return path;
}

async function recovery(browser: Browser, fixture: Fixture, page: Page, origin: string, username: string) {
  const previous = await browser.newContext({ ignoreHTTPSErrors: true });
  try {
    const old = await previous.newPage();
    await signIn(old, origin, username, initialPassword);
    await page.goto(origin + '/forgot-password');
    await page.getByLabel('Email', { exact: true }).fill(username);
    await page.getByRole('button', { name: 'Send recovery email', exact: true }).click();
    await page.getByText('If this account can recover', { exact: false }).waitFor();
    await page.goto(await fixture.emailLink(username));
    await page.waitForURL(origin + '/reset-password');
    await privateStatus(page.context(), origin, 303);
    await page.getByLabel('New password', { exact: true }).fill(replacementPassword);
    await page.getByLabel('Confirm password', { exact: true }).fill(replacementPassword);
    await page.getByRole('button', { name: 'Change password', exact: true }).click();
    await page.waitForURL(origin + '/login');
    await privateStatus(previous, origin, 303);
    await signIn(page, origin, username, initialPassword, false);
    await signIn(page, origin, username, replacementPassword);
  } finally {
    await previous.close();
  }
}

async function restartAndLogout(
  page: Page,
  origin: string,
  restart: () => Promise<void>,
  fixture?: Fixture,
) {
  const context = page.context();
  if (fixture) {
    const count = fixture.refreshCount();
    // GoTrue issues 60-second JWTs; the authority refreshes 30 seconds early.
    await sleep(32000);
    await page.goto(origin + '/todos');
    await until(() => fixture.refreshCount() > count, 'real refresh endpoint was not used');
    console.log('CHECK: actual provider refresh completed before durable VM restart');
  }
  const saved = await cookie(context, origin);
  await restart();
  await page.goto(origin + '/todos');
  assert(new URL(page.url()).pathname === '/todos', 'same browser did not retain its sign-in after restart');
  assert(
    (await cookie(context, origin)) === saved,
    'durable restart replaced the accepted browser credential',
  );
  const stale = await csrf(page);
  await page.getByRole('button', { name: 'Sign out', exact: true }).click();
  await page.waitForURL(origin + '/login');
  await restart();
  await privateStatus(context, origin, 303, saved);
  const rejected = await context.request.post(origin + '/todos', {
    maxRedirects: 0,
    headers: { Origin: origin, Cookie: saved },
    form: { csrf: stale, title: 'Stale request must not write', completed: 'false' },
  });
  assertEquals(rejected.status(), 403, 'logout rejects a stale CSRF credential after restart');
}

async function generatedMode(
  browser: Browser,
  engine: BrowserType,
  fixture: Fixture,
  origin: string,
  work: string,
  repository: string,
  mode: Mode,
) {
  const name = `accounts_${engine.name()}_${mode}`;
  const app = join(work, name), base = environment(repository, fixture.caFile);
  await command(
    join(root, 'bin/zev'),
    ['new', name, '--supabase', ...(mode === 'local' ? ['--local-auth'] : [])],
    work,
    base,
  );
  const key = join(work, `${name}-development.key`), data = join(work, `${name}-development`);
  const settings = runtime(fixture, mode, origin, data, key);
  await Deno.writeTextFile(
    join(app, '.env'),
    Object.entries(settings).map(([k, v]) => `${k}=${v}\n`).join(''),
    { mode: 0o600 },
  );
  const cli = join(app, 'bin/zev');
  console.log(`SETUP: ${engine.name()} ${mode} generated application`);
  await command(cli, ['supabase', 'setup', '--sessions'], app, base);
  await command(cli, ['supabase', 'setup', '--sessions', '--apply', '--offline'], app, base);
  await command(cli, ['build'], app, base);
  await command(cli, ['test'], app, base);
  const createAccounts = `${name}_db:start(), ok=${name}_db:setup(), ` +
    `{ok,_}=${name}_accounts:create(~"alice",list_to_binary(os:getenv("ZEV_FIXTURE_PASSWORD"))), ` +
    `{ok,_}=${name}_accounts:create(~"bob",list_to_binary(os:getenv("ZEV_FIXTURE_PASSWORD")))`;
  if (mode === 'local') {
    await operator(app, name, { ...base, ZEV_FIXTURE_PASSWORD: initialPassword }, false, createAccounts);
  }
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  const otherContext = await browser.newContext({ ignoreHTTPSErrors: true });
  let running: Awaited<ReturnType<typeof server>> | undefined;
  let stage = 'development startup';
  try {
    const page = await context.newPage(), other = await otherContext.newPage();
    let cwd = app, release = false, runtimeEnv = { ...base, ...settings };
    const start = async () => running = await server(cwd, name, runtimeEnv, origin, release);
    const restart = async () => {
      await running?.stop();
      running = undefined;
      await start();
    };
    await start();
    const alice = mode === 'local' ? 'alice' : `alice-${engine.name()}@example.test`;
    const bob = mode === 'local' ? 'bob' : `bob-${engine.name()}@example.test`;
    if (mode === 'supabase') {
      stage = 'Alice registration';
      await register(page, fixture, origin, alice);
      stage = 'Bob registration';
      await register(other, fixture, origin, bob, true);
    } else {
      await page.goto(origin + '/login');
      assertEquals(await page.locator('a[href="/register"]').count(), 0);
      assertEquals((await context.request.get(origin + '/register')).status(), 404);
      await signIn(page, origin, alice, initialPassword);
      await signIn(other, origin, bob, initialPassword);
    }
    stage = 'private CRUD';
    const path = await crud(page, other, origin);
    if (mode === 'supabase') {
      stage = 'password recovery';
      await recovery(browser, fixture, page, origin, alice);
    }
    stage = 'development refresh/restart/logout';
    await restartAndLogout(page, origin, restart, mode === 'supabase' ? fixture : undefined);
    await signIn(page, origin, alice, mode === 'supabase' ? replacementPassword : initialPassword);
    await page.goto(origin + path);
    await page.getByRole('button', { name: 'Delete this record', exact: true }).click();
    await page.waitForURL(origin + '/todos');
    assertEquals((await context.request.get(origin + path)).status(), 404);
    await running?.stop();
    running = undefined;
    stage = 'release build';
    await command(cli, ['release'], app, base);
    const relocated = join(work, `${name}-relocated`);
    await Deno.rename(join(app, '_build/prod/rel', name), relocated);
    await Deno.remove(app, { recursive: true });
    const manifest = await Deno.readTextFile(join(relocated, 'releases/0.1.0', `${name}.rel`));
    const mnesia = manifest.match(/\{mnesia,\s*"[^"]+"\s*(?:,\s*(\w+))?\}/);
    assert(mnesia, 'packaged release must contain Mnesia');
    console.log(`CHECK: ${engine.name()} ${mode} packaged Mnesia start type ${mnesia[1] || 'permanent'}`);
    assertEquals(mnesia[1], 'load', 'packaged storage must wait for the configured data directory');
    assert(
      !exists(join(relocated, '.env')) && !exists(join(relocated, 'src')),
      'release contains development source/configuration',
    );
    const releaseData = join(work, `${name}-release-data`), releaseKey = join(work, `${name}-release.key`);
    if (mode === 'supabase') {
      await Deno.writeTextFile(
        releaseKey,
        btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32)))) + '\n',
        { mode: 0o600 },
      );
    }
    runtimeEnv = { ...base, ...runtime(fixture, mode, origin, releaseData, releaseKey) };
    stage = 'release storage installation';
    await operator(
      relocated,
      name,
      { ...runtimeEnv, ZEV_FIXTURE_PASSWORD: initialPassword },
      true,
      `ok=${name}_config:install_sessions()` + (mode === 'local' ? `, ${createAccounts}` : ''),
    );
    cwd = relocated;
    release = true;
    stage = 'release startup';
    await context.clearCookies();
    await start();
    stage = 'release sign-in';
    await signIn(page, origin, alice, mode === 'supabase' ? replacementPassword : initialPassword);
    stage = 'release restart/logout';
    await restartAndLogout(page, origin, restart);
    console.log(
      `PASS: ${engine.name()} ${mode} account flows, durable restart/logout, source-free relocated release`,
    );
  } catch (error) {
    // Playwright errors may include code/token URLs or filled password values.
    const frame = error instanceof Error
      ? error.stack?.match(/at ([\w.]+) \([^)]*supabase_accounts_test\.ts:(\d+):\d+\)/)
      : undefined;
    const location = frame ? ` (${frame[1]}:${frame[2]})` : '';
    const category = error instanceof SafeFailure
      ? error.message
      : error instanceof Error && error.name === 'TimeoutError'
      ? 'browser timeout'
      : 'check failed';
    throw new Error(
      `${engine.name()} ${mode}: ${stage}: ${category}${location}; private diagnostics suppressed`,
    );
  } finally {
    try {
      await running?.stop();
    } finally {
      await context.close();
      await otherContext.close();
    }
  }
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test({
    name: `Supabase generated accounts and durable releases: ${engine.name()}`,
    sanitizeOps: false,
    sanitizeResources: false,
    async fn() {
      const work = await Deno.makeTempDir({ prefix: 'zev-generated-accounts-' });
      await Deno.chmod(work, 0o700);
      let fixture: Fixture | undefined, browser: Browser | undefined;
      try {
        const origin = `http://127.0.0.1:${freePort()}`;
        fixture = await startSupabaseFixture(origin);
        const repository = join(work, 'repository');
        await command(
          'git',
          ['clone', '--shared', '--no-checkout', root, repository],
          work,
          environment(repository, fixture.caFile),
        );
        browser = await launch(engine);
        for (const mode of ['supabase', 'local'] as const) {
          await generatedMode(browser, engine, fixture, origin, work, repository, mode);
        }
      } finally {
        try {
          await browser?.close();
        } finally {
          try {
            await fixture?.stop();
          } finally {
            await Deno.remove(work, { recursive: true });
          }
        }
      }
    },
  });
}
