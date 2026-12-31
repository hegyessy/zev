import { assert, assertEquals, assertStringIncludes } from '@std/assert';
import type { Browser, BrowserContext, Page } from 'playwright';
import { cspViolations, engines, env, launch, pageErrors, signal, sleep, until } from './harness.ts';
import { privateLiveEdge } from './fixtures/private_live_https.ts';

const base = env('ZEV_TEST_BASE');
const control = env('ZEV_PRIVATE_CONTROL');
async function command(op: string): Promise<Record<string, number>> {
  const id = crypto.randomUUID();
  await signal(control, JSON.stringify({ id, op }));
  let result = {};
  await until(async () => {
    try {
      const reply = JSON.parse(await Deno.readTextFile(`${control}.reply`));
      if (reply.id !== id) return false;
      result = reply.result;
      return true;
    } catch {
      return false;
    }
  }, `private fixture command ${op}`);
  return result;
}
async function ready(page: Page) {
  await until(
    async () => await page.locator('[data-zev-state="connected"]').count() === 2,
    'both private regions connected',
  );
}
async function ended(page: Page, reason: string, started = performance.now()) {
  await until(
    async () => await page.locator('[data-zev-state="ended"]').count() === 2,
    `${reason}: both private regions ended`,
    3500,
  );
  const elapsed = Math.round(performance.now() - started);
  assert(elapsed < 3500, `${reason}: responsive local revocation took ${elapsed}ms`);
  assertEquals(await page.locator('#private-todos, #private-summary').count(), 0);
  assertEquals(await page.locator('#outside-draft').inputValue(), 'Keep my unrelated draft');
  assertStringIncludes(await page.locator('[data-zev-live]').first().textContent() || '', 'Access');
  console.log(`${reason}: cleared both regions in ${elapsed}ms (responsive local TLS edge).`);
}
async function signin(context: BrowserContext, actor: string, errors: string[][], violations: string[][]) {
  const page = await context.newPage();
  errors.push(pageErrors(page));
  violations.push(await cspViolations(page));
  await page.goto(base);
  await page.getByRole('textbox', { name: 'Username' }).fill(actor);
  await page.getByLabel('Password', { exact: true }).fill(`${actor}-test-password`);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await ready(page);
  await page.locator('#outside-draft').fill('Keep my unrelated draft');
  return page;
}
async function csrf(page: Page) {
  const token = await page.locator('[data-zev-live]').first().getAttribute('data-zev-csrf');
  assert(token);
  return token;
}
const connect = () => ({ op: 'connect', document: crypto.randomUUID(), regions: ['todos', 'summary'] });
async function post(context: BrowserContext, path: string, token: string, data: unknown) {
  return await context.request.post(base + path, {
    headers: {
      origin: base,
      'content-type': 'application/json',
      'x-csrf-token': token,
      ...(path.startsWith('/todos/') ? { 'x-zev-live': 'components' } : {}),
    },
    data,
  });
}
async function contexts(browser: Browser) {
  return await Promise.all([
    browser.newContext({ ignoreHTTPSErrors: true }),
    browser.newContext({ ignoreHTTPSErrors: true }),
  ]);
}

