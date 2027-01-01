// Deno loopback client for the channel experiment. No Ze'ev or browser runtime.
// deno-lint-ignore no-explicit-any
export type Json = Record<string, any>;
const utf8 = new TextEncoder();

export async function startServer(args: string[] = [], env: Record<string, string> = {}) {
  const child = new Deno.Command('escript', {
    cwd: new URL('../../', import.meta.url),
    args: ['experiments/channels/run', ...args],
    env,
    stdin: 'piped',
    stdout: 'piped',
  }).spawn();
  const input = child.stdin.getWriter();
  const output = child.stdout.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = '';
  async function command(name?: string): Promise<Json> {
    if (name) await input.write(utf8.encode(name + '\n'));
    while (true) {
      const end = buffer.indexOf('\n');
      if (end < 0) {
        const { value, done } = await output.read();
        if (done) throw Error('channel server stopped');
        buffer += value;
        continue;
      }
      const line = buffer.slice(0, end);
      buffer = buffer.slice(end + 1);
      if (line.startsWith('RESULT ')) return JSON.parse(line.slice(7));
      console.error(line);
    }
  }
  async function stop() {
    await input.write(utf8.encode('stop\n'));
    await input.close();
    while (true) {
      const { value, done } = await output.read();
      if (done) break;
      console.error(value);
    }
    if (!(await child.status).success) throw Error('channel server failed');
  }
  try {
    const { port, writer, reader, denied } = await command();
    return { port, writer, reader, denied, url: `ws://127.0.0.1:${port}/v1`, command, stop };
  } catch (error) {
    await input.close().catch(() => {});
    await child.status;
    throw error;
  }
}

export type Server = Awaited<ReturnType<typeof startServer>>;
export const counters = () => ({ sent_frames: 0, sent_bytes: 0, received_frames: 0, received_bytes: 0 });

type Waiter = { resolve: (value: Json) => void; reject: (reason: Error) => void };

export class Client {
  readonly inbox: Json[] = [];
  readonly traffic = counters();
  readonly closed: Promise<CloseEvent>;
  onPush?: (frame: Json) => void;
  private id = 0;
  private replies = new Map<number, Waiter>();
  private incoming?: Waiter;

  constructor(readonly ws: WebSocket, autoSeen: boolean) {
    this.closed = new Promise((resolve) => {
      ws.onclose = (e) => {
        const error = Error(`WebSocket closed (${e.code})`);
        for (const waiter of this.replies.values()) waiter.reject(error);
        this.incoming?.reject(error);
        resolve(e);
      };
    });
    ws.onmessage = ({ data }) => {
      this.traffic.received_frames++;
      this.traffic.received_bytes += utf8.encode(data).length;
      const message = JSON.parse(data);
      const waiter = this.replies.get(message.id) ?? this.incoming;
      if (message.seq !== undefined && this.onPush) this.onPush(message);
      else if (waiter) waiter.resolve(message);
      else this.inbox.push(message);
      if (autoSeen && message.seq !== undefined && ws.readyState === WebSocket.OPEN) {
        this.send({ seen: message.seq });
      }
    };
  }

  send(message: Json | string | Uint8Array<ArrayBuffer>) {
    const data = typeof message === 'string' || message instanceof Uint8Array
      ? message
      : JSON.stringify(message);
    this.ws.send(data);
    this.traffic.sent_frames++;
    this.traffic.sent_bytes += typeof data === 'string' ? utf8.encode(data).length : data.byteLength;
  }

  private wait(id: number | undefined, timeoutMs: number) {
    if (this.ws.readyState === WebSocket.CLOSED) throw Error('WebSocket already closed');
    const { promise, resolve, reject } = Promise.withResolvers<Json>();
    const timer = setTimeout(() => waiter.reject(Error(`timeout waiting for ${id ?? 'message'}`)), timeoutMs);
    const clear = () => {
      clearTimeout(timer);
      if (id === undefined) this.incoming = undefined;
      else this.replies.delete(id);
    };
    const waiter = {
      resolve: (value: Json) => {
        clear();
        resolve(value);
      },
      reject: (reason: Error) => {
        clear();
        reject(reason);
      },
    };
    if (id === undefined) this.incoming = waiter;
    else this.replies.set(id, waiter);
    return promise;
  }

  request(message: Json, timeoutMs = 5000) {
    const id = ++this.id;
    this.send({ ...message, id });
    return this.wait(id, timeoutMs);
  }

  async next(timeoutMs = 5000): Promise<Json> {
    if (this.incoming) throw Error('only one next() at a time');
    return this.inbox.shift() ?? await this.wait(undefined, timeoutMs);
  }

  close() {
    this.ws.close();
  }
}

export async function closed(peer: Client) {
  const { promise, reject } = Promise.withResolvers<never>();
  const timer = setTimeout(() => reject(Error('socket stayed open')), 5000);
  try {
    return (await Promise.race([peer.closed, promise])).code;
  } finally {
    clearTimeout(timer);
  }
}

export function connect(server: Pick<Server, 'url'>, { autoSeen = true } = {}): Promise<Client> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(server.url);
    const client = new Client(ws, autoSeen);
    ws.onerror = () => reject(Error('WebSocket connection failed'));
    ws.onopen = () => resolve(client);
  });
}
