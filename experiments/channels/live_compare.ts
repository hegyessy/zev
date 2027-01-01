// From tools/browser, run with --config deno.json --frozen -A. Append --bridge
// to check both directions of the shared board on one server.
import { assert, assertEquals } from '@std/assert';
import { isolated, key, origin, pause, start } from '../commons/lab.ts';
import { attr, cohort, connect, type Session } from '../commons/live.ts';
import { closed, connect as socket, type Server, startServer } from './client.ts';
import { pace, targets } from './load.ts';

async function move(page: Session, fields: Record<string, string>, ackMs: number[]) {
  const sent = performance.now();
  ackMs.push(await page.send('move', fields) - sent);
}

async function sail(boats: Session[], round: number, ackMs: number[]) {
  const dir = round % 2 ? 'south' : 'north';
  await Promise.all(boats.map((c) => move(c, { dir }, ackMs)));
  // Each acknowledgement includes the mover's snapshot. The highest revision
  // is the last move in this zone, even if readers skipped intermediate views.
  const rev = Math.max(...boats.map((c) => +c.field('map', 'rev')));
  await Promise.all(boats.map((c) => c.until((h) => +attr(h, 'map', 'rev') === rev)));
  const end = performance.now();
  for (const c of boats) {
    assertEquals(+c.field('map', 'nearby'), boats.length - 1);
    assertEquals(+c.field('map', 'zone'), 0);
    assertEquals(+c.field('map', 'x'), 3);
    assertEquals(+c.field('map', 'y'), round % 2 ? 3 : 2);
  }
  return end;
}

async function edit(board: Session[], round: number, ackMs: number[]) {
  await Promise.all(
    targets(round).map((to, i) => {
      const id = String(i + 1);
      return move(board[i], { id, rev: board[i].field('task-' + id, 'rev'), to }, ackMs);
    }),
  );
  const version = 6 + 6 * (round + 1);
  await Promise.all(board.map((c) => c.until((h) => +attr(h, 'board', 'version') === version)));
  const end = performance.now();
  for (const c of board.slice(0, 6)) assert(c.html().includes('Card moved.'));
  for (const c of board) {
    for (const [i, lane] of targets(round).entries()) {
      assert(
        c.html().split('id="' + lane + '"')[1].split('</section>')[0].includes('id="task-' + (i + 1) + '"'),
      );
    }
  }
  return end;
}

// The existing Live probe counts UTF-8 SSE data lines, excluding the line
// terminator, request bodies, HTTP headers and transport framing.
function traffic(pages: Session[]) {
  let received_frames = 0, received_bytes = 0;
  for (const page of pages) {
    const { frames, bytes } = page.counters();
    received_frames += frames;
    received_bytes += bytes;
  }
  return { received_frames, received_bytes };
}

async function baseline(server: Pick<Server, 'command'>) {
  await cohort(128, (i) => i < 96 ? connect('/world') : connect('/board', i < 102), async (pages) => {
    const boats = pages.slice(0, 96), board = pages.slice(96);
    assertEquals((await server.command('status')).streams, pages.length);
    await Promise.all(boats.map((c) => c.until((h) => +attr(h, 'map', 'nearby') === 95)));
    for (const page of pages) page.reset();
    if (Deno.args.includes('--profile')) await server.command('profile');
    const observe = Deno.args.includes('--metrics');
    if (observe) await server.command('observe');
    const clock = performance.now() + 100;
    const [worldRun, boardRun] = await Promise.all([
      pace(clock, 150, 200, (i, ackMs) => sail(boats, i, ackMs)),
      pace(clock, 30, 1000, (i, ackMs) => edit(board, i, ackMs)),
    ]);
    await pause(Math.max(0, clock + 30_000 - performance.now()));
    if (Deno.args.includes('--profile')) {
      console.log(JSON.stringify(await server.command('report')));
      console.log(JSON.stringify(await server.command('renders')));
    }
    const metrics = observe ? await server.command('metrics') : undefined;
    const status = await server.command('status');
    if (observe) {
      assertEquals(status.moves, 14400);
      assertEquals(status.version, 186);
    }
    assertEquals(status.streams, pages.length);
    assertEquals(status.players, boats.length);
    assertEquals(status.subscribers, pages.length + board.length);
    console.log(JSON.stringify({
      transport: 'live',
      metrics,
      world: { ...worldRun, traffic: traffic(boats) },
      board: { ...boardRun, traffic: traffic(board) },
      status,
    }));
  });
}

