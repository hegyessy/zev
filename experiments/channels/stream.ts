// Unlike the lockstep trials, dispatch on an absolute clock without waiting
// for the previous wave. Last direction leaves a unique final position.
import { type Client, connect, counters, type Json, startServer } from './client.ts';
import { percentiles } from './load.ts';

const spread = Deno.args.includes('--spread');
const [size = 128, hz = 20, zones = 1, seconds = 5] = Deno.args.map(Number);
if (
  ![size, hz, zones, seconds].every((i) => Number.isInteger(i) && i > 0) ||
  zones > 16 || size % zones || hz > 90 || size > 2048 || seconds > 30
) throw Error('invalid workload');
const now = () => performance.now();
const wait = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
const server = await startServer();
function point(i: number, x: number, y: number) {
  const k = Math.floor(i / zones);
  return spread ? [k % 7 + x - 3, 1 + Math.floor(k / 7) % 7 + y - 3] : [x, y];
}
function expected(x: number, y: number) {
  const counts = new Map<string, number>();
  for (let i = 0; i < size; i += zones) {
    const cell = point(i, x, y).join(',');
    counts.set(cell, (counts.get(cell) ?? 0) + 1);
  }
  return [...counts.entries()].map(([cell, count]) => cell + ',' + count).sort().join('|');
}
const clients: Client[] = [];
const last: Json[] = [];
const rtt: number[] = [], lag: number[] = [], scheduled: number[] = [];
let pushes = 0, peak = 0, pending = 0;
const errors: string[] = [];
function read() {
  for (const [i, c] of clients.entries()) {
    for (const msg of c.inbox.splice(0)) {
      const view = msg.state;
      if (view.z !== i % zones || view.player !== last[i].player || view.rev < last[i].rev) {
        throw Error('wrong audience or sequence');
      }
      last[i] = view;
      pushes++;
    }
  }
}
async function settle(x: number, y: number) {
  const until = now() + 10000;
  const cells = expected(x, y);
  while (now() < until) {
    read();
    if (
      last.every((v, i) =>
        v.x === point(i, x, y)[0] && v.y === point(i, x, y)[1] && v.rev === last[i % zones].rev &&
        v.count === size / zones && v.cells.map((c: number[]) => c.join(',')).sort().join('|') === cells
      )
    ) return;
    await wait(1);
  }
  throw Error('failed to converge');
}
try {
  for (let first = 0; first < size; first += 32) {
    await Promise.all(Array.from({ length: Math.min(32, size - first) }, async (_, k) => {
      const i = first + k;
      const c = await connect(server);
      clients[i] = c;
      const join = await c.request({
        op: 'join',
        topic: 'world',
        token: server.writer,
        z: i % zones,
        x: point(i, 3, 3)[0],
        y: point(i, 3, 3)[1],
      });
      if (!join.ok) throw Error('join failed');
      last[i] = join.state;
    }));
  }
  await settle(3, 3);
  await wait(60);
  read();
  pushes = 0;
  for (const c of clients) Object.assign(c.traffic, counters());
  const rounds = seconds * hz;
  if (Deno.args.includes('--profile')) await server.command('profile');
  const start = now() + 50;
  for (let wave = 0; wave < rounds; wave++) {
    const due = start + 1000 * wave / hz;
    await wait(Math.max(0, due - now()));
    read();
    lag.push(now() - due);
    if (pending > size * 20) throw Error('more than 20 outstanding waves');
    const final = wave === rounds - 1;
    for (const [i, c] of clients.entries()) {
      const [x, y] = point(i, final ? 4 : 3, final ? (wave % 2 ? 2 : 3) : (wave % 2 ? 3 : 2));
      const before = now();
      pending++;
      c.request({ op: 'step', dir: final ? 'east' : wave % 2 ? 'south' : 'north' }, 10000).then((ack) => {
        const end = now();
        if (
          !ack.ok || ack.x !== x || ack.y !== y
        ) throw Error('out of order');
        rtt.push(end - before);
        scheduled.push(end - due);
      }).catch((e) => errors.push(String(e))).finally(() => pending--);
    }
    peak = Math.max(peak, pending);
  }
  while (pending) {
    read();
    await wait(1);
  }
  if (errors.length) throw Error(errors[0]);
  await settle(4, rounds % 2 ? 3 : 2);
  const elapsed = now() - start;
  const profile = Deno.args.includes('--profile') ? await server.command('report') : undefined;
  const status = await server.command('status');
  if (status.moves !== size * rounds || rtt.length !== status.moves || status.players !== size) {
    throw Error('accounting error');
  }
  const bytes = clients.reduce((n, c) => n + c.traffic.received_bytes, 0);
  clients.forEach((c) => c.close());
  await Promise.all(clients.map((c) => c.closed));
  let cleanup = await server.command('status');
  for (let i = 0; i < 100 && (cleanup.players || cleanup.connections); i++) {
    await wait(20);
    cleanup = await server.command('status');
  }
  if (cleanup.players || cleanup.connections || cleanup.zones) throw Error('leak');
  console.log(
    JSON.stringify({
      size,
      spread,
      hz,
      zones,
      seconds,
      pushes,
      bytes,
      peak,
      profile,
      elapsed_ms: Math.round(elapsed),
      launch_ms: percentiles(lag),
      rtt_ms: percentiles(rtt),
      scheduled_to_reply_ms: percentiles(scheduled),
      status,
      cleanup,
    }),
  );
} finally {
  clients.forEach((c) => c.close());
  await server.stop();
}
