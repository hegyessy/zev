// From the repository root on OTP 28:
// deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/load.ts
// Use --world 0 or --board 0 to isolate one cohort. --reconnect measures one
// simultaneous teardown and rejoin instead of the sustained workload.
import { type Client, connect, counters, type Json, type Server, startServer } from './client.ts';

const now = () => performance.now();
const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
const round = (value: number) => Math.round(value * 100) / 100;

function check(ok: boolean, reason: string) {
  if (!ok) throw Error(reason);
}

export function percentiles(values: number[]) {
  const sorted = values.toSorted((a, b) => a - b);
  const at = (p: number) => round(sorted[Math.ceil(p * sorted.length) - 1]);
  return { p50: at(.50), p95: at(.95), p99: at(.99), max: at(1) };
}

// Keep one round in flight per cohort. Charge overruns to the original clock,
// including any deadlines already lost before a round even starts.
export async function pace(
  origin: number,
  rounds: number,
  periodMs: number,
  action: (i: number, ackMs: number[]) => Promise<number | void>,
) {
  const scheduled: number[] = [], ackMs: number[] = [], convergence: number[] = [], late: number[] = [];
  let missed = 0, behind = 0;
  for (let i = 0; i < rounds; i++) {
    const due = origin + i * periodMs;
    while (now() < due) await pause(due - now());
    const start = now();
    late.push(start - due);
    if (start >= due + periodMs) behind++;
    const end = await action(i, ackMs) ?? now();
    scheduled.push(end - due);
    convergence.push(end - start);
    if (end > due + periodMs) missed++;
  }
  const elapsed = Math.max(rounds * periodMs, now() - origin);
  return {
    rounds,
    deadline_misses: missed,
    started_after_deadline: behind,
    late_ms: percentiles(late),
    scheduled_ms: percentiles(scheduled),
    convergence_ms: percentiles(convergence),
    ack_ms: percentiles(ackMs),
    operations: ackMs.length,
    operations_per_s: round(1000 * ackMs.length / elapsed),
  };
}

export const targets = (i: number) =>
  i % 2
    ? ['todo', 'todo', 'todo', 'doing', 'doing', 'done']
    : ['doing', 'doing', 'doing', 'done', 'done', 'todo'];

type Member = { client: Client; state: Json; advance?: () => void };
type Group = { world: Member[]; board: Member[] };
const defaults = { world: 96, board: 32, seconds: 30, hz: 5, writes: 6, cards: 6, window: 0 };
type Options = typeof defaults & { patch: boolean };

function options(args: string[]) {
  const config = { ...defaults };
  let reconnect = false, patch = false, observe = false;
  while (args.length) {
    const flag = args.shift()!;
    if (flag === '--metrics') {
      observe = true;
      continue;
    }
    if (flag === '--patch') {
      patch = true;
      continue;
    }
    if (flag === '--reconnect') {
      reconnect = true;
      continue;
    }
    const key = flag.slice(2) as keyof typeof defaults;
    check(flag.startsWith('--') && Object.hasOwn(config, key), 'unknown option ' + flag);
    const n = Number(args.shift());
    const min = key === 'world' || key === 'board' || key === 'window' ? 0 : 1;
    check(Number.isSafeInteger(n) && n >= min, 'invalid value for ' + flag);
    config[key] = n;
  }
  check(config.cards >= 6 && config.cards <= 160, 'choose 6 to 160 cards');
  check(config.world + config.board > 0, 'select at least one client');
  check(!(observe && reconnect), 'metrics require a sustained workload');
  return { ...config, reconnect, patch, observe };
}

// Count UTF-8 JSON messages including seen credits. Exclude handshake,
// closing frames and transport overhead. Reset counters between phases.
function traffic(members: Member[]) {
  const total = counters();
  for (const { client } of members) {
    for (const key of Object.keys(total) as (keyof typeof total)[]) total[key] += client.traffic[key];
    Object.assign(client.traffic, counters());
  }
  return total;
}

async function request(client: Client, message: Json, ackMs: number[]) {
  const start = now();
  const reply = await client.request(message);
  ackMs.push(now() - start);
  check(reply.ok === true, message.op + ' failed: ' + reply.error);
  return reply;
}

