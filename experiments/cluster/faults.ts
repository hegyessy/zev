import { assert, assertEquals } from '@std/assert';
import { livePage } from '../../tools/browser/live.ts';
import { connect, type Json } from '../channels/client.ts';
import {
  close,
  delay,
  drained,
  type Host,
  join,
  lab,
  log,
  move,
  now,
  round,
  type Tab,
  until,
} from './lab.ts';

async function within<T>(promise: Promise<T>) {
  const deadline = Promise.withResolvers<never>();
  const timer = setTimeout(() => deadline.reject(Error('timeout waiting for frame/close')), 4000);
  try {
    return await Promise.race([promise, deadline.promise]);
  } finally {
    clearTimeout(timer);
  }
}
async function security(h: Host, grant: boolean) {
  const page = await livePage(h.page, grant ? h.setup : undefined);
  const reader = await page.stream('main');
  let buf = '';
  async function next() {
    while (true) {
      const idx = buf.indexOf('\n');
      if (idx < 0) {
        const { value, done } = await within(reader.read());
        assert(!done);
        buf += value;
      } else {
        const line = buf.slice(0, idx);
        buf = buf.slice(idx + 1);
        if (line.startsWith('data:')) {
          const view = JSON.parse(line.slice(5)).regions.main;
          if (!view.pending) return view;
          assert(!view.html && !view.insert);
        }
      }
    }
  }
  try {
    if (grant) {
      assert((await next()).html.includes('data-version'));
      await h.command('revoke_live');
    }
    const denied = await next();
    assert(denied.ended && !denied.html && !denied.insert);
  } finally {
    await reader.cancel();
  }
}
async function denied(h: Host, id: number, topic: string) {
  const c = await connect(h);
  try {
    const reply = await c.request({ op: 'join', topic, token: h.token(id) });
    assert(!reply.ok && reply.error === 'forbidden' && !('state' in reply));
  } finally {
    c.close();
  }
}
async function edit(t: Tab) {
  const v = t.state.version;
  assert((await t.client.request(move(t.state.cards[0]))).ok);
  await until(() => t.state.version === v + 1, 'writer view');
  return v + 1;
}
await lab('board', async (a, b, restart) => {
  // Both sites must recheck access even when the snapshot version is unchanged.
  for (const host of [a, b]) {
    await security(host, false);
    await security(host, true);
    const revoked = await join(host, 4, 'board');
    await host.command({ revoke: 4 });
    assertEquals((await within(revoked.client.closed)).code, 1008);
    await denied(host, 4, 'board');
  }
  const anonymous = await connect(b);
  try {
    const reply = await anonymous.request({ op: 'join', topic: 'board', token: 5 });
    assert(!reply.ok && reply.error === 'invalid' && !('state' in reply));
  } finally {
    anonymous.close();
  }
  const reader = await join(b, 2, 'board'), writer = await join(a, 1, 'board');
  const page = await b.live();
  const sync = async (v: number) => {
    await until(() => reader.state.version === v, 'remote WS');
    await page.until((h) => h.includes('data-version="' + v + '"'));
  };
  assertEquals((await reader.client.request(move(reader.state.cards[0]))).error, 'forbidden');
  const slow = await join(b, 3, 'board', false);
  await sync(await edit(writer));
  const first = await slow.client.next();
  const ignored = (await b.status()).board.ignored;
  await b.command('repeat');
  assertEquals((await b.status()).board.ignored, ignored + 1);
  for (let i = 0; i < 30; i++) await edit(writer);
  await sync(writer.state.version);
  assertEquals(slow.client.inbox.length, 0);
  slow.client.send({ seen: first.seq });
  const latest = await slow.client.next();
  assertEquals(latest.state, writer.state);
  await close([slow]);
  const align = async (h: Host = b) => {
    const reads = (await h.status()).board.reads;
    await until(async () => (await h.status()).board.reads > reads, 'next reconciliation');
  };
  await align();
  const baseline = (await b.status()).board.repairs;
  await b.command('miss');
  const dropped = now();
  const v = await edit(writer);
  await delay(60);
  assertEquals(reader.state.version, v - 1);
  await sync(v);
  const missed_ms = round(now() - dropped);
  assertEquals((await b.status()).link.dropped, 1);
  await b.command('cut');
  const next = await edit(writer);
  await delay(100);
  assertEquals(reader.state.version, next - 1);
  const heal = now();
  await b.command('heal');
  await sync(next);
  const heal_ms = round(now() - heal);
  assertEquals((await b.status()).board.repairs, baseline + 1);
  await align();
  await b.command('cut');
  const loss = now();
  const committed = await edit(writer);
  await a.stop(true);
  await sync(committed);
  const lost_writer_ms = round(now() - loss);
  const a2 = await restart(true);
  const survivor = await join(a2, 1, 'board');
  assertEquals(survivor.state, reader.state);
  await b.command('heal');
  await until(async () => (await b.status()).link.connected, 'rejoin');
  await align();
  await sync(await edit(survivor));
  assertEquals((await b.status()).board.repairs, baseline + 2);
  await page.close();
  await b.stop(true);
  await edit(survivor);
  const b2 = await restart(false);
  const rejoined = await join(b2, 2, 'board');
  assertEquals(rejoined.state, survivor.state);
  await until(async () => (await b2.status()).link.connected, 'reader rejoin');
  await align(b2);
  await edit(survivor);
  await until(() => rejoined.state.version === survivor.state.version, 'restarted subscriber');
  assertEquals(rejoined.state, survivor.state);
  assertEquals((await b2.status()).board.repairs, 0);
  await close([survivor, rejoined]);
  await Promise.all([drained(a2, 1), drained(b2, 0)]);
  log({
    case: 'board faults',
    coalesced: latest.state.version - first.state.version,
    missed_ms,
    heal_ms,
    lost_writer_ms,
    final: survivor.state.version,
  });
});

