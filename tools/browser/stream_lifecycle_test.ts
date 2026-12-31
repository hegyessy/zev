// Deterministic checks for callbacks arriving after a page leaves/restores the
// back/forward cache; real browser scenarios run through scripts/test_sse.
// node:vm keeps the shipped scripts away from Deno's own EventSource and fetch.
import vm from 'node:vm';
import { assert, assertEquals } from '@std/assert';

type Listener = (event?: unknown) => unknown;
type Timer = { callback: () => unknown; delay: number };

function page(file: string, document: object, extra: object = {}) {
  const events = new Map<string, Listener>();
  const timers = new Map<number, Timer>();
  const connections: EventSource[] = [];
  let timerId = 0;
  let reloads = 0;
  class EventSource {
    static OPEN = 1;
    static CLOSED = 2;
    url: string;
    readyState = EventSource.OPEN;
    events = new Map<string, (event: { data: string }) => void>();
    onerror?: () => void;
    constructor(url: string | URL) {
      this.url = String(url);
      connections.push(this);
    }
    addEventListener(name: string, callback: (event: { data: string }) => void) {
      this.events.set(name, callback);
    }
    close() {
      this.readyState = EventSource.CLOSED;
    }
    emit(name: string, data: string) {
      this.events.get(name)!({ data });
    }
  }
  const context = {
    document,
    EventSource,
    URL,
    AbortController,
    navigator: { onLine: true },
    location: {
      origin: 'http://localhost:4001',
      pathname: '/live/1',
      search: '',
      reload() {
        reloads++;
      },
    },
    window: {
      addEventListener(name: string, callback: Listener) {
        events.set(name, callback);
      },
    },
    setTimeout(callback: () => unknown, delay: number) {
      const id = ++timerId;
      timers.set(id, { callback, delay });
      return id;
    },
    clearTimeout(id: number) {
      timers.delete(id);
    },
    ...extra,
  };
  vm.runInNewContext(Deno.readTextFileSync(new URL(`../../${file}`, import.meta.url)), context);
  return {
    context,
    connections,
    get reloads() {
      return reloads;
    },
    fire(name: string, event = {}) {
      events.get(name)!(event);
    },
    tick(delay: number) {
      const entry = [...timers].find(([, timer]) => timer.delay === delay);
      assert(entry, `expected a ${delay}ms timer`);
      timers.delete(entry[0]);
      return entry[1].callback();
    },
  };
}

function reloadDocument(transport: string) {
  return {
    currentScript: {
      dataset: { transport, auto: 'true', version: 'v1', versionUrl: '/version', eventsUrl: '/events' },
    },
    addEventListener() {},
  };
}

Deno.test('restored polling pages discard replies from aborted requests', async () => {
  const requests: { resolve: (response: unknown) => void; signal: AbortSignal }[] = [];
  const p = page('apps/zev_dev/priv/reload.js', reloadDocument('polling'), {
    fetch(_url: string, options: { signal: AbortSignal }) {
      return new Promise((resolve) => requests.push({ resolve, signal: options.signal }));
    },
  });
  const oldPoll = p.tick(1000);
  p.fire('pagehide');
  assert(requests[0].signal.aborted);
  p.fire('pageshow', { persisted: true });
  const newPoll = p.tick(1000);
  const response = (version: string) => ({
    ok: true,
    status: 200,
    headers: {
      get() {
        return 'application/json';
      },
    },
    json: () => Promise.resolve({ version }),
  });
  requests[0].resolve(response('obsolete'));
  await oldPoll;
  assertEquals(p.reloads, 0);
  requests[1].resolve(response('v1'));
  await newPoll;
  const changedPoll = p.tick(1000);
  requests[2].resolve(response('v2'));
  await changedPoll;
  assertEquals(p.reloads, 1);
});

Deno.test('restored reload streams ignore events from their previous connection', () => {
  const p = page('apps/zev_dev/priv/reload.js', reloadDocument('sse'));
  const old = p.connections[0];
  p.fire('pagehide');
  p.fire('pageshow', { persisted: true });
  old.emit('reload', 'obsolete');
  assertEquals(p.reloads, 0);
  p.connections[1].emit('reload', 'v2');
  assertEquals(p.reloads, 1);
  assertEquals(p.connections[1].readyState, 2);
});