function applyBoard(m: Member, { topic, state, seq }: Json) {
  check(
    topic === 'board' && Number.isInteger(seq) && state.version >= m.state.version,
    'unexpected board push',
  );
  if (state.changed) {
    check(state.base === m.state.version, 'missing patch, rejoin required');
    const changes = new Map(state.changed.map((c: Json) => [c.id, c]));
    m.state = { version: state.version, cards: m.state.cards.map((c: Json) => changes.get(c.id) ?? c) };
  } else m.state = state;
  m.client.send({ seen: seq });
  m.advance?.();
}

function observe(m: Member, version: number) {
  return new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => reject(Error('board convergence timeout')), 5000);
    m.advance = () => {
      if (m.state.version < version) return;
      clearTimeout(timer);
      delete m.advance;
      check(m.state.version === version, 'unexpected board version');
      resolve();
    };
    m.advance();
  });
}

function at(state: Json, y: number) {
  return state.z === 0 && state.x === 3 && state.y === y;
}

async function positions(world: Member[], y: number) {
  // Revisions are monotonic, not consecutive. All players start on one
  // square, so only the completed move can put the entire cohort on target.
  const expected = JSON.stringify([[3, y, world.length]]);
  await Promise.all(world.map(async (m) => {
    while (!at(m.state, y) || m.state.count !== world.length || JSON.stringify(m.state.cells) !== expected) {
      const { topic, state, seq } = await m.client.next();
      check(
        topic === 'world' && Number.isInteger(seq) && state.rev >= m.state.rev &&
          state.player === m.state.player,
        'unexpected world push',
      );
      m.state = state;
    }
  }));
  check(world.every((m) => m.state.rev === world[0].state.rev), 'world revisions differ');
}

async function move(world: Member[], i: number, ackMs: number[]) {
  const y = i % 2 ? 3 : 2;
  const rev = world[0].state.rev;
  await Promise.all(world.map(async ({ client }) => {
    const reply = await request(client, { op: 'step', dir: i % 2 ? 'south' : 'north' }, ackMs);
    check(at(reply, y), 'incorrect step reply');
  }));
  await positions(world, y);
  check(world[0].state.rev > rev, 'world revision did not advance');
}

function verifyBoard(board: Member[], expected: Json) {
  const snapshot = JSON.stringify(expected.cards);
  check(
    board.every((m) => m.state.version === expected.version && JSON.stringify(m.state.cards) === snapshot),
    'board snapshots differ',
  );
}

async function edit(board: Member[], n: number, ackMs: number[]) {
  const { version, cards } = board[0].state;
  const start = targets(1), moved = targets(0);
  const lanes = cards.map((card: Json, i: number) => {
    if (i >= n) return card.lane;
    return card.lane === start[i] ? moved[i] : start[i];
  });
  // Every reader is already waiting before the first writer dispatches.
  // Apply and credit intermediate updates independently of command replies.
  const readers = Promise.all(board.map((m) => observe(m, version + n)));
  const writers = Promise.all(
    cards.slice(0, n).map((card: Json, i: number) =>
      request(board[i % board.length].client, {
        op: 'move',
        card: card.id,
        rev: card.rev,
        to: lanes[i],
      }, ackMs)
    ),
  );
  await Promise.all([readers, writers]);
  const end = now();
  const state = board[0].state;
  verifyBoard(board, state);
  check(state.cards.length === cards.length, 'card count changed');
  for (const [i, card] of state.cards.entries()) {
    check(
      card.id === cards[i].id && card.title === cards[i].title && card.lane === lanes[i] &&
        (card.rev !== cards[i].rev) === (i < n),
      'incorrect card after move',
    );
  }
  return end;
}

async function status(server: Server, world: number, board: number) {
  const end = now() + 5000;
  while (true) {
    const current = await server.command('status');
    if (current.players === world && current.subscribers === board && current.connections === world + board) {
      return current;
    }
    if (now() >= end) throw Error('unexpected membership: ' + JSON.stringify(current));
    await pause(25);
  }
}

