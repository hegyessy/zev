import { assert, assertEquals } from '@std/assert';
import { engines, env, launch } from '../../tools/browser/harness.ts';

const base = env('ZEV_TEST_BASE');
const token = env('BOARD_FIXTURE');

Deno.test('ordinary requests cannot upgrade', async () => {
  for (const method of ['GET', 'HEAD']) {
    const response = await fetch(base + '/native', { method });
    await response.body?.cancel();
    assertEquals(response.status, 426);
    assertEquals(response.headers.get('upgrade'), 'websocket');
  }
});

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test('one-port board in ' + engine.name(), async () => {
    const browser = await launch(engine);
    const page = await browser.newPage();
    const native = new WebSocket(base.replace('http:', 'ws:') + '/native');
    const signal = AbortSignal.timeout(15000);
    const joined = Promise.withResolvers<number>();
    const moved = Promise.withResolvers<number>();
    native.onopen = () => native.send(JSON.stringify({ id: 1, op: 'join', topic: 'board', token }));
    native.onerror = () => joined.reject(Error('native connection failed'));
    native.onmessage = (e) => {
      const frame = JSON.parse(e.data);
      if (frame.id === 1 && frame.ok) joined.resolve(frame.state.revision);
      else if (frame.seq) {
        moved.resolve(frame.state.revision);
        native.send(JSON.stringify({ seen: frame.seq }));
      } else joined.reject(Error('unexpected native frame'));
    };
    signal.onabort = () => joined.reject(signal.reason);
    try {
      const revision = await joined.promise;
      await page.goto(base);
      const result = await page.evaluate(async ({ token, revision }) => {
        const statuses: number[] = [];
        async function http(path: string, method = 'GET', body?: string) {
          const res = await fetch(path, { method, body });
          statuses.push(res.status);
          return res;
        }
        await http('/board');
        await http('/login', 'POST', token);
        const current = await (await http('/board')).json();
        if (current.revision !== revision) throw Error('initial snapshot differs');
        await http('/socket');
        await http('/socket', 'HEAD');
        const url = location.origin.replace('http:', 'ws:') + '/socket';
        function connect(): Promise<WebSocket> {
          const socket = new WebSocket(url);
          return new Promise((resolve, reject) => {
            socket.onopen = () => resolve(socket);
            socket.onerror = () => reject(Error('connection refused'));
          });
        }
        function closed(socket: WebSocket): Promise<number> {
          return new Promise((resolve) => socket.onclose = (e) => resolve(e.code));
        }
        function request(
          socket: WebSocket,
          command: Record<string, unknown>,
        ): Promise<Record<string, unknown>> {
          return new Promise((resolve, reject) => {
            socket.onmessage = (e) => resolve(JSON.parse(e.data));
            socket.onclose = () => reject(Error('closed before reply'));
            socket.send(JSON.stringify(command));
          });
        }
        const join = { id: 1, op: 'join', topic: 'board' };
        const first = await connect();
        const capacity = await connect().then((s) => {
          s.close();
          return false;
        }, () => true);
        await http('/board');
        const mixed = await request(first, { ...join, token });
        const start = await request(first, join);
        const loss = closed(first);
        const command = { id: 2, op: 'move', revision, column: 'doing' };
        first.send(JSON.stringify({ ...command, lose_reply: true }));
        const close = await loss;
        // The server may still be processing the first socket's DOWN message.
        async function rejoin() {
          const check = await fetch('/board');
          if (!check.ok) throw Error('session no longer active');
          for (const delay of [20, 40, 80]) {
            try {
              return await connect();
            } catch {
              await new Promise((resolve) => setTimeout(resolve, delay + Math.random() * delay));
            }
          }
          return await connect();
        }
        const second = await rejoin();
        const resumed = await request(second, join);
        const stale = await request(second, command);
        await http('/logout', 'POST', '');
        const revoked = closed(second);
        second.send(JSON.stringify({ ...command, id: 3, revision: revision + 1, column: 'done' }));
        const denied = await revoked;
        await http('/board');
        const anonymous = await connect().then((s) => {
          s.close();
          return false;
        }, () => true);
        // Sign in again only to check the final board after the revoked write.
        await http('/login', 'POST', token);
        const final = await (await http('/board')).json();
        return { statuses, capacity, mixed, start, close, resumed, stale, denied, anonymous, final };
      }, { token, revision });
      assertEquals(result.statuses, [401, 200, 200, 403, 403, 200, 200, 401, 200, 200]);
      assert(result.capacity);
      assertEquals(result.mixed.error, 'invalid');
      assertEquals(result.start.ok, true);
      assertEquals(result.close, 1011);
      assertEquals(result.resumed.state, { revision: revision + 1, column: 'doing' });
      assertEquals(result.stale.error, 'conflict');
      assertEquals(result.denied, 1008);
      assert(result.anonymous);
      assertEquals(result.final, result.resumed.state);
      if (signal.aborted) throw signal.reason;
      signal.onabort = () => moved.reject(signal.reason);
      assertEquals(await moved.promise, revision + 1);
    } finally {
      signal.onabort = null;
      const closed = new Promise<void>((resolve) => native.onclose = () => resolve());
      native.close();
      if (native.readyState !== WebSocket.CLOSED) await closed;
      await browser.close();
    }
  });
}
