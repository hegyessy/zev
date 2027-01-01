import { assertEquals } from '@std/assert';
import { connect } from '../../../apps/zev_websocket/priv/zev-socket.js';
import { fixture } from './edge.ts';

Deno.test('HTTP and socket commands share a write limit while receipt reads remain available', async () => {
  const site = await fixture({ writes: 1 });
  const client = connect(site.native, { token: () => site.token, retries: 0 });
  const ready = Promise.withResolvers<void>();
  const timer = setTimeout(() => ready.reject(Error('Join timeout')), 10000);
  try {
    const member = client.join('board', {}, {
      onState() {},
      onStatus(status) {
        if (status === 'ready') ready.resolve();
      },
    });
    await ready.promise;
    const command = { key: crypto.randomUUID(), column: 'doing', revision: 0 };
    const send = () =>
      fetch(site.native.replace('ws:', 'http:').replace('/native', '/api/moves'), {
        method: 'POST',
        headers: { authorization: 'Bearer ' + site.token, 'content-type': 'application/json' },
        body: JSON.stringify(command),
        signal: AbortSignal.timeout(5000),
      });
    const board = { revision: 1, column: 'doing' };
    assertEquals(await (await send()).json(), { result: 'applied', board });
    assertEquals(await member.send({ op: 'move', ...command }), { ok: false, error: 'rate_limited' });
    const response = await send();
    assertEquals(response.status, 429);
    assertEquals(response.headers.get('retry-after'), '10');
    assertEquals(await response.json(), { error: 'rate_limited' });
    const receipt = await member.send({ op: 'receipt', key: command.key });
    assertEquals(receipt.ok && receipt.board, board);
  } finally {
    clearTimeout(timer);
    client.close();
    await site.close();
  }
});
