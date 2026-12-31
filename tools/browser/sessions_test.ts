// Run rebar3 eunit in the checkout before this manual security suite.
import { assert, assertEquals, assertNotEquals } from '@std/assert';
import type { Browser } from 'playwright';
import { attempt, engines, launch } from './harness.ts';
import { freePorts, startFixture } from './fixtures/erlang.ts';

for (const engine of engines(['chromium'])) {
  Deno.test(`sessions ${engine.name()}`, async () => {
    const [apiPort, goodPort, badPort] = freePorts(3);
    const server = await startFixture(
      `zev_session_browser_fixture:start(${apiPort},${goodPort},${badPort}).`,
      'SESSION_TEST_READY',
    );
    let browser: Browser | undefined;
    try {
      browser = await launch(engine);
      const context = await browser.newContext();
      const page = await context.newPage();
      const api = `http://127.0.0.1:${apiPort}`;
      await page.goto(`http://127.0.0.1:${goodPort}`);
      const call = (pathname: string, method = 'GET', token?: string, data?: Record<string, string>) =>
        page.evaluate(async ({ api, pathname, method, token, data }) => {
          const response = await fetch(api + pathname, {
            method,
            credentials: 'include',
            headers: method === 'GET'
              ? {}
              : { 'Content-Type': 'application/json', ...(token ? { 'X-CSRF-Token': token } : {}) },
            ...(data ? { body: JSON.stringify(data) } : {}),
          });
          return { status: response.status, body: await response.text() };
        }, { api, pathname, method, token, data });
      const bootstrap = await call('/api/session');
      assertEquals(bootstrap.status, 200);
      const token = JSON.parse(bootstrap.body).csrf;
      const cookies = await context.cookies(api);
      const session = cookies.find((cookie) => cookie.name === 'zev_dev_browser');
      assert(session);
      assert(session.httpOnly && session.sameSite === 'Lax');
      assert(!(await page.evaluate(() => document.cookie)).includes('zev_dev_browser'));
      // Actual HTTP parsing must also reject duplicate cookies and headers.
      const rawCookie = session.name + '=' + session.value;
      assertEquals(
        (await fetch(api + '/api/session', { headers: { cookie: rawCookie + '; ' + rawCookie } })).status,
        400,
      );
      assertEquals(
        (await fetch(api + '/api/preferences', {
          method: 'POST',
          headers: {
            cookie: rawCookie,
            origin: `http://127.0.0.1:${goodPort}`,
            'x-csrf-token': token + ', ' + token,
          },
          body: '{}',
        })).status,
        403,
      );
      assertEquals(
        (await fetch(api + '/api/preferences', {
          method: 'POST',
          headers: {
            cookie: rawCookie,
            origin: `http://127.0.0.1:${goodPort}, http://evil.test`,
            'x-csrf-token': token,
          },
          body: '{}',
        })).status,
        403,
      );
      assertEquals((await call('/api/preferences', 'POST', token, { team: 'Research' })).status, 200);
      assertEquals(JSON.parse((await call('/api/session')).body).team, 'Research');
      assertEquals((await call('/api/preferences', 'POST', undefined, { team: 'Rejected' })).status, 403);
      assertEquals((await call('/api/crash', 'POST', token, {})).status, 500);
      assertEquals((await call('/api/renew', 'POST', token, {})).status, 200);
      assertEquals((await call('/api/preferences', 'POST', token, { team: 'Old token' })).status, 403);
      const newToken = JSON.parse((await call('/api/session')).body).csrf;
      assertNotEquals(newToken, token);
      assertEquals((await call('/api/preferences', 'POST', newToken, { team: 'After renewal' })).status, 200);

      // Same-site hostile origin: cookies can travel, but origin/CSRF policy must block the write.
      await page.goto(`http://127.0.0.1:${badPort}`);
      assertEquals(
        await attempt(page, api + '/api/preferences', {
          method: 'POST',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: new URLSearchParams({ csrf: newToken, team: 'Hostile' }).toString(),
        }),
        'blocked',
      );
      assertEquals(
        await attempt(page, api + '/api/preferences', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': newToken },
          body: '{"team":"Hostile"}',
        }),
        'blocked',
      );
      await page.goto(`http://127.0.0.1:${goodPort}`);
      assertEquals(JSON.parse((await call('/api/session')).body).team, 'After renewal');
      assertEquals((await call('/api/reset', 'POST', newToken, {})).status, 200);
      assertEquals((await call('/api/preferences', 'POST', newToken, { team: 'Logged out' })).status, 403);
      assertEquals(JSON.parse((await call('/api/session')).body).team, 'Design');
      console.log(
        'PASS: cookie flags, JSON body, allowed/hostile origins, renewal, logout, readable errors.',
      );
    } finally {
      try {
        await browser?.close();
      } finally {
        await server.stop();
      }
    }
  });
}