function matches(t: Tab, ...ids: number[]) {
  const rows = t.state.users.flatMap((u: Json) => new Array(u.tabs).fill(u.id));
  return rows.length === ids.length && ids.every((id, i) => id === rows[i]);
}

await lab('both', async (a, b, restart) => {
  const left = await join(a, 1, 'red'), right = await join(b, 2, 'red');
  const blue = await join(a, 513, 'blue');
  await denied(b, 513, 'red');
  await denied(a, 1, 'blue');
  const twin = await join(b, 1, 'red');
  await until(() => matches(left, 1, 1, 2) && matches(right, 1, 1, 2), 'two tabs');
  assert(matches(blue, 513));
  for (const bad of [{ position: -1 }, { position: 1000001 }, { position: 5, name: 'Fake' }]) {
    assertEquals((await twin.client.request({ op: 'cursor', ...bad })).error, 'invalid');
  }
  assert((await twin.client.request({ op: 'cursor', position: 77 })).ok);
  await until(() => left.state.users[0].cursors.includes(77), 'remote cursor');
  const ignore = (await a.status()).presence.ignored;
  await a.command('repeat');
  assertEquals((await a.status()).presence.ignored, ignore + 1);
  const crash = now();
  await b.command({ kill: 1 });
  await within(twin.client.closed);
  await until(() => matches(left, 1, 2) && matches(right, 1, 2), 'process death');
  const crash_ms = round(now() - crash);

  const migrant = await join(a, 3, 'red');
  const writer = await join(a, 1, 'board'), watch = await join(b, 2, 'board');
  await until(() => matches(right, 1, 2, 3), 'pre-split');
  const cut = now();
  await b.command('cut');
  await close([migrant]);
  const replacement = await join(b, 3, 'red');
  await until(() => matches(right, 1, 2, 3, 3), 'stale tab with replacement');
  assertEquals(right.state.users.length, 3);
  const v = await edit(writer);
  const expire_ms = await Promise.all([
    until(() => matches(left, 1), 'A local only').then(() => round(now() - cut)),
    until(() => matches(right, 2, 3), 'B local only').then(() => round(now() - cut)),
  ]);
  await b.command('repeat');
  assertEquals((await b.command({ view: 'red' })).tabs, 2);
  await until(() => watch.state.version === v, 'board catches up during split');
  const heal = now();
  await b.command('heal');
  await until(
    () => matches(left, 1, 2, 3) && matches(right, 1, 2, 3) && matches(replacement, 1, 2, 3),
    'heal after lease',
  );
  const heal_ms = round(now() - heal);
  const v2 = await edit(writer);
  await until(() => watch.state.version === v2, 'board and presence on same connection');
  assertEquals(watch.state, writer.state);
  await close([writer, watch]);

  const revoke = now();
  await Promise.all([a.command({ revoke: 3 }), b.command({ revoke: 3 })]);
  assertEquals((await within(replacement.client.closed)).code, 1008);
  await until(() => matches(left, 1, 2) && matches(right, 1, 2), 'revocation');
  const revoke_ms = round(now() - revoke);
  await denied(b, 3, 'red');
  assert(matches(blue, 513));
  const loss = now();
  await a.stop(true);
  await until(() => matches(right, 2), 'node expiry');
  const loss_ms = round(now() - loss);
  const a2 = await restart(true);
  await a2.command({ revoke: 3 });
  const resumed = await join(a2, 1, 'red');
  await until(() => matches(resumed, 1, 2) && matches(right, 1, 2), 'new epoch');
  assertEquals(resumed.state, right.state);
  assertEquals((await a2.command('board')).version, v2);
  await close([resumed, right]);
  await Promise.all([drained(a2, 1), drained(b, 0)]);
  log({ case: 'presence faults', crash_ms, expire_ms, heal_ms, revoke_ms, loss_ms });
});

// Drop the last update even though the transport ACKs it. No more user
// actions should be necessary for the peer to notice and repair the gap.
await lab('presence', async (a, b) => {
  const left = await join(a, 1, 'red'), right = await join(b, 2, 'red');
  await until(() => matches(left, 1, 2) && matches(right, 1, 2), 'initial presence');
  const before = await a.status();
  await b.command('miss_delta');
  const start = now();
  assert((await left.client.request({ op: 'cursor', position: 81 })).ok);
  await until(() => right.state.users[0].cursors[0] === 81, 'silent gap repair');
  const repair_ms = round(now() - start);
  const receiver = await b.status();
  assertEquals(receiver.link.dropped, 1);
  assertEquals(receiver.presence.gaps, 1);
  assertEquals((await a.status()).link.snapshots, before.link.snapshots + 1);
  const slow = await join(b, 3, 'red', false);
  await until(() => matches(right, 1, 2, 3), 'slow tab');
  // The first push can be the wakeup from this tab's own join.
  for (let position = 100; position <= 120; position++) {
    assert((await left.client.request({ op: 'cursor', position })).ok);
    await until(() => right.state.users[0].cursors[0] === position, 'paced updates');
  }
  const held = await slow.client.next();
  assertEquals(slow.client.inbox.length, 0);
  slow.client.send({ seen: held.seq });
  const replacement = await slow.client.next();
  assertEquals(replacement.state.full.length, 3);
  assert(replacement.state.full.some((row: unknown[]) => row[1] === 1 && row[3] === 120));
  await close([left, right, slow]);
  await Promise.all([drained(a, 0), drained(b, 0)]);
  log({ case: 'delta faults', repair_ms, gaps: receiver.presence.gaps, slow_full: true });
});
