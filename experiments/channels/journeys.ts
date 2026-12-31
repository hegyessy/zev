// From the repository root on OTP 28:
// deno run --allow-run=escript --allow-net=127.0.0.1 experiments/channels/journeys.ts
import { type Client, connect, type Json, startServer } from './client.ts';

function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw Error(message);
}

function equal(actual: unknown, expected: unknown, label: string) {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  check(a === b, `${label} expected ${b}, got ${a}`);
}

function accepted(reply: Json) {
  equal(reply.ok, true, JSON.stringify(reply));
  return reply;
}

function rejected(reply: Json, reason: string) {
  equal([reply.ok, reply.error], [false, reason], 'request rejection');
  check(!('state' in reply), 'rejection included a snapshot');
}

async function closed(peer: Client) {
  const { promise, reject } = Promise.withResolvers<never>();
  const timer = setTimeout(() => reject(Error('socket stayed open')), 5000);
  try {
    return (await Promise.race([peer.closed, promise])).code;
  } finally {
    clearTimeout(timer);
  }
}

// Deno's WebSocket constructor cannot set a browser Origin. Send the same
// handshake with and without that header so rejection tests have a control.
async function handshake(port: number, path: string, origin = '') {
  using socket = await Deno.connect({ hostname: '127.0.0.1', port });
  return await upgrade(socket, port, path, origin);
}

async function upgrade(socket: Deno.TcpConn, port: number, path: string, origin = '') {
  const request = new TextEncoder().encode(
    `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\n` +
      'Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n' +
      'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n' + origin + '\r\n',
  );
  const timeout = setTimeout(() => socket.close(), 5000);
  try {
    for (let i = 0; i < request.length;) i += await socket.write(request.subarray(i));
    const bytes = new Uint8Array(1024);
    let response = '';
    while (!response.includes('\n')) {
      const n = await socket.read(bytes);
      check(n, 'upgrade closed without HTTP status');
      response += new TextDecoder().decode(bytes.subarray(0, n));
    }
    return Number(response.split(' ')[1]);
  } finally {
    clearTimeout(timeout);
  }
}

function move(card: Json, to = card.lane === 'todo' ? 'doing' : 'todo') {
  return { op: 'move', card: card.id, rev: card.rev, to };
}

async function push(peer: Client, topic: string) {
  const message = await peer.next();
  equal(message.topic, topic, 'push topic');
  check(Number.isInteger(message.seq) && message.state, 'missing push fields');
  return message;
}

function position(state: Json) {
  return [state.z, state.x, state.y];
}

function occupied(state: Json, x: number, y: number) {
  return state.cells.some(([a, b, n]: number[]) => x === a && y === b && n === 1);
}

async function zoneUpdate(peer: Client, matches: (state: Json) => boolean) {
  // A batch for the previous membership may already be in flight.
  const deadline = performance.now() + 5000;
  do {
    const { state } = await push(peer, 'world');
    if (matches(state)) return state;
  } while (performance.now() < deadline);
  throw Error('zone update did not arrive');
}

const server = await startServer();
const { port, denied, reader, writer } = server;
const peers: Client[] = [];

async function open(autoSeen = true) {
  const peer = await connect(server, { autoSeen });
  peers.push(peer);
  return peer;
}

async function board(peer: Client, token = writer) {
  return accepted(await peer.request({ op: 'join', topic: 'board', token })).state;
}

async function world(peer: Client, z: number, x: number, y: number) {
  return accepted(await peer.request({ op: 'join', topic: 'world', token: writer, z, x, y })).state;
}

async function read(token: string, status = 200) {
  const response = await fetch(`http://127.0.0.1:${port}/board`, {
    headers: { Authorization: 'Bearer ' + token },
    signal: AbortSignal.timeout(5000),
  });
  const body = await response.text();
  equal(response.status, status, 'board GET');
  if (status === 200) return JSON.parse(body);
  check(!body.includes('"cards"'), 'forbidden GET exposed board');
}

