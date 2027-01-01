// Two independently paced memberships on one v1 WebSocket.
import { type Json, startServer } from './client.ts';
const server = await startServer();
const socket = new WebSocket(server.url);
const inbox: Json[] = [];
const timeout = setTimeout(() => {
  throw Error('dual test timeout');
}, 10000);
socket.onmessage = ({ data }) => inbox.push(JSON.parse(data));
const pause = () => new Promise((r) => setTimeout(r, 2));
function check(ok: boolean) {
  if (!ok) throw Error('unexpected dual membership state');
}
function send(slot: string, data: Json) {
  socket.send(JSON.stringify({ slot, ...data }));
}
async function take(slot: string, key: string, id?: number) {
  for (;;) {
    const i = inbox.findIndex((m) => m.slot === slot && key in m && (id === undefined || m.id === id));
    if (i >= 0) return inbox.splice(i, 1)[0];
    await pause();
  }
}
async function command(slot: string, id: number, data: Json) {
  send(slot, { ...data, id });
  const reply = await take(slot, 'id', id);
  check(reply.ok === true);
  return reply;
}
async function play(id: number, x: number) {
  const moved = await command('B', id, { op: 'step', dir: 'east' });
  check(moved.x === x);
  for (;;) {
    const update = await take('B', 'seq');
    send('B', { seen: update.seq });
    if (update.state.x === x) return;
  }
}
try {
  await new Promise<void>((res, rej) => {
    socket.onopen = () => res();
    socket.onerror = rej;
  });
  const token = server.writer;
  const board = await command('A', 1, { op: 'join', topic: 'board', token });
  await command('B', 1, { op: 'join', topic: 'world', token, z: 0, x: 0, y: 0 });
  const change = (i: number) =>
    command('A', 2 + i, { op: 'move', card: i + 1, rev: board.state.cards[i].rev, to: 'doing' });
  await change(0);
  const stalled = await take('A', 'seq');
  await server.command('hold');
  // One legal move plus seven competing writes with the same revision.
  // The next ID must be rejected before dispatch, even with credit held.
  const move = { op: 'move', card: 2, rev: board.state.cards[1].rev, to: 'doing' };
  try {
    for (let id = 3; id <= 11; id++) send('A', { ...move, id });
    const busy = await take('A', 'id', 11);
    check(busy.ok === false && busy.error === 'unavailable');
    await play(2, 1);
    check(!inbox.some((m) => m.slot === 'A'));
  } finally {
    await server.command('resume');
  }
  check((await take('A', 'id', 3)).ok === true);
  for (let id = 4; id <= 10; id++) {
    const stale = await take('A', 'id', id);
    check(stale.ok === false && stale.error === 'conflict');
  }
  for (let i = 2; i <= 5; i++) await play(i + 1, i);
  check(!inbox.some((m) => m.slot === 'A'));
  await server.command('restart');
  await take('A', 'ended');
  await play(7, 6);
  send('A', { seen: stalled.seq });
  const fresh = await command('A', 132, { op: 'join', topic: 'board', token });
  check(fresh.state.version === board.state.version + 2);
  await play(8, 7);
  const active = await server.command('status');
  check(active.connections === 1 && active.players === 1 && active.subscribers === 1);
  socket.close();
  for (;;) {
    const end = await server.command('status');
    if (!end.connections && !end.players && !end.subscribers) break;
    await pause();
  }
  console.log(
    'PASS one socket, withheld board credit, eight pending replies, one overload rejection, board restart, seven World moves and cleanup',
  );
} finally {
  clearTimeout(timeout);
  socket.close();
  await server.stop();
}
