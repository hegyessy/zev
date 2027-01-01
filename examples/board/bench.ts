// Run from the checkout root after examples/board/run build.
import { assert, assertEquals } from '@std/assert';
import { connect } from '../../apps/zev_websocket/priv/zev-socket.js';
import { fixture } from './test/edge.ts';

const readers = 32;
const soak = Deno.env.get('BOARD_SOAK') === '1';
const base = Deno.env.get('BOARD_TEST_PG_PORT') ? 'postgres' : 'sqlite';
const site = await fixture({ socketsLimit: 2 * readers, writes: soak ? 10000 : 120 });
const peers: ReturnType<typeof connect>[] = [];
const revisions = new Array<number>(readers).fill(-1);
const ready = new Set<number>();
const replies: number[] = [];
const snapshots: number[] = [];
let target = 0;
let complete = Promise.withResolvers<number>();
let closed = 0;
function check() {
  if (ready.size === readers && revisions.every((v) => v === target)) {
    complete.resolve(performance.now());
  }
}

async function deadline<T>(result: Promise<T>) {
  let timer = 0;
  try {
    return await Promise.race([
      result,
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(Error('Timed out at revision ' + target)), 15000);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

function stats(samples: number[]) {
  const sorted = samples.toSorted((a, b) => a - b);
  const percentile = (p: number) => Number(sorted[Math.ceil(sorted.length * p) - 1].toFixed(2));
  return { p50: percentile(0.5), p95: percentile(0.95), max: percentile(1) };
}

// All eight requests race on the same revision. Alternate duplicate delivery
// of a single command with independent commands carrying different keys.
async function contend(revision: number, column: string) {
  const duplicate = revision % 2 === 0;
  const key = crypto.randomUUID();
  const board = { revision: revision + 1, column };
  const url = site.native.replace('ws:', 'http:').replace('/native', '/api/moves');
  const results = await Promise.all(Array.from({ length: 8 }, async () => {
    const response = await fetch(url, {
      method: 'POST',
      headers: { authorization: 'Bearer ' + site.token, 'content-type': 'application/json' },
      body: JSON.stringify({ revision, column, key: duplicate ? key : crypto.randomUUID() }),
      signal: AbortSignal.timeout(10000),
    });
    const body = await response.json();
    if (!duplicate && response.status === 409) {
      assertEquals(body, { error: 'conflict' });
      return 0;
    }
    assertEquals(response.status, 200);
    if (duplicate && body.result === 'replayed') {
      assertEquals(body, { result: 'replayed', board });
      return 0;
    }
    assertEquals(body, { result: 'applied', board });
    return 1;
  }));
  assertEquals(results.filter(Boolean).length, 1);
}

try {
  const members = revisions.map((_, i) => {
    const client = connect(site.native, {
      token: () => site.token,
      retries: 0,
      onStatus(s) {
        if (s === 'closed') closed++;
      },
    });
    peers.push(client);
    return client.join<{ revision: number }>('board', {}, {
      onState(state) {
        revisions[i] = state.revision;
        check();
      },
      onStatus(status) {
        if (status === 'ready') ready.add(i);
        check();
      },
    });
  });
  await deadline(complete.promise);
  const until = performance.now() + 60000;
  for (let revision = 0; revision <= 40 || (soak && performance.now() < until); revision++) {
    if (soak) await new Promise((resolve) => setTimeout(resolve, 80));
    target = revision + 1;
    complete = Promise.withResolvers<number>();
    const command = {
      op: 'move',
      revision,
      column: revision % 2 ? 'doing' : 'done',
      key: crypto.randomUUID(),
    };
    const start = performance.now();
    if (soak) {
      await contend(revision, command.column);
    } else {
      const reply = await deadline(members[revision % readers].send(command));
      assert(reply.ok === true && reply.result === 'applied');
    }
    const end = performance.now();
    const observed = await deadline(complete.promise);
    if (revision > 0) {
      replies.push(end - start);
      snapshots.push(observed - start);
    }
    const health = await fetch(site.native.replace('ws:', 'http:').replace('/native', '/ready'), {
      signal: AbortSignal.timeout(2000),
    });
    assertEquals(await health.json(), { ready: true });
  }
  assertEquals(closed, 0);
  console.log(JSON.stringify({
    backend: base,
    readers,
    moves: replies.length,
    writers: soak ? 8 : 1,
    closed,
    reply_ms: stats(replies),
    all_readers_ms: stats(snapshots),
  }));
} finally {
  for (const peer of peers) peer.close();
  await site.close();
}