async function drained() {
  const deadline = performance.now() + 5000;
  do {
    const { players, subscribers, connections } = await server.command('status');
    if (players === 0 && subscribers === 0 && connections === 0) return;
    await new Promise((resolve) => setTimeout(resolve, 20));
  } while (performance.now() < deadline);
  throw Error('membership or connection leaked ' + JSON.stringify(await server.command('status')));
}

let passed = 0;
async function journey(name: string, run: () => Promise<void>) {
  try {
    await run();
  } finally {
    for (const peer of peers) peer.close();
    peers.length = 0;
  }
  await drained();
  console.log(`ok ${++passed} - ${name}`);
}

try {
  await journey(
    'upgrade version, origin, malformed JSON, binary and oversized frames',
    async () => {
      equal(await handshake(port, '/v1'), 101, 'upgrade control');
      equal(await handshake(port, '/v2'), 404, 'unknown protocol version');
      equal(await handshake(port, '/v1', 'Origin: https://example.invalid\r\n'), 403, 'browser origin');
      const valid = JSON.stringify({ id: 1, op: 'join', topic: 'board', token: writer });
      const boundary = await open();
      boundary.send(valid.padEnd(4096));
      accepted(await boundary.next());
      const badFrames = [
        ['{', 1007],
        [new TextEncoder().encode(valid), 1003],
        [valid.padEnd(4097), 1009],
        [JSON.stringify({ id: 0, op: 'leave' }), 1008],
      ] as const;
      for (const [data, code] of badFrames) {
        const peer = await open();
        peer.send(data);
        const actual = await closed(peer);
        // Cowboy may reject from the frame header while the oversized body is still in flight.
        if (!(code === 1009 && actual === 0)) equal(actual, code, 'frame rejection');
        equal(peer.inbox.length, 0, 'invalid frame received a reply');
      }
    },
  );

  await journey('a raw TCP disconnect removes an active subscription without a close frame', async () => {
    using socket = await Deno.connect({ hostname: '127.0.0.1', port });
    equal(await upgrade(socket, port, '/v1'), 101, 'upgrade');
    const data = new TextEncoder().encode(
      JSON.stringify({ id: 1, op: 'join', topic: 'board', token: reader }),
    );
    check(data.length < 126, 'short frame required');
    const mask = crypto.getRandomValues(new Uint8Array(4));
    const frame = new Uint8Array([0x81, 0x80 | data.length, ...mask, ...data.map((b, i) => b ^ mask[i % 4])]);
    for (let i = 0; i < frame.length;) i += await socket.write(frame.subarray(i));
    for (let i = 0; i < 100; i++) {
      if ((await server.command('status')).subscribers === 1) return;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    throw Error('no subscription');
  });

  await journey(
    'denied join, read-only role and invalid commands preserve board state',
    async () => {
      await read(denied, 403);
      const peer = await open();
      rejected(await peer.request({ op: 'join', topic: 'board', token: denied }), 'forbidden');
      const entrance = { op: 'join', topic: 'world', z: 0, x: 0, y: 0 };
      rejected(await peer.request({ ...entrance, token: reader }), 'forbidden');
      rejected(await peer.request({ ...entrance, token: writer, x: 8 }), 'invalid');
      const initial = await board(peer, reader);
      rejected(await peer.request({ ...entrance, token: writer }), 'invalid');
      equal(initial.cards.length, 6, 'initial cards');
      equal(initial, await read(reader), 'reader snapshot');
      const card = initial.cards[0];
      rejected(await peer.request(move(card)), 'forbidden');
      const editor = await open();
      await board(editor);
      for (const input of [move(card, card.lane), move(card, 'unknown'), { op: 'move' }]) {
        rejected(await editor.request(input), 'invalid');
      }
      rejected(await editor.request({ ...move(card), card: 999 }), 'conflict');
      equal(await read(writer), initial, 'board after rejections');
    },
  );

  await journey(
    'two editors race on one card, observer and late joiner see the winner',
    async () => {
      const a = await open(), b = await open(), observer = await open();
      const before = await board(a);
      equal(await board(b), before, 'second editor');
      equal(await board(observer, reader), before, 'observer');
      const card = before.cards[0];
      const lanes = ['doing', 'done', 'todo'].filter((lane) => lane !== card.lane);
      const replies = await Promise.all([
        a.request(move(card, lanes[0])),
        b.request(move(card, lanes[1])),
      ]);
      const winner = replies.findIndex((r) => r.ok === true);
      check(winner >= 0, 'both moves failed');
      rejected(replies[1 - winner], 'conflict');
      const after = await read(writer);
      equal(after.version, before.version + 1, 'single commit');
      equal(after.cards[0].lane, lanes[winner], 'winning lane');
      check(after.cards[0].rev !== card.rev, 'revision did not change');
      for (const peer of [a, b, observer]) {
        equal((await push(peer, 'board')).state, after, 'fanout');
      }
      equal(await board(await open()), after, 'late join');
    },
  );

  await journey('lost reply, reconnect and board restart retain exactly one commit', async () => {
    const editor = await open(), watcher = await open();
    const before = await board(editor);
    equal(await board(watcher), before, 'second editor before lost reply');
    const command = move(before.cards[1]);
    editor.send({ ...command, op: 'lose', id: 90 });
    equal(await closed(editor), 1011, 'simulated lost reply');
    check(!editor.inbox.some((m) => m.id === 90), 'lost reply arrived');
    const after = (await push(watcher, 'board')).state;
    equal(after.version, before.version + 1, 'committed version');
    equal(after.cards[1].lane, command.to, 'committed move');
    const replacement = await open();
    equal(await board(replacement), after, 'reconnect without replay');
    // An independent editor still holding that exact move cannot duplicate it.
    rejected(await watcher.request(command), 'conflict');
    accepted(await server.command('restart'));
    await Promise.all([closed(watcher), closed(replacement)]);
    await drained();
    equal(await read(writer), after, 'stored snapshot');
    equal(await board(await open()), after, 'new subscription');
  });

  await journey(
    'stalled consumer gets latest, pending board wakeup cannot cross topics',
    async () => {
      const editor = await open(), slow = await open(false);
      let current = await board(editor);
      await board(slow);
      async function advance() {
        accepted(await editor.request(move(current.cards[0])));
        current = (await push(editor, 'board')).state;
      }
      await advance();
      const first = await push(slow, 'board');
      equal(first.state, current, 'first update');
      for (let i = 0; i < 32; i++) await advance();
      // A reply fences earlier frames on this socket while the first credit is held.
      rejected(await slow.request({ op: 'unknown' }), 'invalid');
      equal(slow.inbox.length, 0, 'extra pushes before seen');
      slow.send({ seen: first.seq });
      const latest = await push(slow, 'board');
      equal(latest.state, current, 'collapsed burst');
      await advance();
      accepted(await slow.request({ op: 'leave' }));
      equal(slow.inbox.length, 0, 'extra pushes before leave');
      await world(slow, 0, 0, 0);
      accepted(await slow.request({ op: 'step', dir: 'east' }));
      const next = await push(slow, 'world');
      slow.send({ seen: latest.seq });
      await advance();
      // Another player sees the batch complete while this socket still owes a world acknowledgement.
      const witness = await open();
      await world(witness, 0, 7, 7);
      accepted(await slow.request({ op: 'step', dir: 'east' }));
      const observed = await zoneUpdate(witness, (s) => s.count === 2 && occupied(s, 2, 0));
      rejected(await slow.request({ op: 'unknown' }), 'invalid');
      equal(slow.inbox.length, 0, 'old acknowledgement released world credit');
      slow.send({ seen: next.seq });
      const released = (await push(slow, 'world')).state;
      equal(released.rev, observed.rev, 'latest world update');
      equal(position(released), [0, 2, 0], 'current world position');
    },
  );

  await journey(
    'zone crossing, spoof rejection, pipelined steps and disconnect cleanup',
    async () => {
      const west = await open(), east = await open(), walker = await open();
      const home = await world(west, 0, 0, 0);
      await world(east, 1, 1, 0);
      const joined = await world(walker, 0, 7, 0);
      equal(joined.count, 2, 'joined zone population');
      await zoneUpdate(west, (s) => s.count === 2);
      rejected(await walker.request({ op: 'step', dir: 'east', player: home.player }), 'invalid');
      const crossed = accepted(await walker.request({ op: 'step', dir: 'east' }));
      equal(position(crossed), [1, 0, 0], 'crossing east');
      const remaining = await zoneUpdate(west, (s) => s.count === 1);
      equal(remaining.cells, [[0, 0, 1]], 'old zone');
      const arrived = await zoneUpdate(east, (s) => s.count === 2);
      check(occupied(arrived, 0, 0), 'arrival missing');
      const [north, south] = await Promise.all(
        ['north', 'south'].map((dir) => walker.request({ op: 'step', dir })),
      );
      equal(position(accepted(north)), [13, 0, 7], 'wrap north');
      equal(position(accepted(south)), [1, 0, 0], 'wrap south');
      walker.close();
      equal((await zoneUpdate(east, (s) => s.count === 1)).cells, [[1, 0, 1]], 'disconnected player removed');
    },
  );

  await journey('opt-in card changes recover through a fresh join', async () => {
    const observer = await open(false), editor = await open();
    const join = { op: 'join', topic: 'board', token: reader, patch: true };
    const current = accepted(await observer.request(join)).state;
    const old = await board(editor);
    accepted(await editor.request(move(old.cards[0])));
    const first = await push(observer, 'board');
    const changed = await read(reader);
    equal(first.state.base, current.version, 'patch starts at join');
    equal(first.state.changed, [changed.cards[0]], 'changed row');
    for (let i = 1; i < 4; i++) accepted(await editor.request(move(old.cards[i])));
    observer.send({ seen: first.seq });
    const next = await push(observer, 'board');
    const latest = await read(reader);
    equal(next.state.base, first.state.version, 'next base');
    equal(next.state.changed, latest.cards.slice(1, 4), 'coalesced changes');
    equal(next.state.version, latest.version, 'new version');
    accepted(await observer.request({ op: 'leave' }));
    equal(accepted(await observer.request(join)).state, latest, 'rejoin restores full state');
  });

  if (Deno.args.includes('--quiet')) {
    await journey('unjoined and stalled clients expire while a quiet reader survives', async () => {
      const unjoined = await open();
      const idle = await open(), stalled = await open(false), writer = await open();
      await board(idle, reader);
      await board(stalled, reader);
      const initial = await board(writer);
      accepted(await writer.request(move(initial.cards[1])));
      await push(stalled, 'board');
      await push(idle, 'board');
      await new Promise((resolve) => setTimeout(resolve, 17000));
      equal(await closed(unjoined), 1008, 'first join expiry');
      equal(await closed(stalled), 1008, 'stalled credit expiry');
      await new Promise((resolve) => setTimeout(resolve, 60000));
      accepted(await writer.request(move(initial.cards[2])));
      equal((await push(idle, 'board')).state, await read(reader), 'quiet subscriber survived');
    });
  }

  await journey('revocation blocks pushes, HTTP reads and rejoin', async () => {
    const editor = await open(), subscriber = await open();
    const before = await board(editor);
    await board(subscriber, reader);
    const sender = await open();
    await board(sender, reader);
    accepted(await server.command('revoke'));
    sender.send({ ...move(before.cards[0]), id: 75 });
    equal(await closed(sender), 1008, 'revoked command');
    accepted(await editor.request(move(before.cards[0])));
    equal(await closed(subscriber), 1008, 'permission revoked');
    equal(subscriber.inbox.length, 0, 'state sent after revocation');
    await read(reader, 403);
    const retry = await open();
    rejected(await retry.request({ op: 'join', topic: 'board', token: reader }), 'forbidden');
  });
  console.log(`${passed} journeys passed, all connections and memberships drained`);
} finally {
  await server.stop();
}
