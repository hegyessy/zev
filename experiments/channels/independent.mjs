import assert from 'node:assert/strict';
import { on, once } from 'node:events';
import { json } from 'node:stream/consumers';

const { port, reader, writer } = await json(process.stdin);
const host = '127.0.0.1:' + port;
const signal = AbortSignal.timeout(10000);
const preview = await fetch('http://' + host + '/board', {
  headers: { Authorization: 'Bearer ' + reader },
  signal,
});
assert.equal(preview.status, 200);
const board = await preview.json();
assert.equal(typeof board.version, 'number');
assert.ok(Array.isArray(board.cards));

const socket = new WebSocket('ws://' + host + '/v1');
const frames = on(socket, 'message', { signal, close: ['close'] });
const send = (data) => socket.send(JSON.stringify(data));
let last = 0;

// Consume replies and pushes in either order, including an earlier pending view.
async function command(data, topic, current) {
  send(data);
  let reply, view;
  while (!reply || (current && !view)) {
    const { value, done } = await frames.next();
    assert.ok(!done, 'closed during ' + data.op);
    const frame = JSON.parse(value[0].data);
    if ('id' in frame) {
      assert.equal(frame.id, data.id);
      assert.equal(frame.ok, true, frame.error);
      reply = frame;
    } else if (frame.topic === topic) {
      assert.ok(frame.seq > last);
      last = frame.seq;
      if (current(frame.state)) view = frame.state;
      send({ seen: last });
    }
  }
  return { reply, view };
}

try {
  await once(socket, 'open', { signal });
  const { reply: { state } } = await command({ id: 1, op: 'join', topic: 'board', token: writer });
  assert.ok(state.version >= board.version);
  const card = state.cards.find((c) => c.lane !== 'doing');
  assert.ok(card, 'need a card outside doing');
  const { view: moved } = await command(
    { id: 2, op: 'move', card: card.id, rev: card.rev, to: 'doing' },
    'board',
    (s) => s.version > state.version,
  );
  const updated = moved.cards.find((c) => c.id === card.id);
  assert.equal(updated.lane, 'doing');
  assert.notEqual(updated.rev, card.rev);
  await command({ id: 3, op: 'leave' });

  const { reply: join } = await command({
    id: 4,
    op: 'join',
    topic: 'world',
    token: writer,
    z: 0,
    x: 7,
    y: 0,
  });
  const position = (s) => [s.z, s.x, s.y];
  assert.deepEqual(position(join.state), [0, 7, 0]);
  const { reply, view } = await command({ id: 5, op: 'step', dir: 'east' }, 'world', (s) => s.z === 1);
  assert.deepEqual(position(reply), [1, 0, 0]);
  assert.deepEqual(position(view), position(reply));
  assert.ok(view.player != null && view.player === join.state.player);
  assert.ok(view.cells.some(([x, y, count]) => x === 0 && y === 0 && count >= 1));
  console.log('PASS HTTP board, move and push, leave, world crossing and push');
} finally {
  await frames.return();
  socket.close();
}
