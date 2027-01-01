import { assertEquals } from '@std/assert';
import { sleep } from '../../../tools/browser/harness.ts';
import { fixture } from './edge.ts';

Deno.test('receipt failure rolls back the card and readiness tracks missing receipts', async () => {
  const site = await fixture();
  try {
    const base = site.native.replace('ws:', 'http:').replace('/native', '');
    const call = async (path: string, status: number, body?: string) => {
      const response = await fetch(base + path, {
        method: body ? 'POST' : 'GET',
        body,
        headers: { authorization: 'Bearer ' + site.token, 'content-type': 'application/json' },
        signal: AbortSignal.timeout(10000),
      });
      const json = await response.json();
      assertEquals(response.status, status);
      return json;
    };
    const move = JSON.stringify({ key: crypto.randomUUID(), column: 'doing', revision: 0 });
    const first = { column: 'doing', revision: 1 };
    await site.fault('reject');
    assertEquals(await call('/api/moves', 503, move), { error: 'unavailable' });
    assertEquals(await call('/api/board', 200), { column: 'todo', revision: 0 });
    await site.fault('allow');
    assertEquals(await call('/api/moves', 200, move), { result: 'applied', board: first });
    await site.fault('hide');
    assertEquals(await call('/ready', 503), { ready: false });
    assertEquals(await call('/api/moves', 503, move), { error: 'unavailable' });
    await site.fault('restore');
    assertEquals(await call('/ready', 200), { ready: true });
    assertEquals(await call('/api/moves', 200, move), { result: 'replayed', board: first });
    assertEquals(await call('/api/board', 200), first);
  } finally {
    await site.close();
  }
});

const pg = Deno.env.get('BOARD_TEST_PG_PORT');
if (pg) {
  Deno.test('PostgreSQL pool recovers after all database connections are lost', async () => {
    // Disconnect only this fixture's sockets. Never interrupt the server itself.
    const hostname = '127.0.0.1';
    const listener = Deno.listen({ hostname, port: 0 });
    const active = new Set<Deno.TcpConn>();
    const tasks = new Set<Promise<void>>();
    let offline = false;
    function close(conn: Deno.TcpConn) {
      if (!active.delete(conn)) return;
      try {
        conn.close();
      } catch (err) {
        if (!(err instanceof Deno.errors.BadResource)) throw err;
      }
    }
    async function relay(client: Deno.TcpConn) {
      active.add(client);
      let backend;
      try {
        if (offline) return;
        backend = await Deno.connect({ hostname, port: Number(pg) });
        active.add(backend);
        if (offline || !active.has(client)) return;
        await Promise.race([
          client.readable.pipeTo(backend.writable),
          backend.readable.pipeTo(client.writable),
        ]);
      } catch {
        // A simulated disconnect rejects both pipes.
      } finally {
        close(client);
        if (backend) close(backend);
      }
    }
    const serving = (async () => {
      for await (const client of listener) {
        const task = relay(client);
        tasks.add(task);
        void task.finally(() => tasks.delete(task));
      }
    })();
    try {
      const site = await fixture({ databasePort: listener.addr.port });
      try {
        const base = site.native.replace('ws:', 'http:').replace('/native', '');
        const move = () =>
          fetch(base + '/api/moves', {
            method: 'POST',
            headers: { authorization: 'Bearer ' + site.token, 'content-type': 'application/json' },
            body: command,
            signal: AbortSignal.timeout(10000),
          });
        const command = JSON.stringify({ key: crypto.randomUUID(), column: 'done', revision: 0 });
        const board = { column: 'done', revision: 1 };
        assertEquals(await (await move()).json(), { result: 'applied', board });
        const fullPool = async () => {
          const end = performance.now() + 15000;
          while (active.size !== 8 && performance.now() < end) await sleep(100);
          // Both relay endpoints for each of the four pool connections.
          assertEquals(active.size, 8);
        };
        await fullPool();
        offline = true;
        for (const conn of active) close(conn);
        const ready = async () => {
          const r = await fetch(base + '/ready', { signal: AbortSignal.timeout(10000) });
          assertEquals(await r.json(), { ready: r.ok });
          return r.status;
        };
        // Keep the relay down beyond the 30-second supervisor restart window.
        const until = performance.now() + (Deno.env.get('BOARD_SOAK') === '1' ? 60000 : 0);
        do {
          assertEquals(await ready(), 503);
          const failed = await move();
          assertEquals(failed.status, 503);
          assertEquals(await failed.json(), { error: 'unavailable' });
          if (performance.now() >= until) break;
          await sleep(1000);
        } while (true);
        offline = false;
        const deadline = performance.now() + 15000;
        while ((await ready()) === 503 && performance.now() < deadline) {
          await new Promise((resolve) => setTimeout(resolve, 250));
        }
        assertEquals(await ready(), 200);
        await fullPool();
        assertEquals(await (await move()).json(), { result: 'replayed', board });
      } finally {
        offline = false;
        await site.close();
      }
    } finally {
      listener.close();
      await serving;
      offline = true;
      for (const conn of active) close(conn);
      await Promise.all(tasks);
    }
  });
}