async function bridge(server: Server) {
  await cohort(1, () => connect('/board', true), async ([page]) => {
    const client = await socket(server);
    try {
      const join = await client.request({ op: 'join', topic: 'board', token: server.writer });
      assertEquals(join.ok, true);
      assertEquals(join.state.version, 6);
      assertEquals(join.state.cards[0].id, 1);
      assertEquals(await server.command('watch'), join.state);
      const status = await server.command('status');
      assertEquals(status.streams, 1);
      assertEquals(status.connections, 1);
      assertEquals(status.subscribers, 4); // SSE stream, Live region, WebSocket and Erlang.
      const rev = page.field('task-1', 'rev');
      assertEquals(join.state.cards[0].rev, rev);

      await page.send('move', { id: '1', rev, to: 'doing' });
      assert(page.html().includes('Card moved.'));
      const first = await client.next();
      assertEquals(await server.command('next'), first.state);
      assertEquals(first.topic, 'board');
      assertEquals(first.state.version, 7);
      const card = first.state.cards[0];
      assertEquals(card.lane, 'doing');
      assertEquals(card.rev, page.field('task-1', 'rev'));
      assert(card.rev !== rev);

      const move = await client.request({ op: 'move', card: 1, rev: card.rev, to: 'todo' });
      assertEquals(move.ok, true);
      await page.until((html) => attr(html, 'board', 'version') === '8');
      const todo = page.html().split('id="todo"')[1].split('</section>')[0];
      assert(todo.includes('id="task-1"'));
      const second = await client.next();
      assertEquals(await server.command('next'), second.state);
      assertEquals(second.topic, 'board');
      assertEquals(second.state.version, 8);
      assertEquals(second.state.cards[0].lane, 'todo');
      assertEquals(second.state.cards[0].rev, page.field('task-1', 'rev'));
      assert(second.state.cards[0].rev !== card.rev);
      // The writer disappears after commit. Other consumers must still see the move.
      const reader = await socket(server);
      try {
        const joinBoard = (token: string) => ({ op: 'join', topic: 'board', token });
        assertEquals((await reader.request(joinBoard(server.reader))).state, second.state);
        const stale = { card: 1, rev: second.state.cards[0].rev, to: 'doing' };
        client.send({ id: 90, op: 'lose', ...stale });
        assertEquals(await closed(client), 1011);
        assert(!client.inbox.some((m) => m.id === 90));
        const third = await reader.next();
        assertEquals(third.topic, 'board');
        assertEquals(third.state.version, 9);
        assertEquals(third.state.cards[0].lane, 'doing');
        assertEquals(await server.command('next'), third.state);
        await page.until((html) => attr(html, 'board', 'version') === '9');
        assertEquals(page.field('task-1', 'rev'), third.state.cards[0].rev);
        const replacement = await socket(server);
        try {
          const denied = await replacement.request(joinBoard(server.denied));
          assertEquals([denied.ok, denied.error], [false, 'forbidden']);
          assert(!('state' in denied));
          assertEquals((await replacement.request(joinBoard(server.writer))).state, third.state);
          const conflict = await replacement.request({ op: 'move', ...stale, to: 'done' });
          assertEquals([conflict.ok, conflict.error], [false, 'conflict']);
          assertEquals((await server.command('status')).version, 9);
          assertEquals((await replacement.request({ op: 'leave' })).ok, true);
        } finally {
          replacement.close();
          await replacement.closed;
        }
        assertEquals((await reader.request({ op: 'leave' })).ok, true);
      } finally {
        reader.close();
        await reader.closed;
      }
      await server.command('leave');
      console.log(
        JSON.stringify({ app: 'bridge', erlang: [6, 7, 8, 9], live_to_ws: 7, ws_to_live: 8, rejoined: 9 }),
      );
    } finally {
      client.close();
      await client.closed;
    }
  });
}

async function cleanup(server: Pick<Server, 'command'>) {
  for (let i = 0; i < 100; i++) {
    const status = await server.command('status');
    if (status.streams === 0 && status.players === 0 && status.subscribers === 0 && !status.connections) {
      console.log(JSON.stringify({ app: 'cleanup', ...status }));
      return;
    }
    await pause(50);
  }
  throw Error('active sessions after disconnect');
}

if (
  Deno.args.length > 1 ||
  (Deno.args.length === 1 && !['--bridge', '--profile', '--metrics'].includes(Deno.args[0]))
) {
  throw Error('usage: live_compare.ts [--bridge|--profile|--metrics]');
}
await isolated(async (dir) => {
  const server = Deno.args.length
    ? await startServer(['live'], { PORT: new URL(origin).port, BOARD_KEY: key, COMMONS_TEST_DIR: dir })
    : await start(dir);
  try {
    if ('url' in server && Deno.args.includes('--bridge')) await bridge(server);
    else await baseline(server);
    await cleanup(server);
  } finally {
    await server.stop();
  }
});
