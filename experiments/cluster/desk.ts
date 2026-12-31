// Independent oracle. Even an intermediate frame must match this customer's
// ticket IDs, workspace, allowed fields and the changes actually submitted.
import { assert, assertEquals } from '@std/assert';
import { connect, type Json } from '../channels/client.ts';
import { percentiles } from '../channels/load.ts';
import { batch, delay, drained, lab, log, now, round, until } from './lab.ts';

const [n = '128', waves = '60', strategy = 'both', accounts = '2'] = Deno.args;
const size = Number(n), count = Number(waves), customers = Number(accounts);
assert(Number.isInteger(size) && (size === 6 || size >= 64) && size <= 1024);
assert(Number.isInteger(count) && count >= 1 && count <= 600);
assert(['base', 'cache', 'group', 'both'].includes(strategy) && [2, 16].includes(customers));
const sites = ['east', 'west'];

function audience(id: number) {
  if (id <= 6) return id <= 3 ? 'east/agent' : 'west/agent';
  const pair = Math.floor((id - 7) / 6), seat = (id - 7) % 6;
  const role = seat % 3 ? (2 * pair + (seat % 3) - 1) % customers + 1 : 'agent';
  return sites[Math.floor(seat / 3)] + '/' + role;
}

function initial(key: string) {
  const [workspace, role] = key.split('/');
  const tickets: Json[] = [];
  for (let ticket = 1; ticket <= 16; ticket++) {
    if (role === 'agent') tickets.push({ ticket, reply: '', note: '' });
    else if (Number(role) === (ticket - 1) % customers + 1) tickets.push({ ticket, reply: '' });
  }
  return { workspace, tickets, version: 0 };
}
type View = ReturnType<typeof initial>;

function check(previous: View, received: View, target: View) {
  assert(Object.keys(received).length === 3 && received.workspace === target.workspace);
  assert(Array.isArray(received.tickets) && received.tickets.length === target.tickets.length);
  let version = previous.version;
  for (const [i, allowed] of target.tickets.entries()) {
    const actual = received.tickets[i];
    assert(actual.ticket === allowed.ticket && Object.keys(actual).length === Object.keys(allowed).length);
    for (const field of ['reply', 'note']) {
      if (actual[field] !== previous.tickets[i][field]) {
        assert(actual[field] === allowed[field]);
        version++;
      }
    }
  }
  assert(received.version === version && version <= target.version);
}

await lab('local-desk', async (host) => {
  const start = await host.status();
  const scopes = new Map<string, { target: View; clients: number; pushes: number; needed: number }>();
  let pending = 0, done = Promise.withResolvers<void>(), duplicates = 0;
  const tabs = await batch(size, async (index) => {
    const id = index + 1, key = audience(id);
    if (!scopes.has(key)) scopes.set(key, { target: initial(key), clients: 0, pushes: 0, needed: 0 });
    const scope = scopes.get(key)!;
    scope.clients++;
    const client = await connect(host);
    const joined = await client.request({ op: 'join', topic: 'desk', token: host.token(id) });
    assertEquals(joined, { id: 1, ok: true, state: scope.target });
    const tab = { client, state: joined.state as View, scope };
    client.onPush = (frame) => {
      assert(frame.topic === 'desk' && Number.isInteger(frame.seq) && Object.keys(frame).length === 3);
      check(tab.state, frame.state, scope.target);
      scope.pushes++;
      if (tab.state.version === frame.state.version) duplicates++;
      else if (frame.state.version === scope.target.version && --pending === 0) done.resolve();
      tab.state = frame.state;
    };
    return tab;
  });
  assertEquals(scopes.size, size === 6 ? 2 : 2 * (customers + 1));
  const stats = () => host.command({ desk: 'stats' });
  const before = await stats();
  const bytes = () => tabs.reduce((sum, t) => sum + t.client.traffic.received_bytes, 0);
  const initialBytes = bytes();
  const convergence: number[] = [], scheduled: number[] = [], replies: number[] = [];
  await host.command('observe');
  const origin = now() + 100;
  for (let wave = 1; wave <= count; wave++) {
    const due = origin + (wave - 1) * 100;
    while (now() < due) await delay(Math.max(0, due - now()));
    const first = 1 + 2 * ((wave - 1) % 8);
    const commands = sites.flatMap((site) => {
      const change = (op: string, ticket: number) => {
        const text = [site, op, ticket, wave].join('/');
        const apply = (role: string | number) => {
          const target = scopes.get(site + '/' + role)!.target;
          target.tickets.find((t) => t.ticket === ticket)![op] = text;
          target.version++;
        };
        apply('agent');
        if (op === 'reply' && size !== 6) apply((ticket - 1) % customers + 1);
        return { op, ticket, text };
      };
      return [change('reply', first), change('reply', first + 1), change('note', first)];
    });
    done = Promise.withResolvers<void>();
    pending = 0;
    for (const { state, scope } of tabs) {
      if (state.version < scope.target.version) {
        scope.needed++;
        pending++;
      }
    }
    const timer = setTimeout(() => done.reject(Error('missing desk update')), 8000);
    const t = now();
    try {
      await Promise.all([
        done.promise,
        ...commands.map(async (cmd, i) => {
          const reply = await tabs[i].client.request(cmd);
          replies.push(now() - t);
          assertEquals(reply, { ok: true, id: wave + 1 });
        }),
      ]);
    } finally {
      clearTimeout(timer);
    }
    const finish = now();
    convergence.push(finish - t);
    scheduled.push(finish - due);
  }
  const pushes = () => Array.from(scopes.values()).reduce((sum, s) => sum + s.pushes, 0);
  let metrics: Json = {};
  await until(async () => {
    metrics = await host.command('metrics');
    return metrics.wakeups === metrics.wakeup_us.count &&
      metrics.channel_seen_us.count === metrics.channel_view_us.count &&
      metrics.read_us.count === pushes() && metrics.channel_view_us.count === pushes() &&
      metrics.websocket_bytes === bytes() - initialBytes;
  }, 'settled desk views, credits and bytes');
  for (const tab of tabs) assertEquals(tab.state, tab.scope.target);
  const after = await stats();
  const builds = after.builds - before.builds;
  assertEquals(after.edits, 6 * count);
  assertEquals(builds, strategy === 'both' || strategy === 'cache' ? count * 10 : pushes());
  const audiences = Object.fromEntries(
    Array.from(scopes, ([key, { clients, pushes, needed }]) => [key, { clients, pushes, needed }]),
  );
  for (const [key, audience] of scopes) {
    if (!key.endsWith('/agent')) assertEquals(audience.pushes, audience.needed);
  }
  const end = await host.status();
  const drain = now();
  for (const tab of tabs) tab.client.close();
  await Promise.all(tabs.map((t) => t.client.closed));
  await drained(host, start.subscribers);
  const cleanup_ms = round(now() - drain);
  await until(async () => (await host.command('metrics')).websocket_disconnects === size, 'desk disconnects');
  log({
    case: 'desk',
    strategy,
    size,
    count,
    customers,
    commits: after.edits,
    builds,
    pushes: pushes(),
    duplicates,
    missed: scheduled.filter((x) => x > 100).length,
    reply_ms: percentiles(replies),
    convergence_ms: percentiles(convergence),
    scheduled_ms: percentiles(scheduled),
    settled_socket_bytes: bytes() - initialBytes,
    cleanup_ms,
    peak_vm_bytes: end.peak_vm_bytes,
    peak_queue: end.peak_queue,
    audiences,
    metrics,
  });
}, strategy + (customers === 16 ? '-16' : ''));
