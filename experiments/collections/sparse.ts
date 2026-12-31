// Repeat the six-writer workload on a full Commons board over Live.
// Seed through the editor before connecting the measured cohort.
import { assert, assertEquals } from '@std/assert';
import { isolated, pause, start } from '../commons/lab.ts';
import { attr, cohort, connect, type Session } from '../commons/live.ts';

const mode = Deno.env.get('COLLECTIONS');
const rounds = 30, sessions = 65;
const version = (n: number) => (h: string) => +attr(h, 'board', 'version') === n;
const layout = (c: Session) =>
  Array.from(c.html().matchAll(/<(?:section|article) [^>]+>|<h3>.*?<\/h3>/g), ([tag]) => tag);
await isolated(async (dir) => {
  const server = await start(dir);
  try {
    await cohort(14, () => connect('/board', true), async (clients) => {
      for (let wave = 0; wave < 11; wave++) {
        await Promise.all(
          clients.map((c, i) => c.send('create', { title: 'Plot ' + (wave * 14 + i) + ' 🌊' })),
        );
      }
      await Promise.all(clients.map((c) => c.until(version(160))));
    });
    for (let i = 0; i < 100 && (await server.command('status')).streams; i++) await pause(30);
    await cohort(sessions, (i) => connect('/board', i > 0), async (clients) => {
      const [reader, ...editors] = clients;
      assertEquals((await server.command('status')).streams, sessions);
      assertEquals(reader.field('board', 'count'), '160');
      const lanes = Array.from(
        { length: 160 },
        (_, i) => i === 5 ? 'done' : i === 3 || i === 4 ? 'doing' : 'todo',
      );
      clients.forEach((c) => c.reset());
      await server.command('observe');
      const times: number[] = [];
      let missed = 0;
      const start = performance.now() + 100;
      for (let wave = 0; wave < rounds; wave++) {
        const due = start + wave * 100;
        await pause(Math.max(0, due - performance.now()));
        const moves = editors.slice(0, 6).map((c, i) => {
          const j = (6 * wave + i) % 160;
          const id = String(j + 1);
          const to = lanes[j] === 'doing' ? 'todo' : 'doing';
          lanes[j] = to;
          return { id, rev: c.field('task-' + id, 'rev'), to };
        });
        const t = performance.now();
        await Promise.all(moves.map((move, i) => editors[i].send('move', move)));
        await Promise.all(clients.map((c) => c.until(version(160 + 6 * (wave + 1)))));
        times.push(performance.now() - t);
        if (performance.now() > due + 100) missed++;
      }
      const metrics = await server.command('metrics');
      const vm = await server.command('status');
      const sum = (k: string) => clients.reduce((s, c) => s + (c.counters() as Record<string, number>)[k], 0);
      const sample = {
        app: 'sparse',
        mode,
        rounds,
        sessions,
        missed,
        metrics,
        vm,
        frames: sum('frames'),
        bytes: sum('bytes'),
        keyed: sum('keyed'),
        full: sum('full'),
        parse_ms: sum('parse_ms'),
        client_ms: sum('client_ms'),
      };
      assertEquals(sample.keyed > 0, mode === 'live');
      // Two fresh connections read the store again under both roles.
      await cohort(2, (i) => connect('/board', i === 1), async ([observer, writer]) => {
        await Promise.all([observer, writer].map((c) => c.until(version(340))));
        const expected = layout(writer);
        assertEquals(expected, layout(observer));
        assertEquals(reader.html(), observer.html());
        for (const c of editors) assertEquals(layout(c), expected);
        const seen = Array.from(reader.html().matchAll(/<section [^>]+>|<article [^>]+>/g), ([tag]) => tag);
        let lane = '', count = 0;
        for (const tag of seen) {
          if (tag.startsWith('<section')) lane = tag.match(/ id="([^"]+)"/)![1];
          else {
            const id = +tag.match(/data-id="(\d+)"/)![1];
            assertEquals(lanes[id - 1], lane);
            count++;
          }
        }
        assertEquals(count, 160);
        assert(!reader.html().includes('move-1'));
      });
      times.sort((a, b) => a - b);
      console.log(JSON.stringify({ ...sample, p50_ms: times[14], p95_ms: times[28] }));
    });
    for (let i = 0; i < 100; i++) {
      const { streams, subscribers } = await server.command('status');
      if (!streams && !subscribers) return;
      await pause(50);
    }
    throw Error('board failed to drain');
  } finally {
    await server.stop();
  }
});
