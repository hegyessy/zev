// One independent Zev session per page. This test probe reads the single-line
// JSON frames produced by Zev. It does not emulate a DOM or auto-reconnect.
import { assert, assertEquals } from '@std/assert';

const now = () => performance.now();
const encoder = new TextEncoder();
type Setup = (page: { url: string; cookie: string; csrf: string }) => Promise<Response>;

// A fresh document per page, retained across explicit reconnects. Setup can
// submit an application form and return the response that rotates the cookie.
export async function livePage(url: string, setup?: Setup) {
  const { origin } = new URL(url);
  const document = crypto.randomUUID();
  let cookie = '', csrf = '';
  async function load() {
    const page = await fetch(url, {
      headers: { cookie },
      redirect: 'error',
      signal: AbortSignal.timeout(15000),
    });
    const text = await page.text();
    assertEquals(page.status, 200);
    cookie = page.headers.get('set-cookie')?.split(';')[0] || cookie;
    csrf = text.match(/data-zev-csrf="([^"]+)"/)?.[1] ?? '';
    assert(csrf, 'missing Live CSRF token');
  }
  await load();
  if (setup) {
    const res = await setup({ url, cookie, csrf });
    await res.body?.cancel();
    cookie = res.headers.get('set-cookie')?.split(';')[0] || cookie;
    await load();
  }
  const headers = { cookie, origin, 'x-csrf-token': csrf };
  const post = (body: object, accept = 'application/json', signal = AbortSignal.timeout(15000)) =>
    fetch(url, {
      method: 'POST',
      redirect: 'error',
      headers: {
        ...headers,
        'content-type': 'application/json',
        'x-zev-live': 'components',
        'x-zev-rows': '1',
        accept,
      },
      body: JSON.stringify(body),
      signal,
    });
  async function stream(region: string) {
    // A fetch deadline also aborts the body. Disarm it after the handshake
    // so a healthy stream can outlive the connection timeout.
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    const res = await post(
      { op: 'connect', document, regions: [region] },
      'text/event-stream',
      controller.signal,
    )
      .finally(() => clearTimeout(timer));
    if (res.status !== 200 || !res.body) {
      await res.body?.cancel();
      throw Error('connect ' + res.status);
    }
    return res.body.pipeThrough(new TextDecoderStream()).getReader();
  }
  return { headers, post, stream };
}

type View = {
  parts?: (string | [number, number])[];
  units?: number;
  html?: string;
  insert?: string;
  prefix?: number;
  suffix?: number;
  base?: number;
};

// Splice lengths are Unicode code points, and base is the previous frame.
export function renderRegion(html: string, view: View, version: number) {
  if (typeof view.html === 'string') return view.html;
  if (view.parts !== undefined) {
    assertEquals(view.base, version);
    const ranges: [number, number][] = [];
    const chunks = view.parts.map((part) => {
      if (typeof part === 'string') return part;
      const [start, len] = part;
      assert(
        part.length === 2 && Number.isSafeInteger(start) && start >= 0 &&
          Number.isSafeInteger(len) && len > 0 && start + len <= html.length,
      );
      assert(!/[\uDC00-\uDFFF]/.test(html[start]) && !/[\uDC00-\uDFFF]/.test(html[start + len]));
      ranges.push(part);
      return html.slice(start, start + len);
    });
    let end = 0;
    assert(ranges.length);
    for (const [start, len] of ranges.sort((a, b) => a[0] - b[0])) {
      assert(start >= end);
      end = start + len;
    }
    const result = chunks.join('');
    assertEquals(result.length, view.units);
    return result;
  }
  if (view.insert === undefined) return html; // acknowledgement only
  const { prefix, suffix, insert } = view;
  assertEquals(view.base, version);
  // Match the shipped decoder's UTF-16 indexing and allocation cost.
  const pairs = /[\uD800-\uDBFF][\uDC00-\uDFFF]/g;
  let points = html.length;
  while (pairs.test(html)) points--;
  assert(
    typeof insert === 'string' && prefix !== undefined && suffix !== undefined &&
      Number.isSafeInteger(prefix) && prefix >= 0 && Number.isSafeInteger(suffix) && suffix >= 0 &&
      prefix + suffix <= points,
    'invalid Live splice',
  );
  let left = prefix, right = points - suffix;
  if (points !== html.length) {
    while (pairs.test(html) && pairs.lastIndex - 2 < right) {
      if (pairs.lastIndex - 2 < left) left++;
      right++;
    }
  }
  return html.slice(0, left) + insert + html.slice(right);
}

