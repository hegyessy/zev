import { assert, assertEquals } from '@std/assert';
import { batch, close, delay, drained, join, lab, log, now, round, type Tab, until } from './lab.ts';
import { percentiles } from '../channels/load.ts';

const [mode, n = '256', loops = '3', profile = 'all'] = Deno.args;
if (mode !== 'local' && mode !== 'presence') {
  throw Error('presence.ts local|presence [tabs] [cycles] [all|one|drain]');
}
const size = Number(n), cycles = Number(loops);
assert(size >= 8 && size <= 1024 && size % 8 === 0 && cycles >= 1 && cycles <= 20);
assert(profile === 'all' || profile === 'one' || profile === 'drain');
const id = (i: number) => 1 + Math.floor(i / 4) + (i % 4 < 2 ? 0 : 512);

// Every group of four is one red and one blue user with two tabs each.
// Verify every visible identity and cursor, including both sides after churn.
async function converge(tabs: Tab[], positions: number[], perUser: number) {
  const count = size / 4;
  await until(() =>
    tabs.every((t) => {
      const s = t.state;
      const offset = t.topic === 'red' ? 0 : 512;
      if (s.tabs !== count * perUser || s.users.length !== count) return false;
      for (let j = 0; j < count; j++) {
        const u = s.users[j], index = 4 * j + (offset ? 2 : 0);
        if (
          u.id !== offset + j + 1 || u.tabs !== perUser || u.cursors.length !== perUser ||
          u.cursors[0] !== positions[index] || (perUser === 2 && u.cursors[1] !== positions[index + 1])
        ) return false;
      }
      return true;
    }), 'room convergence');
  for (const t of tabs) for (const u of t.state.users) assert(u.name === 'Editor ' + u.id);
}

await lab(mode === 'local' ? 'local-presence' : mode, async (a, b) => {
  const hosts = a === b ? [a] : [a, b];
  const status = () => Promise.all(hosts.map((h) => h.status()));
  for (let cycle = 0; cycle < cycles; cycle++) {
    const start = await status();
    const at = now();
    const tabs = await batch(
      size,
      (i) =>
        join(
          (i + (profile === 'drain' ? 0 : Math.floor(i / 4)) + cycle) % 2 ? a : b,
          id(i),
          id(i) > 512 ? 'blue' : 'red',
        ),
    );
    const pushes = () => {
      const phase = { full: 0, membership: 0, cursor: 0, unchanged: 0 };
      for (const t of tabs) {
        for (const key of Object.keys(phase) as (keyof typeof phase)[]) {
          phase[key] += t.pushes[key];
          t.pushes[key] = 0;
        }
      }
      return phase;
    };
    const positions = new Array<number>(size).fill(0);
    await converge(tabs, positions, 2);
    const join_ms = round(now() - at);
    // Measure idle replication separately before moving just one red cursor.
    const joined = await status();
    if (profile === 'one') await delay(1000);
    const active = profile === 'one' ? await status() : joined;
    const received = (room: string) =>
      tabs.reduce((n, t) => n + (t.topic === room ? t.client.traffic.received_bytes : 0), 0);
    const red = received('red'), blue = received('blue');
    const joined_pushes = pushes();
    const ack: number[] = [], waves: number[] = [];
    for (let step = 1; step <= 5; step++) {
      const begin = now();
      await Promise.all(tabs.map(async (t, i) => {
        if (profile === 'one' && i !== 1) return;
        const position = positions[i] = step * 10000 + i;
        const reply = await t.client.request({ op: 'cursor', position });
        assertEquals(reply.ok, true);
        ack.push(now() - begin);
      }));
      await converge(tabs, positions, 2);
      waves.push(round(now() - begin));
    }
    const moved = await status();
    const red_bytes = received('red') - red, blue_bytes = received('blue') - blue;
    if (profile === 'one') assertEquals(blue_bytes, 0);
    const moved_pushes = pushes();
    const halfStart = now();
    const keep = tabs.filter((_, i) => i % 2 === 0);
    await close(tabs.filter((_, i) => i % 2 === 1));
    await converge(keep, positions, 1);
    const half_ms = round(now() - halfStart);
    const half = await status();
    for (const [i, site] of half.entries()) {
      const local = hosts.length === 1
        ? size / 2
        : profile === 'drain'
        ? ((i + cycle) % 2 ? size / 2 : 0)
        : size / 4;
      assertEquals(site.presence.local_tabs, local);
      assertEquals(site.presence.remote_tabs, size / 2 - local);
    }
    const end = now();
    await close(keep);
    await Promise.all(hosts.map((h, i) => drained(h, start[i].subscribers)));
    const cleanup_ms = round(now() - end);
    const cleanup = await status();
    const phases = [[start, joined], [active, moved], [moved, half], [half, cleanup]];
    const traffic = phases.map(([before, rows]) => {
      const delta = (key: string) =>
        rows.reduce(
          (n, s, j) => n + ((s.link[key] ?? 0) - (before[j].link[key] ?? 0)),
          0,
        );
      return {
        bytes: delta('bytes'),
        snapshots: delta('snapshots'),
        deltas: delta('deltas'),
        renewals: delta('renewals'),
      };
    });
    log({
      case: 'presence',
      profile,
      pushes: [joined_pushes, moved_pushes, pushes()],
      red_bytes,
      blue_bytes,
      idle_bytes: active.reduce((n, s, i) => n + ((s.link.bytes ?? 0) - (joined[i].link.bytes ?? 0)), 0),
      nodes: hosts.length,
      size,
      cycle,
      join_ms,
      half_ms,
      cleanup_ms,
      waves,
      ack_ms: percentiles(ack),
      traffic,
      client_bytes: tabs.reduce((n, t) => n + t.client.traffic.received_bytes, 0),
      start,
      active,
      moved,
      half,
      cleanup,
    });
  }
});