// One edge serves both engines; tests are deliberately serial because driver
// state is shared. Separate browser contexts carry independently verified users.
Deno.test('private todos: Chromium/WebKit HTTPS authorization and session lifecycle', async () => {
  const edge = await privateLiveEdge(base, env('ZEV_PRIVATE_BACKEND'));
  try {
    for (const engine of engines(['chromium', 'webkit'])) {
      const browser = await launch(engine);
      const errors: string[][] = [], violations: string[][] = [];
      try {
        await command('reset');
        const [a, b] = await contexts(browser);
        try {
          assertEquals((await a.request.get(base + '/todos/alice')).status(), 403);
          const login = await a.newPage();
          await login.goto(base);
          const anonymousToken = await login.locator('input[name="csrf"]').first().getAttribute('value');
          assert(anonymousToken);
          assertEquals(
            (await post(a, '/todos/alice', anonymousToken, connect()))
              .status(),
            403,
          );
          await login.getByRole('textbox', { name: 'Username' }).fill('alice');
          await login.getByLabel('Password', { exact: true }).fill('wrong-password');
          await login.getByRole('button', { name: 'Sign in', exact: true }).click();
          assertStringIncludes(await login.textContent('body') || '', 'Invalid credentials');
          await login.close();
          const alice = await signin(a, 'alice', errors, violations),
            bob = await signin(b, 'bob', errors, violations);
          const bobToken = await csrf(bob), aliceToken = await csrf(alice);
          assertEquals(
            (await a.request.post(base + '/todos/alice', {
              headers: {
                origin: 'https://evil.example',
                'content-type': 'application/json',
                'x-csrf-token': aliceToken,
                'x-zev-live': 'components',
              },
              data: connect(),
            })).status(),
            403,
          );
          assertEquals(
            (await post(a, '/todos/alice', aliceToken, {
              ...connect(),
              topics: ['alice', 'bob'],
            })).status(),
            400,
          );
          const cookie = (await a.cookies(base)).find((c) => c.name === '__Host-zev_private_live_fixture');
          assert(cookie?.secure && cookie.httpOnly && cookie.path === '/');
          const bobCookie = (await b.cookies(base)).find((c) => c.name === cookie.name);
          assert(bobCookie && bobCookie.value !== cookie.value);
          assert(!(await alice.evaluate(() => document.cookie)).includes('__Host-zev_'));
          assertEquals((await b.request.get(base + '/todos/alice')).status(), 403);
          assertEquals(
            (await post(b, '/todos/alice', bobToken, connect())).status(),
            403,
          );
          const csp = (await a.request.get(base + '/todos/alice')).headers()['content-security-policy'];
          assertStringIncludes(csp, "script-src 'self'");
          assert(!csp.includes('unsafe-inline') && !csp.includes('unsafe-eval'));
          let connection = '';
          let connects = 0;
          alice.on('request', (request) => {
            if (request.method() === 'POST' && request.postDataJSON()?.op === 'connect') connects++;
          });
          alice.on('request', (request) => {
            if (request.method() === 'POST' && request.postData()?.includes('"op":"event"')) {
              connection = request.postDataJSON().connection;
            }
          });
          await alice.getByRole('textbox', { name: 'Todo title' }).fill('Plan garden');
          await alice.getByRole('button', { name: 'Add todo', exact: true }).click();
          await alice.getByRole('button', { name: 'Complete Plan garden', exact: true }).waitFor();
          await alice.getByRole('button', { name: 'Complete Plan garden', exact: true }).click();
          await until(
            async () => (await alice.locator('#private-todos').textContent())?.includes('completed') || false,
            'todo completed through live event',
          );
          assert(connection);
          // A guessed worker/topic cannot be used with another record or user.
          for (const id of [connection, '0'.repeat(64)]) {
            const response = await post(b, '/todos/bob', bobToken, {
              op: 'event',
              connection: id,
              seq: 1,
              region: 'todos',
              instance: 1,
              event: 'add',
              fields: { title: 'Intrusion' },
            });
            assertEquals(response.status(), 410);
          }
          assertEquals(
            (await post(a, '/todos/alice', '', connect())).status(),
            403,
          );
          await command('publish-alice');
          await until(
            async () =>
              (await alice.locator('#private-todos').textContent())?.includes('Alice secret') || false,
            'authorized private publication',
          );
          assert(!(await bob.locator('#private-todos').textContent())?.includes('Alice secret'));
          const before = await command('stats');
          await alice.getByRole('textbox', { name: 'Todo title' }).fill('Unsaved local draft');
          const connectsBeforeCrash = connects;
          await alice.evaluate(() => {
            document.querySelectorAll<HTMLElement>('[data-zev-live]').forEach((root) => {
              root.addEventListener('zev:connected', () => root.dataset.remounted = 'yes');
            });
          });
          await command('crash');
          await until(async () => {
            const stats = await command('stats');
            return stats.subscribers === 4 && stats.mounts === before.mounts + 4;
          }, 'two components per browser remount once');
          await until(
            async () => await alice.locator('[data-remounted="yes"]').count() === 2,
            'both components recovered',
          );
          assertEquals(connects, connectsBeforeCrash, 'component crashes keep the shared stream');
          await ready(alice);
          assertEquals(
            await alice.getByRole('textbox', { name: 'Todo title' }).inputValue(),
            'Unsaved local draft',
          );
          const connectsBeforeOffline = connects;
          await a.setOffline(true);
          // A brief Playwright offline toggle can leave the established stream
          // intact. Cut its TLS response so this proves actual recovery.
          assert(edge.disconnect('/todos/alice') > 0, 'private stream was open at the edge');
          await until(
            async () => await alice.locator('[data-zev-state="connecting"]').count() === 2,
            'cut TLS stream disconnected both regions',
          );
          await a.setOffline(false);
          await until(() => connects > connectsBeforeOffline, 'offline reconnect request');
          await ready(alice);
          assertEquals((await command('stats')).writes, before.writes, 'reconnect must not replay mutations');
          assertEquals(
            await alice.getByRole('textbox', { name: 'Todo title' }).inputValue(),
            'Unsaved local draft',
          );
          const started = performance.now();
          await command('revoke-grant');
          await ended(alice, `${engine.name()} record grant revoked`, started);
          assertEquals(await bob.locator('#private-todos').count(), 1);
          assertEquals((await a.request.get(base + '/todos/alice')).status(), 403);
          // Terminal access loss must not cause a reconnect loop.
          let requests = 0;
          alice.on('request', () => requests++);
          await sleep(1200);
          assertEquals(requests, 0);
        } finally {
          await a.close();
          await b.close();
        }
        for (const reason of ['role', 'logout', 'renewal', 'outage', 'expiry']) {
          await command('reset');
          const context = await browser.newContext({ ignoreHTTPSErrors: true });
          try {
            const page = await signin(context, 'alice', errors, violations);
            const started = performance.now();
            if (reason === 'role') await command('revoke-role');
            if (reason === 'outage') await command('outage');
            if (reason === 'logout' || reason === 'renewal') {
              const response = await post(
                context,
                reason === 'logout' ? '/logout' : '/renew',
                await csrf(page),
                {},
              );
              assertEquals(response.status(), 200);
            }
            if (reason === 'expiry') {
              // No HTTP requests or events after connect: 1s SSE heartbeats and
              // idle authorization checks must not extend the 20s idle deadline.
              await until(
                async () => await page.locator('[data-zev-state="ended"]').count() === 2,
                'heartbeat did not extend idle expiry',
                23500,
              );
              const lifetime = Math.round(performance.now() - started);
              assert(lifetime >= 18000 && lifetime < 23500, `unexpected idle lifetime ${lifetime}ms`);
              console.log(`${engine.name()} idle expiry despite heartbeats: ${lifetime}ms.`);
            }
            await ended(
              page,
              `${engine.name()} ${reason}`,
              reason === 'expiry' ? performance.now() : started,
            );
            let terminalRequests = 0;
            page.on('request', () => terminalRequests++);
            await sleep(1200);
            assertEquals(terminalRequests, 0, `${reason}: no automatic retry after access ended`);
            if (reason === 'outage') {
              assertEquals((await context.request.get(base + '/todos/alice')).status(), 503);
              await command('recover');
              await page.reload();
              await ready(page);
            }
            if (reason === 'renewal') {
              await page.reload();
              await ready(page);
            }
          } finally {
            await context.close();
          }
        }
        assertEquals(errors.flat(), []);
        assertEquals(violations.flat(), []);
        console.log(
          `PASS ${engine.name()} ${browser.version()}: authenticated private todo isolation, ` +
            'grant/role revocation, logout, renewal, expiry, outage, reconnect and unrelated drafts. ' +
            'Timings bound responsive local server/edge delivery; already-sent frames and stalled networks are not recalled.',
        );
      } finally {
        await command('recover');
        await browser.close();
      }
    }
  } finally {
    await edge.close();
  }
});
