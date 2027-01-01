import { assertEquals } from '@std/assert';
import { fixture } from './edge.ts';

Deno.test('HTTP authentication, validation and idempotent writes', async () => {
  const site = await fixture();
  try {
    const base = site.native.replace('ws:', 'http:').replace('/native', '/api/');
    const auth = { authorization: 'Bearer ' + site.token };
    const denied = await fetch(base + 'board');
    assertEquals(denied.status, 401);
    assertEquals(denied.headers.get('www-authenticate'), 'Bearer');
    assertEquals(await denied.json(), { error: 'unauthorized' });
    const move = (body: string, type = 'application/json') =>
      fetch(base + 'moves', { method: 'POST', headers: { ...auth, 'content-type': type }, body });
    for (
      const [status, response, expected] of [
        [404, await fetch(base + 'unknown'), { error: 'not_found' }],
        [415, await move('{}', 'text/plain'), { error: 'unsupported_media_type' }],
        [400, await move('{'), { error: 'bad_json' }],
        [413, await move('a'.repeat(257)), { error: 'payload_too_large' }],
        [422, await move('{}'), { error: 'invalid', fields: { move: 'invalid' } }],
      ] as const
    ) {
      assertEquals(response.status, status);
      assertEquals(await response.json(), expected);
    }
    const command = { key: crypto.randomUUID(), revision: 0, column: 'doing' };
    const board = { revision: 1, column: 'doing' };
    for (const result of ['applied', 'replayed']) {
      const response = await move(JSON.stringify(command));
      assertEquals(await response.json(), { result, board });
    }
    const stale = await move(JSON.stringify({ ...command, key: crypto.randomUUID() }));
    assertEquals(stale.status, 409);
    assertEquals(await stale.json(), { error: 'conflict' });
    const read = await fetch(base + 'board', { headers: auth });
    assertEquals(read.headers.get('cache-control'), 'no-store');
    assertEquals(await read.json(), board);
  } finally {
    await site.close();
  }
});
