import { assert, assertEquals, assertThrows } from '@std/assert';
import { connect } from '../../apps/zev_websocket/priv/zev-socket.js';
import { type Json, startServer } from './client.ts';

const delay = (ms: number) => new Promise((ok) => setTimeout(ok, ms));
async function until(test: () => boolean) {
  const end = Date.now() + 6000;
  while (!test()) {
    assert(Date.now() < end, 'timed out waiting for the channel');
    await delay(15);
  }
}

Deno.test('a lost reply rejoins only its named slot and keeps the sibling live', async () => {
  const server = await startServer();
  let tokens = 0, joins = 0, observers = 0;
  const c = connect(server.url, {
    token: () => {
      tokens++;
      return server.writer;
    },
  });
  const views: Json[] = [], copies: Json[] = [];
  try {
    const editor = c.join<Json>('board', {}, {
      onState(view) {
        views.push(view);
      },
      onStatus(s) {
        if (s === 'ready') joins++;
      },
    });
    const watcher = c.join<Json>('board', {}, {
      onState(view) {
        copies.push(view);
      },
      onStatus(s) {
        if (s === 'ready') observers++;
      },
    });
    assertEquals(await editor.send({ op: 'refresh' }), { ok: false, error: 'not_ready' });
    await until(() => joins === 1 && observers === 1);
    assertEquals(views[0], copies[0]);
    const card = views[0].cards[0];
    const move = { card: card.id, rev: card.rev, to: card.lane === 'todo' ? 'doing' : 'todo' };
    assertEquals(await editor.send({ op: 'lose', ...move }), { ok: null });
    await until(() => joins === 2 && copies.length === 2);
    assertEquals(views.at(-1), copies.at(-1));
    assertEquals(views.at(-1)?.version, views[0].version + 1);
    assertEquals(await watcher.send({ op: 'move', ...move }), { ok: false, error: 'conflict' });
    assertEquals(tokens, 1);
    assertEquals(observers, 1);
    editor.leave();
    const next = copies.at(-1)?.cards[1];
    assertEquals(
      (await watcher.send({
        op: 'move',
        card: next.id,
        rev: next.rev,
        to: next.lane === 'todo' ? 'doing' : 'todo',
      })).ok,
      true,
    );
    await until(() => copies.length === 3);
    watcher.leave();
    assertEquals(await watcher.send({ op: 'move' }), { ok: false, error: 'not_ready' });
  } finally {
    c.close();
    await server.stop();
  }
});

type Frame = Record<string, unknown>;

// A controllable peer exercises ordering and failure cases independently
// of the Erlang adapter. Every connection uses a real loopback WebSocket.
async function peer(test: (url: string, frames: Frame[], sockets: WebSocket[]) => Promise<void>) {
  const frames: Frame[] = [];
  const sockets: WebSocket[] = [];
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, (request) => {
    const { socket, response } = Deno.upgradeWebSocket(request);
    sockets.push(socket);
    socket.onmessage = (event) => {
      const f = JSON.parse(event.data);
      frames.push(f);
      if (f.op === 'join' && f.topic !== 'pending') {
        socket.send(JSON.stringify({ id: f.id, slot: f.slot, ok: true, state: { n: 0 } }));
      }
    };
    return response;
  });
  try {
    await test('ws://127.0.0.1:' + server.addr.port, frames, sockets);
  } finally {
    for (const s of sockets) if (s.readyState === 1) s.close();
    await server.shutdown();
  }
}

Deno.test('push application gates seen, replies bypass credit, failed application resyncs', () =>
  peer(async (url, frames, sockets) => {
    let ready = 0;
    const applied = Promise.withResolvers<void>();
    const views: number[] = [];
    const c = connect(url);
    try {
      const a = c.join<{ n: number }>('board', {}, {
        async onState({ n }) {
          views.push(n);
          if (n === 1) await applied.promise;
          if (n === 2) throw Error('stale patch');
        },
        onStatus(status) {
          if (status === 'ready') ready++;
        },
      });
      await until(() => ready === 1);
      const slot = frames[0].slot;
      assert(!('token' in frames[0]));
      const first = a.send({ op: 'change' });
      await until(() => frames.length === 2);
      const push = (n: number) =>
        sockets[0].send(JSON.stringify({ topic: 'board', slot, seq: n, state: { n } }));
      push(1);
      sockets[0].send(JSON.stringify({ slot, id: frames[1].id, ok: true, accepted: true }));
      assertEquals(await first, { ok: true, accepted: true });
      assertEquals(views, [0, 1]);
      assert(!frames.some((f) => f.seen));
      applied.resolve();
      await until(() => frames.some((f) => f.seen === 1));
      push(2);
      await until(() => ready === 2);
      assert(!frames.some((f) => f.seen === 2));
      assert(frames.some((f) => f.op === 'leave' && f.slot === slot));
      assertEquals(views, [0, 1, 2, 0]);
      assertEquals(sockets.length, 1);
    } finally {
      c.close();
    }
  }));

Deno.test('disconnect never resends writes and consults the application before retry', () =>
  peer(async (url, frames, sockets) => {
    let ready = 0, tokens = 0;
    const checks: number[] = [];
    const closed: number[] = [];
    const c = connect(url, {
      token: () => String(++tokens),
      check: (code) => {
        checks.push(code);
        return code !== 4401;
      },
      onStatus(status, code) {
        if (status === 'closed') closed.push(code!);
      },
    });
    try {
      const m = c.join('board', {}, {
        onState() {},
        onStatus(status) {
          if (status === 'ready') ready++;
        },
      });
      await until(() => ready === 1);
      const sent = m.send({ op: 'write' });
      await until(() => frames.length === 2);
      sockets[0].close(4408);
      assertEquals(await sent, { ok: null });
      await until(() => ready === 2);
      assertEquals(frames.filter((f) => f.op === 'write').length, 1);
      assertEquals(frames.filter((f) => f.op === 'join').map((f) => f.token), ['1', '2']);
      sockets[1].close(4401);
      await until(() => closed.length === 1);
      assertEquals(closed, [4401]);
      assertEquals(checks, [4408, 4401]);
      assertEquals(sockets.length, 2);
    } finally {
      c.close();
    }
  }));

