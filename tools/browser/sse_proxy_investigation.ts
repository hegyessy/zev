// Explicit local investigation, never a default test or a hosted load generator.
import { assert, assertEquals } from '@std/assert';
import { dirname, resolve } from 'node:path';
import { sleep, until } from './harness.ts';
import { root } from './fixtures/erlang.ts';
import { startBackend, startProxy } from './fixtures/sse_proxy.ts';
import { runBrowserChecks } from './sse_proxy_browser.ts';
import { bounded, H2, type Probe } from './sse_proxy_http2.ts';

function distribution(values: number[]) {
  assert(values.length > 0);
  const sorted = [...values].sort((a, b) => a - b);
  const at = (fraction: number) => sorted[Math.max(0, Math.ceil(sorted.length * fraction) - 1)];
  return { n: sorted.length, min: sorted[0], p50: at(0.5), p99: at(0.99), max: sorted.at(-1)! };
}

async function command(program: string, args: string[]) {
  const result = await new Deno.Command(program, { args, cwd: root, stdout: 'piped', stderr: 'piped' })
    .output();
  assert(result.success, `${program}: ${new TextDecoder().decode(result.stderr)}`);
  return new TextDecoder().decode(result.stdout).trim();
}

async function investigate(caddy: string, output: string, quick: boolean) {
  const work = await Deno.makeTempDir({ prefix: 'zev-sse-proxy-' });
  const report: Record<string, unknown> = {
    started_at: new Date().toISOString(),
    mode: quick ? 'smoke (not capacity evidence)' : 'full',
    method: 'local closed-loop HTTP/2 probes; timings use one client monotonic clock; no CI timing gates',
    admission_batch: 64,
    trial_cooldown_ms: quick ? 0 : 2000,
  };
  let backend: Awaited<ReturnType<typeof startBackend>> | undefined;
  let proxy: Awaited<ReturnType<typeof startProxy>> | undefined;
  let control: H2 | undefined;
  const active = new Set<H2>();
  let version = 0;
  const metrics = async () => {
    const response = await fetch(`${backend!.base}/metrics`, { signal: AbortSignal.timeout(10000) });
    assertEquals(response.status, 200);
    return await response.json();
  };
  const clean = async () => {
    await until(
      async () => {
        const sample = await metrics();
        return sample.subscribers === 0 && sample.watchdogs === 0;
      },
      'SSE subscribers/watchdogs did not return to zero',
      15000,
    );
    return await metrics();
  };
  const mutate = async (topics: number, target = ++version) => {
    version = target;
    const response = await control!.request('/mutate', { version, topics });
    assertEquals(response.status, 200);
    return response;
  };
  const cohort = async (count: number, query: string, window = 65535, paused = false) => {
    const clients: H2[] = [], probes: Probe[] = [];
    try {
      for (let start = 0; start < count; start += 64) {
        const client = await H2.open(proxy!.base, window);
        active.add(client);
        clients.push(client);
        for (let index = start; index < Math.min(count, start + 64); index++) {
          probes.push(client.stream(`/events/${index}?${query}`, paused));
        }
        // Capacity is measured after admission. Bound each connection-opening
        // burst independently of the listener's OS accept backlog.
        await bounded(
          Promise.all(probes.slice(start).map((probe) => probe.ready)),
          30000,
          'cohort batch first frames',
        );
      }
      await bounded(Promise.all(probes.map((probe) => probe.ready)), 30000, 'cohort first frames');
      return {
        probes,
        close: () => {
          for (const client of clients) {
            client.close();
            active.delete(client);
          }
        },
      };
    } catch (error) {
      for (const client of clients) {
        client.close();
        active.delete(client);
      }
      throw error;
    }
  };
  const advance = async (probes: Probe[], topics: number) => {
    const started = performance.now();
    const mutation = await mutate(topics);
    const arrivals = await Promise.all(probes.map((probe) => probe.version(version, 30000)));
    return { updates_ms: arrivals.map((time) => time - started), mutation_ms: mutation.elapsed_ms };
  };
  try {
    Object.assign(report, {
      source_head: await command('git', ['rev-parse', 'HEAD']),
      source_status: await command('git', ['status', '--short']),
      os: await command('uname', ['-a']),
      deno: Deno.version,
      hardware: Deno.build.os === 'darwin'
        ? await command('sysctl', ['-n', 'machdep.cpu.brand_string', 'hw.memsize'])
        : 'see uname',
      fd_soft_limit: await command('sh', ['-c', 'ulimit -n']),
      caddy_sha256: Array.from(
        new Uint8Array(await crypto.subtle.digest('SHA-256', await Deno.readFile(caddy))),
      )
        .map((value) => value.toString(16).padStart(2, '0')).join(''),
      caveats: [
        'Synthetic raw SSE excludes auth, database and DOM cost. Live components have separate checks.',
        'macOS loopback evidence is not Linux or hosted capacity; no hosted endpoint is contacted.',
        'Closed-loop writes wait for receivers and understate overload; rapid writes are separately reported.',
        'Resource samples are points, not peaks. Allocator retention and Caddy upstream keep-alives affect cleanup.',
        'Default 300000ms stream rotation is source-reviewed; only a shortened rotation is measured here.',
      ],
    });
    backend = await startBackend(work);
    console.error('SSE proxy: starting pinned Caddy');
    proxy = await startProxy(backend.port, work, caddy);
    report.caddy_version = proxy.version;
    report.caddy_config = await Deno.readTextFile(proxy.config);
    control = await H2.open(proxy.base);
    report.baseline = await clean();

    console.error('SSE proxy: headers, quiet GET/POST streams and cancellation');
    const get = control.stream('/events/0'), post = control.stream('/events/0', false, 'POST');
    await bounded(Promise.all([get.ready, post.ready]), 15000, 'quiet streams first frames');
    for (const stream of [get, post]) {
      assertEquals(stream.headers['cache-control'], 'no-store');
      assertEquals(stream.headers['content-encoding'], undefined);
      assertEquals(stream.headers.age, undefined);
      assertEquals(stream.retry, 1000);
    }
    const compressed = await control.request('/ping?large=1', undefined, { 'accept-encoding': 'gzip' });
    assertEquals(compressed.headers['content-encoding'], 'gzip');
    const quietMs = quick ? 1100 : 65000;
    const quietStarted = performance.now();
    while (performance.now() - quietStarted < quietMs) {
      await sleep(Math.min(10000, quietMs - (performance.now() - quietStarted)));
      assert(!get.ended && !post.ended, 'quiet SSE response ended prematurely');
    }
    if (!quick) { for (const stream of [get, post]) assert(stream.pings.length >= 6); }
    report.transport = {
      alpn: control.session.alpnProtocol,
      headers: get.headers,
      retry_ms: get.retry,
      ordinary_gzip: compressed.headers['content-encoding'],
      quiet_observed_ms: performance.now() - quietStarted,
      get_first_ms: get.arrivals.get(0)! - get.opened,
      post_first_ms: post.arrivals.get(0)! - post.opened,
      get_heartbeat_offsets_ms: get.pings.map((time) => time - get.opened),
      post_heartbeat_offsets_ms: post.pings.map((time) => time - post.opened),
      active: await metrics(),
    };
    get.close();
    post.close();
    report.after_cancel = await clean();

    console.error('SSE proxy: warmup');
    const warmup = await cohort(16, 'topics=16');
    await advance(warmup.probes, 16);
    warmup.close();
    await clean();
    const trials: Record<string, unknown>[] = [];
    report.capacity = trials;
    for (const topics of quick ? [1, 16] : [1, 16, 1024]) {
      for (const count of quick ? [16] : [1, 16, 256, 1024]) {
        for (let repeat = 1; repeat <= (quick ? 1 : 5); repeat++) {
          console.error(`SSE proxy: ${count} subscribers / ${topics} topics / repeat ${repeat}`);
          const group = await cohort(count, `topics=${topics}`);
          try {
            const updates: number[] = [], pings: number[] = [], mutations: number[] = [];
            for (let write = 0; write < (quick ? 2 : 5); write++) {
              const [changed, ping] = await Promise.all([
                advance(group.probes, topics),
                control.request('/ping'),
              ]);
              updates.push(...changed.updates_ms);
              mutations.push(changed.mutation_ms);
              assertEquals(ping.status, 200);
              pings.push(ping.elapsed_ms);
            }
            const activeSample = await metrics();
            assertEquals(activeSample.subscribers, count);
            assertEquals(activeSample.watchdogs, count);
            const trial: Record<string, unknown> = {
              subscribers: count,
              published_topics: topics,
              occupied_topics: Math.min(count, topics),
              topics_per_subscriber: 1,
              repeat,
              first_ms: distribution(
                group.probes.map((probe) => probe.arrivals.values().next().value! - probe.opened),
              ),
              update_ms: distribution(updates),
              ordinary_ms: distribution(pings),
              mutation_ms: distribution(mutations),
              active: activeSample,
            };
            if (count === 1024) {
              const excess = control.stream('/events/99999');
              await until(() => excess.status !== 0, 'excess subscriber response');
              assertEquals(excess.status, 503);
              excess.close();
              trial.excess_status = excess.status;
              const ordinary: number[] = [];
              const reloadStarted = performance.now();
              let reloading = true;
              const reload = control.request('/reload', {}).finally(() => reloading = false);
              // Retain the failure for the awaited result after the concurrent pings.
              reload.catch(() => {});
              while (reloading) {
                const response = await control.request('/ping');
                assertEquals(response.status, 200);
                ordinary.push(response.elapsed_ms);
              }
              const response = await reload;
              assertEquals(response.status, 200);
              const result = JSON.parse(response.body);
              assert(result.ok);
              assertEquals(result.prepared_asset_bytes, 2097152);
              trial.reload = {
                ...result,
                wall_ms: performance.now() - reloadStarted,
                ordinary_ms: distribution(ordinary),
              };
              await advance(group.probes, topics);
            }
            trials.push(trial);
          } finally {
            group.close();
          }
          trials.at(-1)!.cleanup = await clean();
          // Repeated HTTP/1 upstream closure consumes ephemeral source ports
          // until TCP TIME_WAIT expires. Do not benchmark client port exhaustion.
          if (!quick) await sleep(2000);
        }
      }
    }

    console.error('SSE proxy: sixteen topic memberships and rapid invalidations');
    const multi = await cohort(quick ? 16 : 256, 'all=1');
    const rapidStarted = performance.now();
    const writes: Promise<unknown>[] = [];
    for (let index = 0; index < (quick ? 10 : 100); index++) {
      const write = mutate(16);
      // A fast failure must remain handled while later writes are scheduled.
      // Promise.all below still propagates it through report/fixture cleanup.
      write.catch(() => {});
      writes.push(write);
      await sleep(10);
    }
    await Promise.all(writes);
    await advance(multi.probes, 16);
    report.rapid = {
      subscribers: multi.probes.length,
      topics_per_subscriber: 16,
      scheduled_writes: writes.length,
      interval_ms: 10,
      wall_ms: performance.now() - rapidStarted,
      observed_versions: distribution(multi.probes.map((probe) => probe.arrivals.size)),
      final_version: version,
      active: await metrics(),
      note:
        'overlapping writes can complete out of order; a final awaited mutation fences latest-state delivery',
    };
    multi.close();
    await clean();

    console.error('SSE proxy: stalled large-frame readers alongside responsive readers');
    const slow = await cohort(8, 'large=1', 1024, true);
    const fast = await cohort(32, 'topics=1');
    try {
      const before = await metrics(), pings: number[] = [], updates: number[] = [];
      for (let index = 0; index < (quick ? 10 : 80); index++) {
        const changed = await advance(fast.probes, 1);
        updates.push(...changed.updates_ms);
        const ping = await control.request('/ping');
        assertEquals(ping.status, 200);
        pings.push(ping.elapsed_ms);
      }
      report.slow_readers = {
        paused_readers: 8,
        frame_padding_bytes: 60000,
        initial_stream_window: 1024,
        fast_readers: 32,
        writes: quick ? 10 : 80,
        before,
        after: await metrics(),
        update_ms: distribution(updates),
        ordinary_ms: distribution(pings),
        observed_closed_slow_streams: slow.probes.filter((probe) => probe.ended).length,
        note:
          'Paused application readers; Deno/Caddy buffers remain. This is not proof of forced watchdog termination.',
      };
    } finally {
      slow.close();
      fast.close();
    }
    await clean();

    console.error('SSE proxy: simultaneous reconnect and snapshot catch-up');
    const count = quick ? 16 : 256;
    const old = await cohort(count, 'topics=1');
    old.close();
    await clean();
    await mutate(1);
    const reconnectStarted = performance.now();
    const [reconnected, reconnectPing] = await Promise.all([
      cohort(count, 'topics=1'),
      control.request('/ping'),
    ]);
    assertEquals(reconnectPing.status, 200);
    for (const probe of reconnected.probes) await probe.version(version);
    const sameId = control.stream('/events/0', false, 'GET', { 'last-event-id': String(version) });
    await bounded(sameId.ready, 15000, 'same Last-Event-ID reconnect');
    await sameId.version(version);
    report.reconnect = {
      streams: count,
      wall_ms: performance.now() - reconnectStarted,
      first_ms: distribution(reconnected.probes.map((probe) => probe.arrivals.get(version)! - probe.opened)),
      same_last_event_id_received_snapshot: true,
      ordinary_status: reconnectPing.status,
      ordinary_ms: reconnectPing.elapsed_ms,
      note:
        'Synthetic reconnects in batches of 64 without delay. Raw retry=1000. Live component jitter is separate.',
    };
    sameId.close();
    reconnected.close();
    await clean();

    console.error('SSE proxy: bounded drain and proxy replacement');
    const draining = control.stream('/events/0?duration_ms=1200');
    await bounded(draining.ready, 15000, 'drain initial frame');
    assertEquals((await control.request('/drain', {})).status, 200);
    assertEquals((await control.request('/ping')).status, 503);
    const rejected = control.stream('/events/1');
    await until(() => rejected.status !== 0, 'draining admission');
    assertEquals(rejected.status, 503);
    assertEquals(rejected.headers['retry-after'], '1');
    rejected.close();
    await advance([draining], 1);
    await until(() => draining.ended, 'shortened stream rotation', 10000);
    assertEquals((await control.request('/resume', {})).status, 200);
    await clean();
    const displaced = control.stream('/events/0');
    await bounded(displaced.ready, 15000, 'proxy replacement stream');
    const stopStarted = performance.now();
    const oldLog = proxy.log;
    const proxyExit = await proxy.stop();
    report.proxy_shutdown = proxyExit;
    assert(proxyExit.success && !proxyExit.forced, 'Caddy did not complete its configured shutdown grace');
    const stopMs = performance.now() - stopStarted;
    await until(() => displaced.ended, 'old proxy stream close');
    control.close();
    const port = proxy.port;
    report.first_proxy_log = oldLog();
    proxy = undefined;
    proxy = await startProxy(backend.port, work, caddy, port);
    control = await H2.open(proxy.base);
    await mutate(1);
    const replacement = control.stream('/events/0');
    await bounded(replacement.ready, 15000, 'proxy replacement fresh snapshot');
    await replacement.version(version);
    replacement.close();
    report.drain = {
      admission_status: 503,
      retry_after: '1',
      shortened_rotation_ms: 1200,
      existing_stream_updated: true,
      caddy_grace_ms: 2000,
      observed_stop_ms: stopMs,
      proxy_exit: proxyExit,
      proxy_replacement_snapshot: version,
      cleanup: await clean(),
    };

    console.error('SSE proxy: actual backend site restart');
    const restarted = control.stream('/events/0');
    await bounded(restarted.ready, 15000, 'backend restart initial frame');
    const restartStarted = performance.now();
    assertEquals((await control.request('/restart', {})).status, 200);
    await until(() => restarted.ended, 'backend restart closes previous stream', 15000);
    await until(
      async () => {
        try {
          return (await metrics()).restarts === 1;
        } catch {
          return false;
        }
      },
      'backend restart rebinds the same port',
      15000,
    );
    await mutate(1);
    const caughtUp = control.stream('/events/0');
    await bounded(caughtUp.ready, 15000, 'backend restart fresh snapshot');
    await caughtUp.version(version);
    caughtUp.close();
    report.backend_restart = {
      wall_ms: performance.now() - restartStarted,
      prior_stream_closed: true,
      reconnected_version: version,
      cleanup: await clean(),
    };

    console.error('SSE proxy: Chromium and WebKit eight-tab comparison');
    report.browsers = await runBrowserChecks(proxy.base, backend.base, async (target) => {
      await mutate(1, target);
    }, version + 1);
    report.after_browsers = await clean();
    control.close();
    control = undefined;
    await proxy.stop();
    report.after_proxy_stop = await clean();
    report.passed = true;
  } catch (error) {
    report.passed = false;
    report.error = error instanceof Error ? error.stack : String(error);
    throw error;
  } finally {
    for (const client of active) client.close();
    control?.close();
    await proxy?.stop();
    report.caddy_log = proxy?.log();
    await backend?.stop();
    report.backend_log = backend?.log();
    report.finished_at = new Date().toISOString();
    try {
      await Deno.mkdir(dirname(output), { recursive: true });
      await Deno.writeTextFile(output, JSON.stringify(report, null, 2) + '\n');
    } finally {
      await Deno.remove(work, { recursive: true });
    }
    console.error(`SSE proxy report: ${output}`);
  }
}

if (import.meta.main) {
  const [caddy, output, flag] = Deno.args;
  assert(
    caddy && output && (flag === undefined || flag === '--quick'),
    'Usage: sse_proxy_investigation.ts CADDY_PATH OUTPUT_JSON [--quick]',
  );
  await investigate(Deno.realPathSync(caddy), resolve(output), flag === '--quick');
}
