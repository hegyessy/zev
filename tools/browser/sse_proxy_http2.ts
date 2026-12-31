// Opt-in investigation client: one HTTP/2 session can hold many SSE probes.
import { type ClientHttp2Session, type ClientHttp2Stream, connect, constants } from 'node:http2';
import type { IncomingHttpHeaders, OutgoingHttpHeaders } from 'node:http2';
import { assert } from '@std/assert';
import { until } from './harness.ts';

export async function bounded<T>(promise: Promise<T>, ms: number, label: string): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_, reject) => timer = setTimeout(() => reject(new Error(label)), ms)),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

export class Probe {
  readonly arrivals = new Map<number, number>();
  readonly opened = performance.now();
  readonly ready: Promise<void>;
  status = 0;
  headers: IncomingHttpHeaders = {};
  pings: number[] = [];
  retry?: number;
  ended = false;
  failure?: string;
  private buffer = '';
  constructor(readonly stream: ClientHttp2Stream, pauseAfterFirst = false) {
    let resolve!: () => void, reject!: (error: Error) => void;
    this.ready = new Promise<void>((yes, no) => {
      resolve = yes;
      reject = no;
    });
    // Some scenarios intentionally receive 503 or cancel before the first frame.
    this.ready.catch(() => {});
    const notify = () => {
      if (this.status === 200 && this.arrivals.size > 0) resolve();
    };
    stream.on('response', (headers) => {
      this.headers = headers;
      this.status = Number(headers[':status']);
      if (this.status !== 200) reject(new Error(`SSE status ${this.status}`));
      else notify();
    });
    const decoder = new TextDecoder();
    stream.on('data', (chunk: Uint8Array) => {
      try {
        this.buffer += decoder.decode(chunk, { stream: true });
        assert(this.buffer.length < 2 * 1024 * 1024, 'unbounded SSE probe buffer');
        for (let boundary; (boundary = this.buffer.indexOf('\n\n')) !== -1;) {
          const block = this.buffer.slice(0, boundary);
          this.buffer = this.buffer.slice(boundary + 2);
          const now = performance.now();
          if (block.startsWith(':')) this.pings.push(now);
          const retry = /^retry: (\d+)$/m.exec(block);
          if (retry) this.retry = Number(retry[1]);
          const data = block.split('\n').filter((line) => line.startsWith('data: '))
            .map((line) => line.slice(6)).join('\n');
          if (data) {
            const event = JSON.parse(data);
            assert(Number.isSafeInteger(event.version), 'invalid synthetic state version');
            this.arrivals.set(event.version, now);
            notify();
            if (pauseAfterFirst) stream.pause();
          }
        }
      } catch (error) {
        this.failure = String(error);
        reject(error instanceof Error ? error : new Error(String(error)));
        this.close();
      }
    });
    stream.on('error', (error: Error) => {
      this.failure = error.message;
      reject(error);
    });
    stream.on('close', () => {
      this.ended = true;
      if (this.arrivals.size === 0) reject(new Error('SSE closed before its first frame'));
    });
  }
  async version(value: number, timeout = 15000): Promise<number> {
    await until(
      () => {
        assert(!this.failure, this.failure);
        return this.arrivals.has(value);
      },
      `SSE did not reach version ${value}`,
      timeout,
    );
    return this.arrivals.get(value)!;
  }
  close() {
    if (!this.stream.closed && !this.stream.destroyed) this.stream.close(constants.NGHTTP2_CANCEL);
  }
}

export class H2 {
  readonly probes: Probe[] = [];
  readonly errors: string[] = [];
  private constructor(readonly session: ClientHttp2Session) {
    session.on('error', (error: Error) => this.errors.push(error.message));
  }
  static async open(base: string, initialWindowSize = 65535): Promise<H2> {
    // This exception is confined to a generated loopback test certificate.
    const session = connect(base, { rejectUnauthorized: false, settings: { initialWindowSize } });
    const client = new H2(session);
    try {
      await bounded(
        new Promise<void>((resolve, reject) => {
          session.once('connect', resolve);
          session.once('error', reject);
        }),
        10000,
        'HTTP/2 connection did not open',
      );
      assert(session.alpnProtocol === 'h2', 'frontend did not negotiate HTTP/2');
      return client;
    } catch (error) {
      session.destroy();
      throw error;
    }
  }
  stream(
    path: string,
    pauseAfterFirst = false,
    method: 'GET' | 'POST' = 'GET',
    extra: OutgoingHttpHeaders = {},
  ): Probe {
    const stream = this.session.request({
      ':path': path,
      ':method': method,
      'accept-encoding': 'gzip',
      ...(method === 'POST' ? { 'content-type': 'application/json' } : {}),
      ...extra,
    }, { endStream: false });
    const probe = new Probe(stream, pauseAfterFirst);
    this.probes.push(probe);
    stream.end(method === 'POST' ? '{}' : undefined);
    return probe;
  }
  async request(path: string, body?: unknown, extra: OutgoingHttpHeaders = {}) {
    const started = performance.now();
    const stream = this.session.request({
      ':path': path,
      ':method': body === undefined ? 'GET' : 'POST',
      'accept-encoding': 'identity',
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
      ...extra,
    }, { endStream: false });
    try {
      const result = await bounded(
        new Promise<{ status: number; headers: IncomingHttpHeaders; body: string }>(
          (resolve, reject) => {
            let headers: IncomingHttpHeaders = {}, text = '';
            const decoder = new TextDecoder();
            stream.on('response', (value) => headers = value);
            stream.on('data', (chunk: Uint8Array) => {
              text += decoder.decode(chunk, { stream: true });
              if (text.length > 2 * 1024 * 1024) reject(new Error('oversized investigation response'));
            });
            stream.on('end', () => resolve({ status: Number(headers[':status']), headers, body: text }));
            stream.on('error', reject);
            stream.end(body === undefined ? undefined : JSON.stringify(body));
          },
        ),
        15000,
        `HTTP/2 request timed out: ${path}`,
      );
      return { ...result, elapsed_ms: performance.now() - started };
    } finally {
      if (!stream.closed) stream.close();
    }
  }
  close() {
    for (const probe of this.probes) probe.close();
    this.session.destroy();
  }
}
