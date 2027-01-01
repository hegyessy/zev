import { assert, assertEquals } from '@std/assert';
import { engines, launch } from '../../../tools/browser/harness.ts';
import { fixture } from './edge.ts';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test('durable recovery over TLS in ' + engine.name(), async () => {
    const site = await fixture();
    const browser = await launch(engine).catch(async (e) => {
      await site.close();
      throw e;
    });
    const native = new WebSocket(site.native);
    const signal = AbortSignal.timeout(30000);
    const joined = Promise.withResolvers<number>();
    const committed = Promise.withResolvers<number>();
    native.onopen = () =>
      native.send(JSON.stringify({ id: 1, op: 'join', topic: 'board', token: site.token }));
    native.onmessage = (event) => {
      const msg = JSON.parse(event.data);
      if (msg.id === 1 && msg.ok) joined.resolve(msg.state.revision);
      if (msg.seq) {
        native.send(JSON.stringify({ seen: msg.seq }));
        if (msg.state.revision === 1) committed.resolve(1);
      }
    };
    signal.onabort = () => joined.reject(signal.reason);
    try {
      assertEquals(await joined.promise, 0);
      const page = await browser.newPage({ ignoreHTTPSErrors: true });
      await page.goto(site.origin);
      await page.exposeFunction('loseReply', site.interrupt);
      const key = crypto.randomUUID();
      const first = await page.evaluate(async ({ token, key }) => {
        const initial = (await fetch('/board')).status;
        const login = (await fetch('/login', { method: 'POST', body: token })).status;
        const socket = new WebSocket(location.origin.replace('https:', 'wss:') + '/socket');
        const join = { id: 1, op: 'join', topic: 'board' };
        await new Promise<void>((ok, fail) => {
          socket.onopen = () => ok();
          socket.onerror = () => fail(Error('browser handshake failed'));
        });
        const cap = await new Promise<boolean>((resolve) => {
          const extra = new WebSocket(socket.url);
          extra.onerror = () => resolve(true);
          extra.onopen = () => {
            extra.close();
            resolve(false);
          };
        });
        const http = (await fetch('/board')).status;
        function send(frame: unknown) {
          return new Promise<Record<string, unknown>>((resolve, reject) => {
            socket.onclose = () => reject(Error('early close'));
            socket.onmessage = (event) => resolve(JSON.parse(event.data));
            socket.send(JSON.stringify(frame));
          });
        }
        const mixed = await send({ ...join, token });
        const start = await send(join);
        socket.onclose = null;
        socket.onmessage = () => document.title = 'unexpected reply';
        await (globalThis as unknown as { loseReply: () => Promise<void> }).loseReply();
        socket.send(JSON.stringify({ id: 2, op: 'move', key, revision: 0, column: 'doing' }));
        return { initial, login, cap, http, mixed: mixed.error, start: start.ok };
      }, { token: site.token, key });
      assertEquals(first, { initial: 401, login: 200, cap: true, http: 200, mixed: 'invalid', start: true });
      signal.throwIfAborted();
      signal.onabort = () => committed.reject(signal.reason);
      assertEquals(await committed.promise, 1);
      assertEquals(await page.title(), 'Board API');
      const [cookie] = await page.context().cookies();
      assert(cookie.secure && cookie.httpOnly && cookie.name.startsWith('__Host-'));
      await site.restart();
      const result = await page.evaluate(async (key) => {
        const current = await (await fetch('/board')).json();
        const ws = new WebSocket(location.origin.replace('https:', 'wss:') + '/socket');
        await new Promise<void>((ok, fail) => {
          ws.onopen = () => ok();
          ws.onerror = () => fail(Error('rejoin handshake failed'));
        });
        function send(id: number, frame: Record<string, unknown>) {
          return new Promise<Record<string, unknown>>((resolve, reject) => {
            ws.onmessage = (e) => {
              const data = JSON.parse(e.data);
              if (data.seq) ws.send(JSON.stringify({ seen: data.seq }));
              if (data.id === id) resolve(data);
            };
            ws.onclose = () => reject(Error('unexpected close'));
            ws.send(JSON.stringify({ id, ...frame }));
          });
        }
        const resumed = await send(1, { op: 'join', topic: 'board' });
        const receipt = await send(2, { op: 'receipt', key });
        const move = { op: 'move', key, revision: 0, column: 'doing' };
        const replay = await send(3, move);
        const changed = await send(4, { ...move, column: 'done' });
        const stale = await send(5, { ...move, key: crypto.randomUUID() });
        const logout = (await fetch('/logout', { method: 'POST', body: '' })).status;
        const closed = new Promise<number>((ok) => ws.onclose = (e) => ok(e.code));
        ws.send(JSON.stringify({ ...move, key: crypto.randomUUID(), id: 6, revision: 1 }));
        return {
          current,
          resumed: resumed.state,
          receipt: receipt.board,
          replay: replay.result,
          changed: changed.error,
          stale: stale.error,
          logout,
          code: await closed,
          status: (await fetch('/board')).status,
        };
      }, key);
      const moved = { revision: 1, column: 'doing' };
      assertEquals(result, {
        current: moved,
        resumed: moved,
        receipt: moved,
        replay: 'replayed',
        changed: 'key_reused',
        stale: 'conflict',
        logout: 200,
        code: 4401,
        status: 401,
      });
      await site.restart();
      // Reinstall the old cookie to verify server-side revocation after reboot.
      await page.context().addCookies([cookie]);
      assertEquals(await page.evaluate(() => fetch('/board').then((r) => r.status)), 401);
      const final = await page.evaluate(async (token) => {
        await fetch('/login', { method: 'POST', body: token });
        return await (await fetch('/board')).json();
      }, site.token);
      assertEquals(final, moved);
      await site.revoke();
      assertEquals(await page.evaluate(() => fetch('/board').then((r) => r.status)), 401);
    } finally {
      signal.onabort = null;
      native.close();
      await browser.close();
      await site.close();
    }
  });
}

