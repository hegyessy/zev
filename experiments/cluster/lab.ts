import { assert, assertEquals } from '@std/assert';
import { type Client, connect, type Json } from '../channels/client.ts';
import { connect as live } from '../../tools/browser/live.ts';
import { Room } from './room.ts';

export const now = () => performance.now();
export const delay = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
export const round = (x: number) => Math.round(100 * x) / 100;
export const log = (row: Json) => console.log(JSON.stringify(row));

export async function until(check: () => boolean | Promise<boolean>, label: string, timeout = 8000) {
  const start = now();
  while (!await check()) {
    if (now() - start > timeout) throw Error('timeout: ' + label);
    await delay(3);
  }
  return round(now() - start);
}

function freePort() {
  using socket = Deno.listen({ hostname: '127.0.0.1', port: 0 });
  return socket.addr.port;
}

type Mode = 'local-desk' | 'local' | 'local-presence' | 'board' | 'presence' | 'both';
async function boot(opts: Json) {
  const child = new Deno.Command('escript', {
    cwd: new URL('../../', import.meta.url),
    args: ['experiments/cluster/run'],
    stdin: 'piped',
    stdout: 'piped',
    env: { ERL_CRASH_DUMP: '/dev/null' },
  }).spawn();
  const out = child.stdout.pipeThrough(new TextDecoderStream()).getReader();
  const input = child.stdin.getWriter();
  const line = (s: string) => input.write(new TextEncoder().encode(s + '\n'));
  let buf = '', closed = false;
  async function command(request: string | Json): Promise<Json> {
    await line(JSON.stringify(request));
    for (;;) {
      const i = buf.indexOf('\n');
      if (i < 0) {
        const chunk = await out.read();
        if (chunk.done) throw Error('unexpected VM shutdown');
        buf += chunk.value;
        continue;
      }
      const l = buf.slice(0, i);
      buf = buf.slice(i + 1);
      if (l.startsWith('RESULT ')) return JSON.parse(l.slice(7));
      console.error(l);
    }
  }
  async function stop(kill = false) {
    if (closed) return;
    closed = true;
    if (kill) child.kill('SIGKILL');
    else await line('stop').catch(() => {});
    await input.close().catch(() => {});
    while (!(await out.read()).done) { /* drain shutdown logs */ }
    const result = await child.status;
    if (kill) assertEquals(result.signal, 'SIGKILL');
    else assert(result.success);
  }
  try {
    const result = await command(opts);
    const url = 'ws://127.0.0.1:' + result.port + '/v1';
    const page = 'http://127.0.0.1:' + opts.live + '/board';
    const setup = async ({ url, cookie, csrf }: { url: string; cookie: string; csrf: string }) => {
      const r = await fetch(url + '/unlock', {
        method: 'POST',
        redirect: 'manual',
        headers: { cookie, origin: new URL(url).origin },
        body: new URLSearchParams({ key: opts.key, csrf }),
      });
      assertEquals(r.status, 303);
      return r;
    };
    return {
      command,
      stop,
      url,
      page,
      setup,
      live: () => live(page, { setup }),
      status: () => command('status'),
      token: (id: number) => result.tokens[id - 1] as string,
    };
  } catch (e) {
    await stop().catch(() => {});
    throw e;
  }
}

export type Host = Awaited<ReturnType<typeof boot>>;
export async function lab(
  mode: Mode,
  test: (a: Host, b: Host, restart: (writer: boolean) => Promise<Host>) => Promise<void>,
  strategy = 'both',
  cards = 6,
) {
  const directory = await Deno.makeTempDir({ prefix: 'zev-cluster-' });
  const port = freePort(), key = crypto.randomUUID(), linkKey = crypto.randomUUID();
  const hosts: Host[] = [];
  let epoch = 0;
  async function start(writer: boolean) {
    const host = await boot({
      writer,
      strategy,
      cards,
      epoch: ++epoch,
      mode,
      key,
      linkKey,
      port,
      file: directory + '/board.sqlite',
      ttl: 500,
      live: mode === 'local-desk' || mode.endsWith('presence') ? 0 : freePort(),
    });
    hosts.push(host);
    return host;
  }
  try {
    const a = await start(true);
    const b = mode.startsWith('local') ? a : await start(false);
    if (a !== b) await until(async () => (await b.status()).link.connected, 'peer connection');
    await test(a, b, start);
  } finally {
    try {
      for (const host of hosts.reverse()) await host.stop();
    } finally {
      await Deno.remove(directory, { recursive: true });
    }
  }
}

