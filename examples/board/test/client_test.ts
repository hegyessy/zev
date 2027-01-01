import { assertEquals } from '@std/assert';
import { engines, launch } from '../../../tools/browser/harness.ts';
import { fixture } from './edge.ts';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test('bundled client reconciles an unknown write in ' + engine.name(), async () => {
    const site = await fixture();
    const browser = await launch(engine).catch(async (e) => {
      await site.close();
      throw e;
    });
    try {
      const page = await browser.newPage({ ignoreHTTPSErrors: true });
      await page.goto(site.origin);
      // A separate connection witnesses the committed write while the TLS
      // proxy is dropping downstream bytes. Then crash the service.
      await page.exposeFunction('interrupt', async () => {
        const witness = new WebSocket(site.native);
        witness.onopen = () =>
          witness.send(JSON.stringify({
            id: 1,
            op: 'join',
            topic: 'board',
            token: site.token,
          }));
        const joined = Promise.withResolvers<void>();
        const committed = Promise.withResolvers<void>();
        witness.onmessage = (e) => {
          const frame = JSON.parse(e.data);
          if (frame.id === 1 && frame.ok) joined.resolve();
          if (frame.seq && frame.state.revision === 1) committed.resolve();
        };
        await joined.promise;
        site.interrupt();
        void committed.promise.then(async () => {
          witness.close();
          await site.restart();
        });
      });
      const result = await page.evaluate(async ({ path, token }) => {
        const { connect }: typeof import('../../../apps/zev_websocket/priv/zev-socket.js') = await import(
          path
        );
        const response = await fetch('/login', { method: 'POST', body: token });
        if (!response.ok) throw Error('login failed');
        let count = 0;
        let checks = 0;
        const snapshots: unknown[] = [];
        const ready = Promise.withResolvers<void>();
        const resumed = Promise.withResolvers<void>();
        const closed = Promise.withResolvers<number>();
        const client = connect(location.origin.replace('https:', 'wss:') + '/socket', {
          retries: 8,
          async check() {
            checks++;
            const r = await fetch('/board', { signal: AbortSignal.timeout(2000) });
            if (r.status === 401) return false;
            if (!r.ok) throw Error('temporarily offline');
            return true;
          },
          onStatus(s, code) {
            if (s === 'closed') closed.resolve(code!);
          },
        });
        const board = client.join('board', {}, {
          onState(state) {
            snapshots.push(state);
          },
          onStatus(status) {
            if (status === 'ready') {
              count++;
              if (count === 1) ready.resolve();
              else resumed.resolve();
            }
          },
        });
        let timer;
        try {
          return await Promise.race([
            (async () => {
              await ready.promise;
              await (globalThis as unknown as { interrupt: () => Promise<void> }).interrupt();
              const key = crypto.randomUUID();
              const outcome = await board.send({ op: 'move', revision: 0, column: 'doing', key });
              await resumed.promise;
              const receipt = await board.send({ op: 'receipt', key });
              const current = await (await fetch('/board')).json();
              await fetch('/logout', { method: 'POST', body: '' });
              const pending = await board.send({
                op: 'move',
                revision: 1,
                column: 'done',
                key: crypto.randomUUID(),
              });
              return {
                outcome,
                receipt,
                current,
                pending,
                first: snapshots[0],
                last: snapshots.at(-1),
                stopped: await closed.promise,
                checked: checks > 0,
              };
            })(),
            new Promise<never>((_, fail) =>
              timer = setTimeout(() => fail(Error('recovery timed out')), 30000)
            ),
          ]);
        } finally {
          clearTimeout(timer);
          client.close();
        }
      }, { path: '/zev-socket.js', token: site.token });
      const moved = { revision: 1, column: 'doing' };
      assertEquals(result, {
        outcome: { ok: null },
        receipt: { ok: true, board: moved },
        current: moved,
        pending: { ok: null },
        first: { revision: 0, column: 'todo' },
        last: moved,
        stopped: 4401,
        checked: true,
      });
    } finally {
      await browser.close();
      await site.close();
    }
  });
}