// Observe one region with a 15 second deadline per wait.
// A remount fails the observation, so it can't silently satisfy an old ack.
export async function connect(
  url: string,
  { region = 'main', setup }: { region?: string; setup?: Setup } = {},
) {
  const path = new URL(url).pathname;
  const { post, stream } = await livePage(url, setup);
  const reader = await stream(region);
  let client_ms = 0, parse_ms = 0, keyed = 0, full = 0;
  let mounted = false,
    html = '',
    version = -1,
    instance = 0,
    ack = 0,
    seq = 0,
    connection = '',
    frames = 0,
    bytes = 0;
  let changed = Promise.withResolvers<void>(), failed: unknown, closing = false;
  async function pump() {
    let buffer = '';
    while (!closing) {
      const next = await reader.read();
      if (next.done) {
        if (!closing) throw Error('unexpected end of stream');
        return;
      }
      buffer += next.value;
      let index;
      while ((index = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, index);
        buffer = buffer.slice(index + 1);
        if (!line.startsWith('data:')) continue;
        const parsed = now();
        const frame = JSON.parse(line.slice(5));
        parse_ms += now() - parsed;
        assert(Number.isSafeInteger(frame.version) && frame.version >= 0);
        assert(
          typeof frame.connection === 'string' && frame.connection &&
            (!connection || connection === frame.connection),
        );
        if (frame.version <= version) continue;
        const view = frame.regions[region];
        assert(view && !view.failed && !view.ended, path + ' failed');
        assert(
          Number.isSafeInteger(view.instance) && view.instance > 0 &&
            (!instance || instance === view.instance),
          'unexpected Live instance',
        );
        assert(
          Number.isSafeInteger(view.ack) && view.ack >= ack && view.ack <= seq,
          'invalid acknowledgement',
        );
        if (!view.pending) {
          assert(mounted || typeof view.html === 'string', 'missing initial HTML');
          const start = now();
          html = renderRegion(html, view, version);
          client_ms += now() - start;
          if (view.parts) keyed++;
          if (typeof view.html === 'string') full++;
          mounted = true;
        }
        frames++;
        bytes += encoder.encode(line).length;
        version = frame.version;
        connection = frame.connection;
        ({ instance, ack } = view);
        changed.resolve();
        changed = Promise.withResolvers<void>();
      }
    }
  }
  const reading = pump().catch((error) => {
    failed = error;
    changed.resolve();
  });
  async function until(predicate: (html: string) => boolean) {
    const deadline = now() + 15000;
    while (true) {
      if (failed) throw failed;
      if (mounted && predicate(html)) return now();
      if (now() > deadline) throw Error('stalled ' + path + ' ack=' + ack + ' ' + html.slice(0, 180));
      const timer = Promise.withResolvers<void>();
      const id = setTimeout(timer.resolve, deadline - now() + 1);
      try {
        await Promise.race([changed.promise, timer.promise]);
      } finally {
        clearTimeout(id);
      }
    }
  }
  async function send(event: string, fields: Record<string, string>) {
    assertEquals(ack, seq, 'await the preceding event on this connection');
    const id = ++seq;
    const reply = await post({ op: 'event', connection, instance, region, seq: id, event, fields });
    await reply.body?.cancel();
    assertEquals(reply.status, 204);
    return await until(() => ack === id);
  }
  async function close() {
    closing = true;
    await reader.cancel().catch((error) => {
      failed ??= error;
    });
    await reading;
  }
  try {
    await until(() => true);
  } catch (error) {
    await close();
    throw error;
  }
  return {
    path,
    send,
    until,
    html: () => html,
    counters: () => ({ frames, bytes, keyed, full, client_ms, parse_ms }),
    reset: () => {
      frames =
        bytes =
        keyed =
        full =
        client_ms =
        parse_ms =
          0;
    },
    async close() {
      await close();
      if (failed) throw failed;
    },
  };
}

export type Session = Awaited<ReturnType<typeof connect>>;
// Open in bounded groups, start the workload only after all mounts, and
// drain successful opens even when a sibling in the same group fails.
export async function cohort<T extends { close(): Promise<void> }>(
  n: number,
  open: (i: number) => Promise<T>,
  run: (clients: T[]) => Promise<void>,
) {
  const clients: T[] = [];
  let results: PromiseSettledResult<void>[];
  try {
    for (let i = 0; i < n; i += 16) {
      const batch = await Promise.allSettled(
        Array.from({ length: Math.min(n - i, 16) }, (_, j) => open(i + j)),
      );
      for (const r of batch) if (r.status === 'fulfilled') clients.push(r.value);
      for (const r of batch) if (r.status === 'rejected') throw r.reason;
    }
    await run(clients);
  } finally {
    results = await Promise.allSettled(clients.map(async (c) => await c.close()));
  }
  for (const r of results) if (r.status === 'rejected') throw r.reason;
}