async function join(server: Server, options: Options, clients: Client[]) {
  const start = now();
  const joinMs: number[] = [];
  const members = await Promise.all(Array.from({ length: options.world + options.board }, async (_, i) => {
    const client = await connect(server, { autoSeen: i < options.world });
    clients.push(client);
    const topic = i < options.world ? 'world' : 'board';
    const token = i < options.world + 6 ? server.writer : server.reader;
    const coords = topic === 'world' ? { z: 0, x: 3, y: 3 } : options.patch ? { patch: true } : {};
    const { state } = await request(client, { op: 'join', topic, token, ...coords }, joinMs);
    const m: Member = { client, state };
    if (topic === 'board') client.onPush = (frame) => applyBoard(m, frame);
    return m;
  }));
  const world = members.slice(0, options.world), board = members.slice(options.world);
  await positions(world, 3);
  const ids = new Set(world.map(({ state }) => state.player));
  check(ids.size === world.length && !ids.has(undefined), 'missing or duplicate player');
  if (board.length) {
    check(board[0].state.cards.length === options.cards, 'unexpected card count');
    verifyBoard(board, board[0].state);
  }
  const ready_ms = round(now() - start);
  const current = await status(server, world.length, board.length);
  if (board.length) check(board[0].state.version === current.version, 'stale board on join');
  return {
    world,
    board,
    ids,
    setup: { ready_ms, join_ms: percentiles(joinMs), traffic: traffic(members), status: current },
  };
}

async function disconnect(server: Server, clients: Client[]) {
  const start = now();
  for (const c of clients) c.close();
  await Promise.all(clients.map((c) => c.closed));
  clients.length = 0;
  const current = await status(server, 0, 0);
  return { drained_ms: round(now() - start), status: current };
}

async function sustained({ world, board }: Group, { hz, writes, seconds }: Options) {
  const waves = Math.ceil(writes / 6);
  const origin = now() + 100;
  const [boats, edits] = await Promise.all([
    world.length ? pace(origin, hz * seconds, 1000 / hz, (i, ack) => move(world, i, ack)) : undefined,
    board.length
      ? pace(
        origin,
        waves * seconds,
        1000 / waves,
        (i, ack) => edit(board, Math.min(6, writes - 6 * (i % waves)), ack),
      )
      : undefined,
  ]);
  await pause(Math.max(0, origin + seconds * 1000 - now()));
  return {
    world: boats && { ...boats, traffic: traffic(world) },
    board: edits && { ...edits, traffic: traffic(board) },
  };
}

async function run(config: ReturnType<typeof options>) {
  const server = await startServer(['cards', String(config.cards), String(config.window)]);
  const clients: Client[] = [];
  try {
    const initial = await status(server, 0, 0);
    check(initial.version === config.cards && initial.moves === 0, 'unexpected starting state');
    const group = await join(server, config, clients);
    const { world, board, ids, setup } = group;
    let results, metrics;
    if (config.reconnect) {
      // Change both domains first. World identities must be fresh on return,
      // while the durable board must exactly match the last committed view.
      if (world.length) await move(world, 0, []);
      if (board.length) await edit(board, 6, []);
      const before = traffic([...world, ...board]);
      const drained = await disconnect(server, clients);
      const fresh = await join(server, config, clients);
      for (const id of fresh.ids) check(!ids.has(id), 'reused player after disconnect');
      if (board.length) verifyBoard(fresh.board, board[0].state);
      results = { before, drained, rejoin: fresh.setup };
    } else {
      if (config.observe) await server.command('observe');
      results = await sustained(group, config);
      if (config.observe) metrics = await server.command('metrics');
    }
    const final = await status(server, world.length, board.length);
    const expectedMoves = world.length * (config.reconnect ? 1 : config.seconds * config.hz);
    const expectedWrites = board.length ? (config.reconnect ? 6 : config.seconds * config.writes) : 0;
    check(
      final.moves === expectedMoves && final.version === config.cards + expectedWrites,
      'lost or extra writes',
    );
    if (board.length) {
      const snapshot = await fetch(`http://127.0.0.1:${server.port}/board`, {
        headers: { authorization: 'Bearer ' + server.reader },
      });
      check(snapshot.ok, 'HTTP snapshot failed');
      verifyBoard(board, await snapshot.json());
    }
    const cleanup = await disconnect(server, clients);
    return { config, initial, setup, ...results, metrics, final, cleanup };
  } finally {
    for (const client of clients) client.close();
    await server.stop();
  }
}

if (import.meta.main) console.log(JSON.stringify(await run(options([...Deno.args]))));
