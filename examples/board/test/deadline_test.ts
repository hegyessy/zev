import { assertEquals } from '@std/assert';
import { fixture } from './edge.ts';

Deno.test('join, credit and heartbeat deadlines on the shared HTTP listener', async () => {
  const site = await fixture({ socketsLimit: 6 });
  const sockets: WebSocket[] = [];
  const deadline = Promise.withResolvers<never>();
  const timer = setTimeout(() => deadline.reject(Error('Socket deadlines did not fire')), 60000);
  function open(join: boolean, acknowledge: boolean) {
    const ws = new WebSocket(site.native);
    sockets.push(ws);
    const joined = Promise.withResolvers<void>();
    const updated = Promise.withResolvers<void>();
    const closed = Promise.withResolvers<number>();
    ws.onopen = () => {
      if (join) ws.send(JSON.stringify({ id: 1, op: 'join', topic: 'board', token: site.token }));
      else joined.resolve();
    };
    ws.onmessage = ({ data }) => {
      const frame = JSON.parse(data);
      if (frame.id === 1 && frame.ok) joined.resolve();
      if (frame.seq && frame.state?.revision === 1) {
        if (acknowledge) ws.send(JSON.stringify({ seen: frame.seq }));
        updated.resolve();
      }
    };
    ws.onclose = ({ code }) => closed.resolve(code);
    return { joined: joined.promise, updated: updated.promise, closed: closed.promise };
  }
  try {
    const idle = open(false, false);
    const slow = open(true, false);
    const active = open(true, true);
    await Promise.race([Promise.all([idle.joined, slow.joined, active.joined]), deadline.promise]);
    const base = site.native.replace('ws:', 'http:').replace('/native', '');
    const response = await fetch(base + '/api/moves', {
      method: 'POST',
      headers: { authorization: 'Bearer ' + site.token, 'content-type': 'application/json' },
      body: JSON.stringify({ key: crypto.randomUUID(), revision: 0, column: 'doing' }),
      signal: AbortSignal.timeout(5000),
    });
    assertEquals((await response.json()).result, 'applied');
    await Promise.race([Promise.all([slow.updated, active.updated]), deadline.promise]);
    assertEquals(await Promise.race([idle.closed, deadline.promise]), 4408);
    assertEquals(await Promise.race([slow.closed, deadline.promise]), 4408);
    // No more commands or pushes. The heartbeat alone must recheck the grant.
    await site.revoke();
    assertEquals(await Promise.race([active.closed, deadline.promise]), 4401);
    const ready = await fetch(base + '/ready', { signal: AbortSignal.timeout(3000) });
    assertEquals(await ready.json(), { ready: true });
  } finally {
    clearTimeout(timer);
    for (const ws of sockets) ws.close();
    await site.close();
  }
});