Deno.test('native admission releases on disconnect and rechecks grants', async () => {
  const site = await fixture();
  const sockets: WebSocket[] = [];
  const connect = () =>
    new Promise<WebSocket | null>((resolve) => {
      const ws = new WebSocket(site.native);
      sockets.push(ws);
      ws.onopen = () => resolve(ws);
      ws.onerror = () => resolve(null);
    });
  try {
    const pending = await connect();
    assert(pending);
    assertEquals(await connect(), null);
    const closed = new Promise<void>((resolve) => pending.onclose = () => resolve());
    pending.close();
    await closed;
    let socket = await connect();
    for (let n = 0; !socket && n < 6; n++) {
      await new Promise((resolve) => setTimeout(resolve, 25));
      socket = await connect();
    }
    assert(socket);
    const live = socket;
    const accepted = new Promise<boolean>((resolve) =>
      live.onmessage = (e) => resolve(JSON.parse(e.data).ok)
    );
    live.send(JSON.stringify({ id: 1, op: 'join', topic: 'board', token: site.token }));
    assert(await accepted);
    await site.revoke();
    const ended = new Promise<number>((resolve) => live.onclose = (e) => resolve(e.code));
    live.send(JSON.stringify({ id: 2, op: 'receipt', key: crypto.randomUUID() }));
    assertEquals(await ended, 4401);
    const ready = async () => {
      const response = await fetch(site.native.replace('ws:', 'http:').replace('/native', '/ready'));
      await response.body?.cancel();
      return response.status;
    };
    await site.suspendGrants();
    assertEquals(await ready(), 503);
    await site.restoreGrants();
    assertEquals(await ready(), 200);
  } finally {
    for (const socket of sockets) socket.close();
    await site.close();
  }
});
