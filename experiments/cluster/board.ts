import { cpuUsage } from 'node:process';
import { assert, assertEquals } from '@std/assert';
import { batch, close, delay, drained, type Host, join, lab, log, move, now, round, until } from './lab.ts';
import { percentiles } from '../channels/load.ts';

const [
  mode,
  n = '128',
  waves = '60',
  measurement = 'plain',
  strategy = 'both',
  cards = '6',
  spread = 'hot',
  pacing = 'sync',
] = Deno.args;
if (mode !== 'local' && mode !== 'board') {
  throw Error(
    'board.ts local|board [clients] [waves] [observe|plain] [base|cache|group|both|diff|delta|since] [cards] [hot|spread] [sync|lag]',
  );
}
assert(['base', 'cache', 'group', 'both', 'diff', 'delta', 'since'].includes(strategy));
assert(measurement === 'plain' || measurement === 'observe');
const observe = measurement === 'observe';
const size = Number(n), count = Number(waves), cardCount = Number(cards);
const patch = strategy === 'diff' ? 'diff' : ['delta', 'since'].includes(strategy) ? 'delta' : undefined;
assert(Number.isInteger(cardCount) && cardCount >= 6 && cardCount <= 160);
assert(spread === 'hot' || spread === 'spread');
assert(pacing === 'sync' || (pacing === 'lag' && count % 4 === 0 && mode === 'local' && size >= 32));
assert(size >= 16 && size <= 1023 && size % 2 === 0 && count > 0 && count <= 600);
await lab(mode, measure, strategy, cardCount);

