// Disposable HTTPS edge -> loopback Cowboy. No DNS/hosts/trust-store changes.
// node:http/https/net preserve exact Host, CONNECT, and certificate verification.
import { assert, assertEquals, assertMatch, assertNotEquals } from '@std/assert';
import { once } from 'node:events';
import * as http from 'node:http';
import * as https from 'node:https';
import * as net from 'node:net';
import type { Browser } from 'playwright';
import { attempt, engines, join, launch, sleep } from '../harness.ts';
import { freePort, startFixture } from './erlang.ts';

type EdgeEvent = {
  method?: string;
  path?: string;
  origin?: string;
  secure: boolean;
  cookies: string[];
  status?: number;
};
type WireResponse = { status: number; headers: http.IncomingHttpHeaders; body: string };

const hosts = [
  'api.zev.test',
  'app.zev.test',
  'evil.zev.test',
  'allowed.external.test',
  'hostile.external.test',
];

async function listen(server: http.Server | https.Server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const address = server.address();
  assert(address && typeof address !== 'string');
  return address.port;
}
async function certificate(work: string) {
  const config = join(work, 'certificate.cnf');
  await Deno.writeTextFile(
    config,
    `[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n` +
      `[dn]\nCN=api.zev.test\n[ext]\nsubjectAltName=${hosts.map((h) => 'DNS:' + h).join(',')}\n` +
      'basicConstraints=critical,CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n',
  );
  const result = await new Deno.Command('openssl', {
    args: [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-config',
      config,
      '-keyout',
      join(work, 'key.pem'),
      '-out',
      join(work, 'cert.pem'),
    ],
    stdout: 'piped',
    stderr: 'piped',
  }).output();
  assert(result.success, new TextDecoder().decode(result.stderr));
  return {
    key: await Deno.readTextFile(join(work, 'key.pem')),
    cert: await Deno.readTextFile(join(work, 'cert.pem')),
  };
}

