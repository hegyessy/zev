import { assert, assertEquals } from '@std/assert';
import { cohort, connect, type Session } from '../../tools/browser/live.ts';
import { pause, start } from './lab.ts';

const clock = () => performance.now();
type Server = Awaited<ReturnType<typeof start>>;
async function drain(server: Server) {
  const begin = clock();
  do {
    const s = await server.command('status');
    if (!s.owner && !s.worker && !s.guard && !s.streams) return clock() - begin;
    await pause(10);
  } while (clock() - begin < 5000);
  throw Error('leak ' + JSON.stringify(await server.command('status')));
}
function stats(xs: number[]) {
  const sorted = xs.toSorted((a, b) => a - b);
  const p = (n: number) => +sorted[Math.ceil(n * xs.length) - 1].toFixed(2);
  return { p50: p(.5), p95: p(.95), max: p(1) };
}

function ready(region: string) {
  const result = region === 'search' ? 'new · 115 tickets #1 #8 #15' : 'new · 1000 samples · p95 474 ms';
  return (html: string) =>
    html.includes('data-status="ready"') &&
    html.includes('data-query="new"') && html.includes(result);
}
async function edit(c: Session, region: string, burst: boolean, local: boolean) {
  c.reset();
  const begin = clock();
  if (local) {
    const ack = await c.send('run', { q: 'new' });
    const end = await c.until(ready(region));
    return { first: ack - begin, edit: 0, ack: ack - begin, answer: end - begin, elapsed: end - begin };
  }
  const first = c.send('run', { q: 'old' });
  await pause(50);
  let target = clock();
  const ack = await first;
  if (burst) {
    for (let i = 0; i < 8; i++) await c.send('run', { q: i % 2 ? 'slow' : 'old' });
    target = clock();
  }
  const next = await c.send('run', { q: 'new' });
  const end = await c.until(ready(region));
  return {
    first: ack - begin,
    edit: target - begin,
    ack: next - target,
    answer: end - target,
    elapsed: end - begin,
  };
}

async function run(
  server: Server,
  mode: string,
  region: string,
  n: number,
  round: number,
  burst = false,
  local = false,
) {
  const status = () => server.command('status');
  let row = {};
  await cohort(n, () => connect(server.origin + '/' + mode, { region }), async (clients) => {
    const before = await status();
    assertEquals(before.owner, n);
    const start = clock();
    const edits = Promise.all(clients.map((c) => edit(c, region, burst, local)));
    const [times, sample] = await Promise.all([edits, pause(65).then(status)]);
    if (!local) await pause(Math.max(0, 450 - (clock() - start)));
    let after = await status();
    while ((after.worker || after.guard) && clock() - start < 3000) {
      await pause(10);
      after = await status();
    }
    assertEquals(after.worker + after.guard, 0);
    assertEquals(after.owner, n);
    const limit = mode === 'sync'
      ? 0
      : region === 'report' || (mode === 'replace' || mode === 'drain')
      ? 1
      : 2;
    assert(after.peak <= limit);
    if (!local) assertEquals(after.peak, limit);
    for (const c of clients) {
      await c.until(() => true);
      assert(ready(region)(c.html()), 'stale final answer');
    }
    const counters = clients.map((c) => c.counters());
    const total = (k: 'bytes' | 'frames') => counters.reduce((a, b) => a + b[k], 0);
    row = {
      mode,
      region,
      n,
      round,
      burst,
      local,
      first_ms: stats(times.map((t) => t.first)),
      edit_ms: stats(times.map((t) => t.edit)),
      ack_ms: stats(times.map((t) => t.ack)),
      answer_ms: stats(times.map((t) => t.answer)),
      elapsed_ms: stats(times.map((t) => t.elapsed)),
      started: after.started - before.started,
      finished: after.finished - before.finished,
      ignored: after.stale - before.stale,
      reductions: after.reductions - before.reductions,
      peak_per_owner: after.peak,
      sample_workers: sample.worker,
      sample_guards: sample.guard,
      frames: total('frames'),
      bytes: total('bytes'),
    };
  });
  console.log(JSON.stringify({ ...row, drain_ms: +(await drain(server)).toFixed(2) }));
}

const smoke = Deno.args.includes('smoke');
// Closing an SSE stream leaves a valid session. Isolate sizes so we
// exercise the default Live limit without filling the session store.
for (const n of smoke ? [2] : [1, 25, 128, 256]) {
  const server = await start();
  try {
    for (const local of n === 128 || smoke ? [false, true] : [false]) {
      if (local) await server.command('local');
      for (const region of ['search', 'report']) {
        const modes = ['sync', 'otp', 'helper'];
        if (region === 'search') modes.push('replace');
        if (!local) modes.push('drain');
        for (let round = 1; round <= (smoke ? 1 : 4); round++) {
          for (const mode of modes) await run(server, mode, region, n, round, false, local);
          modes.push(modes.shift()!);
        }
        if (!local && (n === 128 || smoke)) {
          for (const mode of modes.filter((m) => m !== 'sync')) await run(server, mode, region, n, 1, true);
        }
      }
    }
  } finally {
    await server.stop();
  }
}
