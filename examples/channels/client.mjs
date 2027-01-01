import assert from 'node:assert/strict';
import { on, once } from 'node:events';

const signal = AbortSignal.timeout(3000);
const socket = new WebSocket('ws://127.0.0.1:' + process.argv[2] + '/v1');
const frames = on(socket, 'message', { signal, close: ['close'] });
const send = (data) => socket.send(JSON.stringify(data));
const read = async () => JSON.parse((await frames.next()).value[0].data);

try {
  await once(socket, 'open', { signal });
  send({ id: 1, op: 'join', topic: 'visits', token: 'demo' });
  assert.deepEqual(await read(), { id: 1, ok: true, state: { count: 0 } });

  send({ id: 2, op: 'increment' });
  // A push may arrive before its command reply.
  const first = await read();
  const second = await read();
  const [reply, push] = 'id' in first ? [first, second] : [second, first];
  assert.deepEqual(reply, { id: 2, ok: true, count: 1 });
  assert.equal(push.topic, 'visits');
  assert.equal(push.state.count, 1);
  assert.ok(push.seq > 0);
  send({ seen: push.seq });

  send({ id: 3, op: 'leave' });
  assert.deepEqual(await read(), { id: 3, ok: true });
} finally {
  await frames.return();
  socket.close();
}

// Consume the same bytes a Ze'ev route can serve. The raw exchange above
// stays independent of the library.
const { connect } = await import('./zev-socket.mjs');
const ready = Promise.withResolvers();
const updated = Promise.withResolvers();
const client = connect('ws://127.0.0.1:' + process.argv[2] + '/v1', { token: () => 'demo' });
try {
  const visits = client.join('visits', {}, {
    onState({ count }) { if (count === 2) updated.resolve(count); },
    onStatus(status) { if (status === 'ready') ready.resolve(); },
  });
  await ready.promise;
  assert.deepEqual(await visits.send({ op: 'increment' }), { ok: true, count: 2 });
  assert.equal(await updated.promise, 2);
  visits.leave();
} finally {
  client.close();
}