export async function run() {
  const work = await Deno.makeTempDir({ prefix: 'zev-https-sessions-' });
  const servers: (http.Server | https.Server)[] = [],
    sockets = new Set<net.Socket>(),
    credentials = new Set<string>(),
    events: EdgeEvent[] = [];
  let backend: Awaited<ReturnType<typeof startFixture>> | undefined;
  let browser: Browser | undefined;
  function track<T extends http.Server | https.Server>(server: T): T {
    servers.push(server);
    server.on('connection', (socket) => {
      sockets.add(socket);
      socket.on('close', () => sockets.delete(socket));
    });
    return server;
  }
  try {
    const tls = await certificate(work);
    const backendPort = freePort();
    const smallPort = freePort();
    const edge = (req: http.IncomingMessage, res: http.ServerResponse) => {
      const host = (req.headers.host || '').split(':')[0];
      if (!hosts.includes(host)) {
        res.writeHead(421);
        res.end();
        return;
      }
      if (host !== 'api.zev.test') {
        res.writeHead(200, { 'content-type': 'text/html', 'cache-control': 'no-store' });
        res.end('<!doctype html><title>Disposable frontend</title><h1>Browser test</h1>');
        return;
      }
      const secure = !!('encrypted' in req.socket && req.socket.encrypted);
      const event: EdgeEvent = {
        method: req.method,
        path: req.url,
        origin: req.headers.origin,
        secure,
        cookies: (req.headers.cookie || '').split(';')
          .map((pair) => pair.trim().split('=')[0]).filter(Boolean),
      };
      events.push(event);
      const headers = { ...req.headers };
      // A fixed edge supplies its own forwarding metadata, never client values.
      delete headers.forwarded;
      for (const key of Object.keys(headers)) if (key.startsWith('x-forwarded-')) delete headers[key];
      headers['x-forwarded-proto'] = secure ? 'https' : 'http';
      headers['x-forwarded-host'] = req.headers.host;
      headers['x-forwarded-for'] = req.socket.remoteAddress;
      const upstream = http.request({
        host: '127.0.0.1',
        port: req.url === '/test/early-limit' ? smallPort : backendPort,
        path: req.url,
        method: req.method,
        headers,
      }, (response) => {
        // Cowboy can reject a body before reading it. Keep draining the client
        // upload after that early response instead of leaving the pipe paused.
        req.unpipe(upstream);
        req.resume();
        event.status = response.statusCode;
        res.writeHead(response.statusCode || 502, response.headers);
        response.pipe(res);
      });
      upstream.setTimeout(10000, () => upstream.destroy());
      upstream.on('error', () => {
        if (!res.headersSent) res.writeHead(502);
        res.end();
      });
      req.pipe(upstream);
    };
    const tlsPort = await listen(track(https.createServer(tls, edge)));
    const plainPort = await listen(track(http.createServer(edge)));
    const api = `https://api.zev.test:${tlsPort}`;
    const good = `https://app.zev.test:${tlsPort}`;
    const evil = `https://evil.zev.test:${tlsPort}`;
    const outside = `https://allowed.external.test:${tlsPort}`;
    const hostile = `https://hostile.external.test:${tlsPort}`;

    // Browser-only forward proxy resolves the reserved names locally. It cannot
    // reach arbitrary hosts or ports; TLS still terminates at the test edge.
    const tunnel = track(http.createServer((req, res) => {
      let target;
      try {
        target = new URL(req.url || '');
      } catch {
        res.writeHead(400);
        res.end();
        return;
      }
      if (
        target.protocol !== 'http:' || !hosts.includes(target.hostname) || Number(target.port) !== plainPort
      ) {
        res.writeHead(403);
        res.end();
        return;
      }
      const upstream = http.request({
        host: '127.0.0.1',
        port: plainPort,
        path: target.pathname + target.search,
        method: req.method,
        headers: { ...req.headers, host: target.host },
      }, (response) => {
        res.writeHead(response.statusCode || 502, response.headers);
        response.pipe(res);
      });
      upstream.on('error', () => {
        if (!res.headersSent) res.writeHead(502);
        res.end();
      });
      req.pipe(upstream);
    }));
    tunnel.on('connect', (req, client, head) => {
      const [host, port] = (req.url || '').split(':');
      if (!hosts.includes(host) || Number(port) !== tlsPort) {
        client.end('HTTP/1.1 403 Forbidden\r\n\r\n');
        return;
      }
      const target = net.connect(tlsPort, '127.0.0.1', () => {
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        if (head.length) target.write(head);
        target.pipe(client);
        client.pipe(target);
      });
      sockets.add(target);
      target.on('close', () => sockets.delete(target));
      target.on('error', () => client.destroy());
      client.on('error', () => target.destroy());
      client.on('close', () => target.destroy());
    });
    const tunnelPort = await listen(tunnel);
    backend = await startFixture(
      `zev_session_browser_fixture:start_https(${backendPort},${tlsPort},${smallPort}).`,
      'SESSION_HTTPS_READY',
    );

    // Wire checks validate the generated certificate and its hostname. Only
    // disposable browser contexts ignore certificate trust; no global bypass.
    const wire = (pathname: string, method = 'GET', headers: http.OutgoingHttpHeaders = {}, body = '') =>
      new Promise<WireResponse>((resolve, reject) => {
        const request = https.request({
          hostname: '127.0.0.1',
          port: tlsPort,
          servername: 'api.zev.test',
          ca: tls.cert,
          path: pathname,
          method,
          headers: { host: `api.zev.test:${tlsPort}`, ...headers },
        }, (response) => {
          let text = '';
          response.on('data', (chunk) => text += chunk);
          response.on(
            'end',
            () => resolve({ status: response.statusCode || 502, headers: response.headers, body: text }),
          );
        });
        request.setTimeout(10000, () => request.destroy(Error('Wire request timed out')));
        request.on('error', reject);
        request.end(body);
      });
    const count = async () => JSON.parse((await wire('/test/stats')).body).sessions;
    const before = await count();
    for (
      const [origin, method, header, status] of [
        [good, 'POST', 'content-type,x-csrf-token', 204],
        [evil, 'POST', 'x-csrf-token', 403],
        [good, 'DELETE', 'x-csrf-token', 403],
        [good, 'POST', 'authorization', 403],
      ] as const
    ) {
      const response = await wire('/lax/api/preferences', 'OPTIONS', {
        origin,
        'access-control-request-method': method,
        'access-control-request-headers': header,
      });
      assertEquals(response.status, status);
      assert(!response.headers['set-cookie']);
      assertMatch(response.headers.vary || '', /Origin/);
    }
    assertEquals(await count(), before, 'Preflights must not allocate sessions');
    const bootstrap = await wire('/lax/api/session');
    const cookie = bootstrap.headers['set-cookie']![0].split(';')[0];
    const token = JSON.parse(bootstrap.body).csrf;
    credentials.add(cookie.split('=')[1]);
    credentials.add(token);
    const auth = { cookie, origin: good, 'x-csrf-token': token, 'content-type': 'application/json' };
    const beforeEarly = await count();
    for (const origin of [good, evil]) {
      const response = await new Promise<string>((resolve, reject) => {
        const socket = net.connect(smallPort, '127.0.0.1');
        let received = '';
        socket.on('connect', () =>
          socket.write(
            'POST /test/early-limit HTTP/1.1\r\n' +
              'host: api.zev.test\r\norigin: ' + origin + '\r\ncontent-length: 8\r\n' +
              'connection: close\r\n\r\n1',
          ));
        socket.on('data', (data) => received += data);
        socket.on('end', () => resolve(received));
        socket.on('error', reject);
        socket.setTimeout(2000, () => {
          socket.destroy();
          reject(Error('408 probe timed out'));
        });
      });
      assertMatch(response, /^HTTP\/1\.1 408 /);
      assertMatch(response, /vary: Origin/i);
      assertEquals(/access-control-allow-origin:/i.test(response), origin === good);
      assertEquals(/access-control-allow-credentials:/i.test(response), origin === good);
      assert(!/set-cookie:/i.test(response));
    }
    assertEquals(await count(), beforeEarly, 'Early errors must not allocate sessions');
    for (const origin of [evil, hostile, 'null', good + '/']) {
      const response = await wire('/lax/api/preferences', 'POST', {
        ...auth,
        origin,
        forwarded: `host=api.zev.test;proto=https`,
        'x-forwarded-host': 'api.zev.test',
        'x-forwarded-proto': 'https',
        referer: good + '/',
      }, '{"team":"Forbidden"}');
      assertEquals(response.status, 403);
    }
    // Bypass the edge deliberately: forwarded headers alone still confer no trust.
    const direct = await new Promise<number | undefined>((resolve, reject) => {
      const req = http.request({
        host: '127.0.0.1',
        port: backendPort,
        path: '/lax/api/preferences',
        method: 'POST',
        headers: {
          ...auth,
          origin: evil,
          host: `api.zev.test:${tlsPort}`,
          forwarded: `host=api.zev.test;proto=https`,
          'x-forwarded-host': 'api.zev.test',
          'x-forwarded-proto': 'https',
        },
      }, (res) => {
        res.resume();
        res.on('end', () => resolve(res.statusCode));
      });
      req.on('error', reject);
      req.end('{"team":"Forbidden"}');
    });
    assertEquals(direct, 403);
    for (
      const headers of [
        { ...auth, cookie: cookie + '; ' + cookie },
        { ...auth, 'x-csrf-token': token + ', ' + token },
        { ...auth, origin: good + ', ' + evil },
        { cookie, origin: good, authorization: 'Bearer test-only' },
      ]
    ) {
      const response = await wire('/lax/api/preferences', 'POST', headers, '{"team":"Forbidden"}');
      assert([400, 403].includes(response.status));
    }
    const noOrigin: http.OutgoingHttpHeaders = { ...auth };
    delete noOrigin.origin;
    assertEquals((await wire('/lax/api/preferences', 'POST', noOrigin, '{"team":"Forbidden"}')).status, 403);
    assertEquals(
      (await wire(
        '/lax/api/preferences',
        'POST',
        { ...noOrigin, referer: good + '/form' },
        '{"team":"Referer"}',
      )).status,
      200,
    );

    for (const engine of engines(['chromium', 'webkit'])) {
      browser = await launch(engine, { proxy: { server: `http://127.0.0.1:${tunnelPort}` } });
      const context = await browser.newContext({ ignoreHTTPSErrors: true });
      const page = await context.newPage();
      const call = async (mode: string, endpoint: string, method = 'GET', csrf?: string, team?: string) => {
        const result = await page.evaluate(async ({ url, method, csrf, team }) => {
          const response = await fetch(url, {
            signal: AbortSignal.timeout(10000),
            method,
            credentials: 'include',
            headers: method === 'GET'
              ? {}
              : { 'Content-Type': 'application/json', ...(csrf ? { 'X-CSRF-Token': csrf } : {}) },
            ...(method === 'GET' ? {} : { body: JSON.stringify({ team }) }),
          });
          return {
            status: response.status,
            body: await response.text(),
            cache: response.headers.get('cache-control'),
          };
        }, { url: `${api}/${mode}/api/${endpoint}`, method, csrf, team });
        if (result.status === 200 && endpoint === 'session') credentials.add(JSON.parse(result.body).csrf);
        return result;
      };
      await page.goto(api + '/lax/form');
      await page.getByRole('button', { name: 'Save preference' }).click();
      await page.waitForURL(api + '/lax/api/preferences');
      assertEquals(JSON.parse((await page.locator('body').textContent()) || '').team, 'Research');
      const tokens: Record<string, string> = {};
      for (const mode of ['lax', 'strict', 'none']) {
        await page.goto(api + `/${mode}/form`);
        const response = await call(mode, 'session');
        tokens[mode] = JSON.parse(response.body).csrf;
        assertEquals(response.cache, 'no-store');
        const stored = (await context.cookies(api)).find((c) => c.name === `__Host-zev_https_${mode}`);
        assert(
          stored && stored.secure && stored.httpOnly && stored.path === '/' &&
            stored.domain === 'api.zev.test',
        );
        assertEquals(stored.sameSite.toLowerCase(), mode);
        credentials.add(stored.value);
        assert(!(await page.evaluate(() => document.cookie)).includes('__Host-zev_'));
      }
      assertEquals((await context.cookies(good)).filter((c) => c.name.startsWith('__Host-zev_')).length, 0);
      await page.goto(good);
      for (const mode of ['lax', 'strict', 'none']) {
        assertEquals((await call(mode, 'preferences', 'POST', tokens[mode], 'Same site')).status, 200);
      }
      assertEquals((await call('lax', 'preferences', 'POST', undefined, 'Forbidden')).status, 403);
      assertEquals((await call('lax', 'unavailable')).status, 503);
      // The full-size request is rejected before handlers or session middleware.
      const beforeLarge = events.length;
      const large = await call('lax', 'preferences', 'POST', tokens.lax, 'x'.repeat(1048577));
      assertEquals(large.status, 413);
      assertEquals(large.body, 'Payload Too Large');
      assert(events.slice(beforeLarge).some((e) => e.method === 'POST' && e.status === 413));
      assertEquals(JSON.parse((await call('lax', 'session')).body).team, 'Same site');
      const beforeSmall = await count();
      for (const origin of [good, evil]) {
        await page.goto(origin);
        const first = events.length;
        const allowed = origin === good;
        const result = await attempt(page, api + '/test/early-limit', {
          method: 'POST',
          headers: allowed
            ? { 'Content-Type': 'application/json', 'X-CSRF-Token': tokens.lax }
            : { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: allowed ? '123456789' : new URLSearchParams({ x: '1234567' }).toString(),
        });
        if (origin === good) assertEquals(result, { status: 413, body: 'Payload Too Large' });
        else assertEquals(result, 'blocked');
        assert(events.slice(first).some((e) => e.method === 'POST' && e.status === 413));
      }
      assertEquals(await count(), beforeSmall, 'Early 413 must not allocate sessions');
      await page.goto(good);
      const crash = await call('lax', 'crash', 'POST', tokens.lax);
      assertEquals(crash.status, 500);
      assertEquals(crash.body, 'Internal Server Error');
      // Rotate cookies at their first-party origin: WebKit may ignore a
      // replacement Set-Cookie from a frontend-origin fetch.
      await page.goto(api + '/lax/form');
      assertEquals((await call('lax', 'renew', 'POST', tokens.lax)).status, 200);
      assertEquals((await call('lax', 'preferences', 'POST', tokens.lax, 'Stale')).status, 403);
      const renewed = JSON.parse((await call('lax', 'session')).body);
      assertEquals(renewed.team, 'Renewed');
      const fresh = renewed.csrf;
      assertNotEquals(fresh, tokens.lax);
      tokens.lax = fresh;

      // Hostile same-site and cross-site simple forms can reach the server.
      // Assert the wire rejection AND unchanged data, not just a CORS error.
      for (const origin of [evil, hostile]) {
        await page.goto(origin);
        const first = events.length;
        assertEquals(
          await attempt(page, api + '/lax/api/preferences', {
            method: 'POST',
            headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
            body: new URLSearchParams({ csrf: fresh, team: 'Hostile' }).toString(),
          }),
          'blocked',
        );
        const request = events.slice(first).find((e) => e.method === 'POST');
        assert(request && request.status === 403);
        if (origin === evil) assert(request.cookies.includes('__Host-zev_https_lax'));
      }
      await page.goto(good);
      assertEquals(JSON.parse((await call('lax', 'session')).body).team, 'Renewed');

      await page.goto(outside);
      for (const mode of ['lax', 'strict', 'none']) {
        const first = events.length;
        const response = await call(mode, 'preferences', 'POST', tokens[mode], 'Cross site');
        const request = events.slice(first).find((e) => e.method === 'POST');
        assert(request, 'Allowed preflight must let the browser send the request');
        const sent = request.cookies.includes(`__Host-zev_https_${mode}`);
        if (mode !== 'none') {
          assert(!sent);
          assertEquals(response.status, 403);
        } else {
          assertEquals(response.status, sent ? 200 : 403);
          console.log(
            `${engine.name()}: SameSite=None cross-site cookie ${
              sent ? 'sent' : 'blocked by browser policy'
            }; response ${response.status}.`,
          );
        }
      }
      await page.goto(api + '/lax/form');
      assertEquals((await call('lax', 'reset', 'POST', fresh)).status, 200);
      assert(!(await context.cookies(api)).some((c) => c.name === '__Host-zev_https_lax'));
      assertEquals((await call('lax', 'preferences', 'POST', fresh, 'Stale')).status, 403);

      const first = events.length;
      await page.goto(`http://api.zev.test:${plainPort}/strict/form`);
      const insecure = events.slice(first).find((e) => e.path === '/strict/form');
      assert(insecure && !insecure.secure && !insecure.cookies.some((c) => c.startsWith('__Host-zev_')));
      console.log(
        `PASS ${engine.name()} ${browser.version()}: HTTPS forms, cookie scope/flags, same-site and cross-site requests, CORS errors, renewal, logout, and HTTP downgrade.`,
      );
      await context.close();
      await browser.close();
      browser = undefined;
    }
    await sleep(100);
    for (const value of credentials) {
      assert(!backend.log().includes(value), 'Credentials must be absent from captured server diagnostics');
    }
    assert(!backend.log().includes('private_context'), 'Exception context must be omitted');
    console.log(
      'PASS: certificate hostname verification, preflight without sessions, proxy trust, malformed requests, and redacted server diagnostics.',
    );
  } finally {
    try {
      await browser?.close();
    } finally {
      try {
        await backend?.stop();
      } finally {
        for (const socket of sockets) socket.destroy();
        await Promise.all(
          servers.map((server) => new Promise<void>((resolve) => server.close(() => resolve()))),
        );
        await Deno.remove(work, { recursive: true });
      }
    }
  }
}
