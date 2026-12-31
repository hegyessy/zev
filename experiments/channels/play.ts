// Standalone terminal consumer. The server can run in a different process
// and never needs to know whether this client uses Erlang or a browser.
import { connect, type Json } from './client.ts';

const [port, topic] = Deno.args;
if (!/^\d+$/.test(port) || !['board', 'world'].includes(topic)) {
  throw Error('usage: play.ts PORT board|world');
}

async function* lines() {
  let buffer = '';
  for await (const text of Deno.stdin.readable.pipeThrough(new TextDecoderStream())) {
    buffer += text;
    let split;
    while ((split = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, split).trim();
      buffer = buffer.slice(split + 1);
      yield line;
    }
  }
}
const input = lines();
console.log('Paste the disposable test token from the server and press Return.');
const token = (await input.next()).value;
if (!token) throw Error('missing test token');
const host = '127.0.0.1:' + port;
let view: Json;
function show(v: Json) {
  view = v;
  if (topic === 'board') {
    console.log('Board revision ' + v.version);
    for (const c of v.cards) console.log(c.id, c.lane.padEnd(7), c.title);
  } else {
    console.log('Boat', v.player, '· zone', v.z, '· fleet', v.count);
    const map = Array.from({ length: 8 }, () => Array<string>(8).fill('·'));
    for (const [x, y, n] of v.cells) map[y][x] = n > 9 ? '+' : String(n);
    map[v.y][v.x] = '@';
    console.log(map.map((row) => row.join(' ')).join('\n'));
  }
}
async function join() {
  if (topic === 'board') {
    const response = await fetch('http://' + host + '/board', {
      headers: { authorization: 'Bearer ' + token },
    });
    if (!response.ok) throw Error('board preview denied');
    show(await response.json());
  }
  const peer = await connect({ url: 'ws://' + host + '/v1' });
  try {
    const coords = topic === 'world' ? { z: 0, x: 3, y: 3 } : {};
    const result = await peer.request({ op: 'join', topic, token, ...coords });
    if (!result.ok) throw Error(result.error);
    show(result.state);
    peer.onPush = (message) => show(message.state);
    return peer;
  } catch (error) {
    peer.close();
    throw error;
  }
}
let peer = await join();
console.log(
  topic === 'world'
    ? 'Type north, south, east or west. @ marks your boat.'
    : 'Type a card number and destination, e.g. 1 doing',
);
console.log('Type rejoin to refresh or quit to leave.');
try {
  for await (const line of input) {
    if (line === 'quit') break;
    if (line === 'rejoin') {
      peer.close();
      await peer.closed;
      peer = await join();
      continue;
    }
    const [which, to] = line.split(/\s+/);
    const card = topic === 'board' && view!.cards.find((c: Json) => c.id === Number(which));
    if (topic === 'board' && !card) {
      console.log('Unknown card');
      continue;
    }
    const command = card ? { op: 'move', card: card.id, rev: card.rev, to } : { op: 'step', dir: which };
    try {
      const result = await peer.request(command);
      console.log(result.ok ? 'Accepted' : result.error);
    } catch {
      peer.close();
      console.log('Outcome uncertain. Type rejoin and inspect state before another command.');
    }
  }
} finally {
  if (peer.ws.readyState === WebSocket.OPEN) await peer.request({ op: 'leave' }).catch(() => {});
  peer.close();
}