async function measure(a: Host, b: Host) {
  const hosts = a === b ? [a] : [a, b];
  const status = () => Promise.all(hosts.map((h) => h.status()));
  const start = await status();
  const pages = await Promise.all(Array.from({ length: 8 }, (_, i) => hosts[i % hosts.length].live()));
  const fast = size - pages.length - (pacing === 'lag' ? Math.floor((size - pages.length) / 4) : 0);
  const tabs = await batch(
    size - pages.length,
    (i) => join(i < size / 2 - 4 ? a : b, i < 6 ? 1 : i + 1, 'board', i < fast ? true : 'paced', patch),
  );
  for (const t of tabs) assertEquals(t.state.cards.length, cardCount);
  const writers = tabs.slice(0, 6);
  const current = tabs.slice(0, fast), slow = tabs.slice(fast);
  const catchup: number[] = [];
  const active = await status();
  const received = () =>
    tabs.reduce((n, t) => n + t.client.traffic.received_bytes, 0) +
    pages.reduce((n, p) => n + p.counters().bytes, 0);
  const socketBytes = () => tabs.reduce((n, t) => n + t.client.traffic.received_bytes, 0);
  const initialSockets = socketBytes();
  const initial = received();
  if (observe) await Promise.all(hosts.map((h) => h.command('observe')));
  const replies: number[] = [],
    local: number[] = [],
    remote: number[] = [],
    convergence: number[] = [],
    scheduled: number[] = [],
    live: number[] = [];
  let missed = 0;
  const cpu = cpuUsage();
  const origin = now() + 100;
  for (let wave = 0; wave < count; wave++) {
    const due = origin + wave * 100;
    while (now() < due) await delay(Math.max(0, due - now()));
    const next = cardCount + (wave + 1) * 6;
    const offset = spread === 'hot' ? 0 : wave * 6;
    if (wave % 4 === 0) { for (const t of slow) t.hold = true; }
    const start = now();
    const waiting = pages.map(async (p) => {
      await p.until((h) => h.includes('data-version="' + next + '"'));
      return now() - start;
    });
    const watch = async (members: typeof tabs, measurements: number[], since = start) => {
      const done = Promise.withResolvers<void>();
      const timer = setTimeout(() => done.reject(Error('board version timeout')), 8000);
      let pending = members.length;
      for (const t of members) {
        t.changed = () => {
          if (t.state.version === next) {
            t.changed = undefined;
            if (--pending === 0) done.resolve();
          }
        };
      }
      try {
        await done.promise;
        measurements.push(now() - since);
      } finally {
        clearTimeout(timer);
      }
    };
    await Promise.all([
      ...writers.map(async (t, i) => {
        const reply = await t.client.request(move(t.state.cards[(offset + i) % cardCount]));
        assert(reply.ok);
        replies.push(now() - start);
      }),
      watch(current.filter((t) => t.host === a), local),
      ...(a === b ? [] : [watch(current.filter((t) => t.host === b), remote)]),
      Promise.all(waiting).then((ts) => live.push(Math.max(...ts))),
    ]);
    // Release credit after the fourth burst. Slow readers are included
    // in the deadline every fourth wave and must then match the target.
    if (slow.length && wave % 4 === 3) {
      const pending = watch(slow, catchup, now());
      for (const t of slow) {
        t.hold = false;
        assert(t.credit !== undefined);
        t.client.send({ seen: t.credit });
        t.credit = undefined;
      }
      await pending;
    }
    const finish = now();
    convergence.push(finish - start);
    scheduled.push(finish - due);
    if (finish > due + 100) missed++;
  }
  const used = cpuUsage(cpu);
  const bytes = received() - initial;
  const work = await status();
  // A queued invalidation can reread the final version even after every
  // reader has seen it. Settle credit outside the timed convergence window.
  const snapshot = () => Promise.all(hosts.map((h) => h.command('metrics')));
  let metrics: Awaited<ReturnType<typeof snapshot>> | undefined;
  if (observe) {
    await until(async () => {
      const samples = await snapshot();
      if (
        samples.some((m) =>
          m.wakeups !== m.wakeup_us.count || m.channel_seen_us.count !== m.channel_view_us.count
        )
      ) return false;
      if (samples.reduce((n, m) => n + m.websocket_bytes, 0) !== socketBytes() - initialSockets) {
        return false;
      }
      metrics = samples;
      return true;
    }, 'server writes and acknowledged client bytes');
  }
  const settled = socketBytes() - initialSockets;
  const duplicates = tabs.reduce((n, t) => n + t.pushes.unchanged, 0);
  const patches = tabs.reduce((n, t) => n + t.pushes.patches, 0);
  const empty_patches = tabs.reduce((n, t) => n + t.pushes.empty, 0);
  const advances = tabs.reduce((n, t) => n + t.pushes.full, 0);
  if (metrics) {
    assertEquals(
      duplicates + advances,
      metrics.reduce((n, m) => n + m.channel_view_us.count, 0),
    );
  }
  const final = await a.command('board');
  assertEquals(final.version, cardCount + count * 6);
  assertEquals(final.cards.length, cardCount);
  assertEquals(await a.command('durable'), final);
  assertEquals(await b.command('board'), final);
  for (const t of tabs) assertEquals(t.state, final);
  for (const page of pages) for (const c of final.cards) assert(page.html().includes(c.rev));
  const end = await status();
  const drain = now();
  await Promise.all([close(tabs), ...pages.map((p) => p.close())]);
  await Promise.all(hosts.map((h, i) => drained(h, start[i].subscribers)));
  const cleanup_ms = round(now() - drain);
  if (observe) {
    // Stream monitors can finish after a subscription disappears.
    await Promise.all(hosts.map((host) =>
      until(async () => {
        const stats = await host.command('metrics');
        return stats.sse_disconnects === pages.length / hosts.length &&
          stats.websocket_disconnects === (size - pages.length) / hosts.length;
      }, 'observer cleanup')
    ));
  }
  log({
    case: 'board',
    strategy,
    cards: cardCount,
    spread,
    work,
    driver_cpu_ms: round((used.user + used.system) / 1000),
    slow: slow.length,
    catchup_ms: catchup.length ? percentiles(catchup) : null,
    nodes: hosts.length,
    size,
    count,
    commits: count * 6,
    version: final.version,
    missed,
    bytes,
    reply_ms: percentiles(replies),
    local_ws_ms: percentiles(local),
    remote_ws_ms: remote.length ? percentiles(remote) : null,
    live_ms: percentiles(live),
    convergence_ms: percentiles(convergence),
    scheduled_ms: percentiles(scheduled),
    cleanup_ms,
    hints: a === b ? 0 : end[0].link.hints - active[0].link.hints,
    relay_bytes: end.reduce((n, s, i) => n + (s.link.bytes - active[i].link.bytes || 0), 0),
    start,
    active,
    end,
    cleanup: await status(),
    ...(metrics
      ? {
        metrics,
        settled_socket_bytes: settled,
        duplicates,
        advances,
        patches,
        empty_patches,
        full_fallbacks: patch ? duplicates + advances - patches : 0,
      }
      : {}),
  });
}
