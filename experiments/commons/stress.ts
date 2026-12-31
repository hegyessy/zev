// Real cookie sessions and Zev Live streams. No simulated DOM or rendering.
import { assert, assertEquals } from '@std/assert';
import { isolated, pause, start } from './lab.ts';
import { attr, cohort, connect, type Session } from './live.ts';

type Lab = Awaited<ReturnType<typeof start>>;
const now = () => performance.now();
const round = (x: number) => Math.round(x * 10) / 10;
const log = (row: object) => console.log(JSON.stringify(row));

async function idle(lab: Lab) {
  for (let i = 0; i < 100; i++) {
    const { streams, subscribers, players } = await lab.command('status');
    if (streams === 0 && subscribers === 0 && players === 0) return;
    await pause(50);
  }
  throw Error('sessions did not drain');
}

function measure(clients: Session[]) {
  clients.forEach((c) => c.reset());
  const start = now();
  return (receipts: number[] = []) => {
    const { frames, bytes, reached } = clients.reduce((sum, c) => {
      const t = c.counters();
      return {
        frames: sum.frames + t.frames,
        bytes: sum.bytes + t.bytes,
        reached: sum.reached + Number(t.frames > 0),
      };
    }, { frames: 0, bytes: 0, reached: 0 });
    receipts.sort((a, b) => a - b);
    return {
      sessions: clients.length,
      frames,
      kib: round(bytes / 1024),
      reached,
      all_ms: round(now() - start),
      ack_p95_ms: receipts.length ? round(receipts[Math.ceil(.95 * receipts.length) - 1] - start) : undefined,
    };
  };
}

async function world(clients: Session[]) {
  const n = clients.length, movers = clients.slice(0, 16);
  const move = (dir: string) => Promise.all(movers.map((c) => c.send('move', { dir })));
  const ready = (split: boolean) =>
    Promise.all(
      clients.map((c, i) =>
        c.until((html) =>
          +attr(html, 'map', 'zone') === Number(split && i < 16) &&
          +attr(html, 'map', 'nearby') === (split ? (i < 16 ? 16 : n - 16) : n) - 1
        )
      ),
    );
  await ready(false);
  assertEquals(new Set(clients.map((c) => c.field('map', 'guest'))).size, n);
  for (const split of [false, true]) {
    if (split) {
      for (let i = 0; i < 5; i++) await move('east');
      await ready(true);
      await pause(60);
    }
    const target = split ? movers : clients;
    for (const dir of ['north', 'south', 'north', 'south']) {
      const finish = measure(clients);
      const receipts = await move(dir);
      // Every mover receives a commit snapshot. The highest revision is
      // the last operation in this zone. Every observer must see it too.
      const rev = Math.max(...movers.map((c) => Number(c.field('map', 'rev'))));
      await Promise.all(target.map((c) => c.until((h) => +attr(h, 'map', 'rev') === rev)));
      const result = finish(receipts);
      assertEquals(result.reached, target.length);
      for (const c of movers) assertEquals(+c.field('map', 'y'), dir === 'north' ? 2 : 3);
      log({ app: 'world', mode: split ? 'separate' : 'together', moves: 16, ...result });
    }
    if (split) {
      await pause(80);
      for (const c of clients.slice(16)) assertEquals(c.counters().frames, 0);
    }
  }
}

async function board(clients: Session[]) {
  const [reader, ...editors] = clients;
  const writers = editors.length;
  assertEquals(reader.field('board', 'role'), 'reader');
  for (const c of editors) assertEquals(c.field('board', 'role'), 'editor');
  await reader.send('create', { title: 'unauthorized', role: 'editor' });
  assert(reader.html().includes('Read-only access.'));
  let version = +reader.field('board', 'version');
  assertEquals(version, 6);
  const settle = () =>
    Promise.all(clients.map((c) => c.until((h) => +attr(h, 'board', 'version') === version)));
  const create = measure(clients);
  const ack = await Promise.all(
    editors.map((c, i) => c.send('create', { title: 'Field task ' + i + ' 🌊' })),
  );
  version += writers;
  await settle();
  const created = create(ack);
  assertEquals(reader.field('board', 'count'), String(version));
  for (let i = 0; i < writers; i++) assert(reader.html().includes('Field task ' + i + ' 🌊'));
  log({ app: 'board', mode: 'create', writes: writers, conflicts: 0, ...created });
  for (const same of [false, true]) {
    const moves = editors.map((_, i) => {
      const id = String(7 + (same ? 0 : i));
      return { id, rev: reader.field('task-' + id, 'rev'), to: same ? 'done' : 'doing' };
    });
    const finish = measure(clients);
    const receipts = await Promise.all(editors.map((c, i) => c.send('move', moves[i])));
    version += same ? 1 : writers;
    await settle();
    const result = finish(receipts);
    const winners = editors.filter((c) => c.html().includes('Card moved.')).length;
    const conflicts = editors.filter((c) => c.html().includes('Card changed.')).length;
    assertEquals(winners, same ? 1 : writers);
    assertEquals(winners + conflicts, writers);
    // Compare all three lanes and every card revision across readers and writers.
    const layout = (c: Session) =>
      Array.from(
        c.html().matchAll(/<(?:section|article) [^>]+>/g),
        ([tag]) => [tag.match(/ id="([^"]+)"/)?.[1], tag.match(/ data-rev="([^"]+)"/)?.[1]],
      );
    const expected = layout(reader);
    for (const c of editors) assertEquals(layout(c), expected);
    for (const m of moves) {
      const lane = reader.html().split('id="' + m.to + '"')[1].split('</section>')[0];
      assert(lane.includes('id="task-' + m.id + '"'));
      assert(reader.field('task-' + m.id, 'rev') !== m.rev);
    }
    log({ app: 'board', mode: same ? 'same' : 'separate', writes: winners, conflicts, ...result });
  }
}

const services = ['edge', 'api', 'jobs'];
const paths = ['/pulse', ...services.map((s) => '/pulse/' + s)];
async function pulse(clients: Session[], lab: Lab) {
  for (const mode of ['edge', 'all']) {
    const check = clients.map((c) =>
      services.filter((s) =>
        (c.path === '/pulse' || c.path.endsWith('/' + s)) && (s === mode || mode === 'all')
      )
        .map((id) => ({ id, total: +c.field(id, 'count') + 10000 }))
    );
    const finish = measure(clients);
    const { records, ingest_us } = await lab.command(mode);
    await Promise.all(
      clients.map((c, i) =>
        c.until((h) =>
          check[i].every(({ id, total }) =>
            +attr(h, id, 'count') === total && +attr(h, id, 'latest') === 10000 % 401
          )
        )
      ),
    );
    const result = finish();
    assertEquals(result.reached, check.filter((w) => w.length > 0).length);
    await pause(60);
    for (const [i, c] of clients.entries()) if (!check[i].length) assertEquals(c.counters().frames, 0);
    log({ app: 'pulse', mode, records, ingest_ms: ingest_us / 1000, ...result });
  }
}

await isolated(async (dir) => {
  const lab = await start(dir);
  try {
    for (const n of [32, 128, 256]) {
      await cohort(n, () => connect('/world'), world);
      await idle(lab);
      await cohort(n, (i) => connect(paths[i % 4]), (clients) => pulse(clients, lab));
      await idle(lab);
    }
    await cohort(65, (i) => connect('/board', i > 0), board);
    await idle(lab);
    log({ app: 'cleanup', ...await lab.command('status') });
  } finally {
    await lab.stop();
  }
});
