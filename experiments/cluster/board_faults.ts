// Exercise the shared transition across withheld credit, a missed hint and rejoin.
import { assert, assertEquals, assertThrows } from '@std/assert';
import { applyBoard, close, drained, join, lab, log, move, until } from './lab.ts';

const [strategy = 'delta'] = Deno.args;
assert(strategy === 'delta' || strategy === 'since');
await lab(
  'board',
  async (a, b) => {
    const writer = await join(a, 1, 'board', true, 'delta');
    const reader = await join(b, 2, 'board', true, 'delta');
    const slow = await join(b, 3, 'board', false, 'delta');
    const commit = async (id: number) => {
      const next = writer.state.version + 1;
      assert((await writer.client.request(move(writer.state.cards[id - 1]))).ok);
      await until(() => writer.state.version === next && reader.state.version === next, 'committed version');
      assertEquals(reader.state, await a.command('durable'));
    };
    await commit(160);
    const first = await slow.client.next();
    assertEquals(first.state.changed.length, 1);
    const firstView = applyBoard(slow.state, first.state);
    assertEquals(firstView, reader.state);
    assertThrows(() => applyBoard(reader.state, first.state), Error, 'board gap');
    const bad = { ...first.state, changed: [...first.state.changed, ...first.state.changed] };
    assertThrows(() => applyBoard(slow.state, bad), Error, 'invalid card');
    for (const id of [2, 3, 2]) await commit(id);
    assertEquals(slow.client.inbox, []);
    slow.client.send({ seen: first.seq });
    const recovered = await slow.client.next();
    if (strategy === 'since') {
      assertEquals(recovered.state.changed.length, 2);
      assertEquals(applyBoard(firstView, recovered.state), reader.state);
    } else assertEquals(recovered.state, reader.state);
    await close([slow]);
    await b.command('cut');
    await commit(1);
    await b.command('heal');
    await until(async () => (await b.status()).link.connected, 'relay recovery');
    const fresh = await join(b, 3, 'board', true, 'delta');
    assertEquals(fresh.state, writer.state);
    await b.command({ revoke: 3 });
    await until(() => fresh.client.ws.readyState === WebSocket.CLOSED, 'revoked reader');
    assertEquals((await fresh.client.closed).code, 1008);
    await commit(159);
    await close([writer, reader]);
    await Promise.all([drained(a, 1), drained(b, 0)]);
    log({
      case: 'board transitions',
      first: first.state.version,
      strategy,
      recovered: recovered.state.version,
      full: Boolean(recovered.state.cards),
      final: reader.state.version,
      repairs: (await b.status()).board.repairs,
    });
  },
  strategy,
  160,
);