Deno.test('validate fields and local limits, settle unanswered writes on leave', () =>
  peer(async (url, frames) => {
    assertThrows(() => connect(url, { retries: -1 }));
    const c = connect(url);
    let ready = 0;
    try {
      assertThrows(() => c.join('board', { slot: 3 }, { onState() {} }));
      const m = c.join('board', {}, {
        onState() {},
        onStatus(s) {
          if (s === 'ready') ready++;
        },
      });
      await until(() => ready === 1);
      for (const extra of [{ slot: 'x' }, { id: 4 }, { token: 'secret' }, { seen: 1 }, { op: 'join' }]) {
        assertEquals(await m.send({ op: 'echo', ...extra }), { ok: false, error: 'invalid' });
      }
      assertEquals(await m.send({ op: 'echo', text: '🪁'.repeat(1024) }), { ok: false, error: 'too_large' });
      const writes = Array.from({ length: 8 }, () => m.send({ op: 'write' }));
      assertEquals(await m.send({ op: 'write' }), { ok: false, error: 'busy' });
      await until(() => frames.length === 9);
      m.leave();
      assertEquals(await Promise.all(writes), Array(8).fill({ ok: null }));
    } finally {
      c.close();
    }
  }));

Deno.test('leave aborts an outstanding render without sending stale credit', () =>
  peer(async (url, frames, sockets) => {
    const c = connect(url);
    const rendering = Promise.withResolvers<AbortSignal>();
    const pending = Promise.withResolvers<void>();
    let ready = 0;
    try {
      const first = c.join<{ n: number }>('board', {}, {
        async onState({ n }, signal) {
          if (n === 1) {
            rendering.resolve(signal);
            await pending.promise;
          }
        },
        onStatus(s) {
          if (s === 'ready') ready++;
        },
      });
      const other = c.join('board', {}, {
        onState() {},
        onStatus(s) {
          if (s === 'ready') ready++;
        },
      });
      await until(() => ready === 2);
      sockets[0].send(JSON.stringify({ topic: 'board', slot: frames[0].slot, seq: 7, state: { n: 1 } }));
      const signal = await rendering.promise;
      first.leave();
      assert(signal.aborted);
      pending.resolve();
      await until(() => frames.some((f) => f.op === 'leave'));
      const reply = other.send({ op: 'echo' });
      await until(() => frames.some((f) => f.op === 'echo'));
      const command = frames.find((f) => f.op === 'echo')!;
      sockets[0].send(JSON.stringify({ slot: command.slot, id: command.id, ok: true }));
      assertEquals(await reply, { ok: true });
      assert(!frames.some((f) => f.seen));
      assertEquals(sockets.length, 1);
    } finally {
      c.close();
    }
  }));

Deno.test('bounded retries and terminal policy failures', async () => {
  for (const code of [4401, 4400, 4408]) {
    await peer(async (url, frames, sockets) => {
      const closed = Promise.withResolvers<number>();
      const c = connect(url, {
        retries: 1,
        onStatus(status, code) {
          if (status === 'closed') closed.resolve(code!);
        },
      });
      try {
        c.join('test', {}, { onState() {} });
        await until(() => frames.length === 1);
        sockets[0].close(code);
        if (code === 4408) {
          await until(() => frames.length === 2);
          sockets[1].close(code);
        }
        assertEquals(await closed.promise, code);
        assertEquals(sockets.length, code === 4408 ? 2 : 1);
      } finally {
        c.close();
      }
    });
  }
});

Deno.test('leaving a pending join preserves a sibling write on the same transport', () =>
  peer(async (url, frames, sockets) => {
    let ready = false, rendered = false;
    const c = connect(url, { retries: 0 });
    try {
      const board = c.join('board', {}, {
        onState() {},
        onStatus(s) {
          if (s === 'ready') ready = true;
        },
      });
      await until(() => ready);
      const other = c.join('pending', {}, {
        onState() {
          rendered = true;
        },
      });
      const command = board.send({ op: 'write' });
      await until(() => frames.length === 3);
      other.leave();
      const [, joining, write] = frames;
      sockets[0].send(JSON.stringify({ slot: joining.slot, id: joining.id, ok: true, state: {} }));
      await until(() => frames.some((f) => f.op === 'leave' && f.slot === joining.slot));
      sockets[0].send(JSON.stringify({ slot: write.slot, id: write.id, ok: true, committed: true }));
      assertEquals(await command, { ok: true, committed: true });
      assert(!rendered);
      assertEquals(sockets.length, 1);
    } finally {
      c.close();
    }
  }));

Deno.test('access check retries preserve the original reason and stop on denial', () =>
  peer(async (url, frames, sockets) => {
    const checked: number[] = [];
    const stopped = Promise.withResolvers<number>();
    const c = connect(url, {
      check(code) {
        checked.push(code);
        if (checked.length === 1) throw Error('offline');
        return false;
      },
      onStatus(s, code) {
        if (s === 'closed') stopped.resolve(code!);
      },
    });
    try {
      c.join('board', {}, { onState() {} });
      await until(() => frames.length === 1);
      sockets[0].close(4401);
      assertEquals(await stopped.promise, 4401);
      assertEquals(checked, [4401, 4401]);
      assertEquals(sockets.length, 1);
    } finally {
      c.close();
    }
  }));
