// Execute the same list edits against each Live strategy. The 65 readers
// share one event loop. Measure JSON parsing and HTML reconstruction separately.
import { assert, assertEquals } from '@std/assert';
import { isolated, pause, start } from '../commons/lab.ts';
import { attr, cohort, connect } from '../commons/live.ts';

const mode = Deno.env.get('COLLECTIONS');
const stamped = Deno.env.get('STAMP') !== 'none';
const sessions = Number(Deno.args[0] ?? 65);
assert(Number.isInteger(sessions) && sessions > 0 && sessions <= 256);
const round = (ms: number) => +ms.toFixed(3);

await isolated(async (dir) => {
  const server = await start(dir);
  const inbox = (operation: string) => server.command('inbox ' + operation);
  try {
    await cohort(sessions, () => connect('/inbox'), async (clients) => {
      let version = 1;
      let role = 'agent';
      const tickets = (start: number) => Array.from({ length: 120 }, (_, i) => ({ id: start + i, rev: 1 }));
      let rows = tickets(1);

      async function verify() {
        // Check the server independently of its renderer. Compare every
        // reconstruction to the same fresh, authorized view after each edit.
        const expected = rows.map(({ id, rev }) =>
          role === 'agent' ? { id, rev, note: 'Internal ' + id } : { id, rev }
        );
        assertEquals(await inbox('read') as unknown, { version, role, rows: expected });
        const html = clients[0].html();
        assertEquals(attr(html, 'inbox', 'role'), role);
        const articles = Array.from(html.matchAll(/<article ([^>]+)>(.*?)<\/article>/gs));
        assertEquals(articles.length, expected.length);
        for (const [i, [, tag, body]] of articles.entries()) {
          const { id, rev } = expected[i];
          assertEquals(tag.match(/id="row-(\d+)"/)?.[1], String(id));
          assertEquals(tag.match(/data-rev="(\d+)"/)?.[1], String(rev));
          const title = `Ticket ${id} · revision ${rev}`;
          assertEquals(body.replace(/<[^>]+>/g, ''), title + (role === 'agent' ? 'Internal ' + id : ''));
          assertEquals(body.includes(`id="draft-${id}"`), role === 'agent');
        }
        if (role === 'customer') assert(!/Internal|<input|<form/.test(html));
        for (const client of clients) assertEquals(client.html(), html);
      }

      await verify();
      const times: number[] = [];
      const operations: { op: string; bytes: number; ms: number }[] = [];
      const bytes = () => clients.reduce((n, c) => n + c.counters().bytes, 0);
      async function change(op: string) {
        const before = bytes();
        const target = times.length + 1;
        const start = performance.now();
        const result = await inbox(op);
        assertEquals(result.version, ++version);
        await Promise.all(clients.map((c) => c.until(() => c.counters().frames === target)));
        times.push(performance.now() - start);
        operations.push({ op, bytes: bytes() - before, ms: round(times.at(-1)!) });
        if (stamped) assertEquals(+attr(clients[0].html(), 'inbox', 'version'), version);
        await verify();
      }
      for (const client of clients) client.reset();
      await server.command('observe');
      for (let i = 0; i < 10; i++) {
        const item = rows[5 + i * 4];
        item.rev++;
        await change('update ' + item.id);
        const [last] = rows.splice(119 - i, 1);
        rows.unshift(last);
        await change('move ' + last.id);
        rows.unshift({ id: 121 + i, rev: 1 });
        await change('add');
        const [removed] = rows.splice(60, 1);
        await change('delete ' + removed.id);
      }
      const metrics = await server.command('metrics');
      const counts: Record<string, number>[] = clients.map((c) => c.counters());
      const sum = (key: string) =>
        counts.reduce((total, c) => {
          assert(Number.isFinite(c[key]), 'missing lab counter: ' + key);
          return total + c[key];
        }, 0);
      const ordered = times.toSorted((a, b) => a - b);
      const p = (q: number) => round(ordered[Math.ceil(ordered.length * q) - 1]);
      const sample = {
        app: 'inbox',
        mode,
        stamped,
        operations: operations.slice(),
        sessions,
        rounds: times.length,
        frames: sum('frames'),
        bytes: sum('bytes'),
        client_ms: round(sum('client_ms')),
        parse_ms: round(sum('parse_ms')),
        keyed: sum('keyed'),
        full: sum('full'),
        p50_ms: p(.5),
        p95_ms: p(.95),
        metrics,
      };
      assertEquals(sample.frames, sessions * times.length);
      assertEquals(sample.keyed > 0, mode === 'live');
      // Exercise expensive replacements and permission changes separately.
      rows = tickets(131);
      await change('reset');
      role = 'customer';
      rows = rows.filter((row) => row.id % 2);
      await change('downgrade');
      rows[0].rev++;
      await change('update ' + rows[0].id);
      console.log(
        JSON.stringify({
          ...sample,
          verified: version,
          reset_ms: round(times[40]),
          downgrade_ms: round(times[41]),
        }),
      );
    });
    for (let i = 0; i < 100; i++) {
      const { streams, subscribers } = await server.command('status');
      if (!streams && !subscribers) return;
      await pause(50);
    }
    throw Error('inbox readers failed to drain');
  } finally {
    await server.stop();
  }
});
