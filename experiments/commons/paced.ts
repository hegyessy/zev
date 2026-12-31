// Exercise all three apps against a shared clock. Do not drop scheduled
// commands or restart the clock after slow rounds. Record missed deadlines.
import { assertEquals } from '@std/assert';
import { isolated, pause, start } from './lab.ts';
import { attr, cohort, connect } from './live.ts';

const now = () => performance.now();
const delay = async (due: number) => {
  await pause(Math.max(0, due - now()));
  return Math.round(now() - due);
};
await isolated(async (dir) => {
  const server = await start(dir);
  const routes = ['/pulse', '/pulse/edge', '/pulse/api', '/pulse/jobs'];
  try {
    await cohort(
      256,
      (i) => i < 96 ? connect('/world') : i < 128 ? connect('/board', i < 102) : connect(routes[i % 4]),
      async (pages) => {
        const boats = pages.slice(0, 96), board = pages.slice(96, 128), dash = pages.slice(128);
        const status = await server.command('status');
        assertEquals(status.streams, 256);
        await Promise.all(boats.map((c) => c.until((h) => +attr(h, 'map', 'nearby') === 95)));
        const origin = now() + 100;
        const records: object[] = [];
        async function run(app: string, n: number, period: number, action: (i: number) => Promise<void>) {
          for (let i = 0; i < n; i++) {
            const due = origin + i * period;
            const late_ms = await delay(due);
            const start = now();
            await action(i);
            const duration_ms = Math.round(now() - start);
            records.push({ app, round: i + 1, late_ms, duration_ms, deadline_missed: now() > due + period });
          }
        }
        await Promise.all([
          run('world', 150, 200, async (i) => {
            await Promise.all(boats.map((c) => c.send('move', { dir: i % 2 ? 'south' : 'north' })));
            const rev = Math.max(...boats.map((c) => +c.field('map', 'rev')));
            await Promise.all(boats.map((c) => c.until((h) => +attr(h, 'map', 'rev') === rev)));
            for (const c of boats) assertEquals(+c.field('map', 'y'), i % 2 ? 3 : 2);
          }),
          run('board', 30, 1000, async (i) => {
            const targets = i % 2
              ? ['todo', 'todo', 'todo', 'doing', 'doing', 'done']
              : ['doing', 'doing', 'doing', 'done', 'done', 'todo'];
            await Promise.all(targets.map((to, j) =>
              board[j].send('move', {
                id: String(j + 1),
                rev: board[j].field('task-' + (j + 1), 'rev'),
                to,
              })
            ));
            await Promise.all(
              board.map((c) => c.until((h) => +attr(h, 'board', 'version') === 6 + 6 * (i + 1))),
            );
            for (const c of board.slice(0, 6)) assertEquals(c.html().includes('Card moved.'), true);
          }),
          run('pulse', 30, 1000, async (i) => {
            await server.command('all');
            await Promise.all(dash.map((c) =>
              c.until((h) =>
                ['edge', 'api', 'jobs']
                  .filter((s) => c.path === '/pulse' || c.path.endsWith('/' + s))
                  .every((s) => +attr(h, s, 'count') === 10000 * (i + 1))
              )
            ));
          }),
        ]);
        assertEquals((await server.command('status')).streams, 256);
        for (const row of records) console.log(JSON.stringify(row));
      },
    );
    for (let j = 0; j < 100; j++) {
      const end = await server.command('status');
      if (!end.streams && !end.subscribers && !end.players) {
        console.log(JSON.stringify({ app: 'cleanup', ...end }));
        return;
      }
      await pause(50);
    }
    throw Error('active sessions after disconnect');
  } finally {
    await server.stop();
  }
});
