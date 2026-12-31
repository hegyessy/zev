// Additional workload for in-place subscription changes. Keep it outside the
// original timing runs so the populations and offered work remain unchanged.
import { assertEquals, assertRejects } from '@std/assert';
import { isolated, pause, start } from './lab.ts';
import { attr, cohort, connect } from './live.ts';

Deno.test('switch 256 subscribers without reconnecting or leaking an old feed', () =>
  isolated(async (dir) => {
    const server = await start(dir);
    async function drained() {
      for (let i = 0; i < 100; i++) {
        const { players, streams, subscribers } = await server.command(
          'status',
        );
        if (players === 0 && streams === 0 && subscribers === 0) return;
        await pause(50);
      }
      throw Error('connections did not drain');
    }
    try {
      await assertRejects(
        () =>
          cohort(
            16,
            (i) => i === 4 ? Promise.reject(Error('missing peer')) : connect('/world'),
            () => Promise.reject(Error('unexpected run')),
          ),
        Error,
        'missing peer',
      );
      await drained();
      await cohort(256, () => connect('/pulse'), async (clients) => {
        // Each connection has a transport subscriber and a component subscriber.
        const initial = await server.command('status');
        assertEquals(initial.subscribers, 512);
        for (let round = 1; round <= 6; round++) {
          const edge = (i: number) => (i + round) % 2 === 0;
          const start = performance.now();
          const times = await Promise.all(
            clients.map((c, i) => c.send('watch', { path: edge(i) ? '/pulse/edge' : '/pulse/api' })),
          );
          times.sort((a, b) => a - b);
          for (const [i, c] of clients.entries()) {
            assertEquals(c.html().includes('id="edge"'), edge(i));
            assertEquals(c.html().includes('id="api"'), !edge(i));
            assertEquals(
              c.field(edge(i) ? 'edge' : 'api', 'count'),
              String(edge(i) ? (round - 1) * 10000 : 0),
            );
            c.reset();
          }
          const { streams, subscribers } = await server.command('status');
          assertEquals([streams, subscribers], [256, initial.subscribers]);
          await server.command('edge');
          await Promise.all(
            clients.filter((_, i) => edge(i)).map((c) =>
              c.until((h) => +attr(h, 'edge', 'count') === round * 10000)
            ),
          );
          await pause(60);
          const reached = clients.filter((c) => c.counters().frames > 0).length;
          assertEquals(reached, 128);
          console.log(
            JSON.stringify({
              round,
              ack_p95_ms: times[Math.ceil(.95 * times.length) - 1] - start,
              all_ms: times.at(-1)! - start,
              reached,
              streams,
              subscribers,
            }),
          );
        }
      });
      await drained();
    } finally {
      await server.stop();
    }
  }));