export type Tab = {
  client: Client;
  state: Json;
  id: number;
  host: Host;
  topic: string;
  pushes: {
    patches: number;
    empty: number;
    full: number;
    membership: number;
    cursor: number;
    unchanged: number;
  };
  changed?: () => void;
  hold?: boolean;
  credit?: number;
};
// The fixture moves existing cards with contiguous IDs. A new join or
// a missed transition replaces the entire board.
export function applyBoard(current: Json, frame: Json): Json {
  if (frame.version < current.version) throw Error('board version went backwards');
  if (frame.cards) return frame;
  if (frame.base !== current.version || !Array.isArray(frame.changed)) throw Error('board gap');
  const cards = current.cards.slice();
  const seen = new Set<number>();
  for (const card of frame.changed) {
    if (seen.has(card.id) || cards[card.id - 1]?.id !== card.id) throw Error('invalid card');
    seen.add(card.id);
    cards[card.id - 1] = card;
  }
  return { version: frame.version, cards };
}

export async function join(
  host: Host,
  id: number,
  topic: string,
  auto: boolean | 'paced' = true,
  patch?: string,
): Promise<Tab> {
  const client = await connect(host, { autoSeen: auto === true });
  try {
    const tab: Tab = {
      client,
      id,
      host,
      topic,
      state: {} as Json,
      pushes: { patches: 0, empty: 0, full: 0, membership: 0, cursor: 0, unchanged: 0 },
    };
    const room = topic === 'red' || topic === 'blue' ? new Room() : undefined;
    const push = (frame: Json) => {
      assertEquals(frame.topic, topic);
      try {
        if (room) {
          const { full, add, del, move } = frame.state;
          if (full) tab.pushes.full++;
          else if (add || del) tab.pushes.membership++;
          else if (move) tab.pushes.cursor++;
          else tab.pushes.unchanged++;
        } else {
          if (frame.state.changed) {
            tab.pushes.patches++;
            if (!frame.state.changed.length) tab.pushes.empty++;
          }
          if (frame.state.version === tab.state.version) tab.pushes.unchanged++;
          else tab.pushes.full++;
        }
        tab.state = room ? room.apply(frame.state) : applyBoard(tab.state, frame.state);
      } catch (error) {
        client.close();
        throw error;
      }
      if (auto === 'paced') {
        if (tab.hold) tab.credit = frame.seq;
        else client.send({ seen: frame.seq });
      }
      tab.changed?.();
    };
    const reply = await client.request({ op: 'join', topic, token: host.token(id), patch });
    assert(reply.ok, 'join ' + topic + ': ' + reply.error);
    // Always establish the join version before consuming queued deltas.
    tab.state = room ? room.apply(reply.state) : reply.state;
    if (auto) {
      client.onPush = push;
      for (const frame of client.inbox.splice(0)) push(frame);
    }
    return tab;
  } catch (e) {
    client.close();
    throw e;
  }
}
export async function close(tabs: Tab[]) {
  for (const t of tabs) t.client.close();
  await Promise.all(tabs.map((t) => t.client.closed));
}
export async function drained(host: Host, base: number) {
  await until(async () => {
    const s = await host.status();
    return s.sockets === 0 && s.subscribers === base && !s.presence.local_tabs && !s.presence.remote_tabs;
  }, 'cleanup');
}
export async function batch<T>(count: number, create: (i: number) => Promise<T>) {
  const rows: T[] = [];
  for (let i = 0; i < count; i += 32) {
    rows.push(
      ...await Promise.all(
        Array.from({ length: Math.min(count - i, 32) }, (_, k) => create(i + k)),
      ),
    );
  }
  return rows;
}
export function move(card: Json) {
  return { op: 'move', card: card.id, rev: card.rev, to: card.lane === 'doing' ? 'todo' : 'doing' };
}
