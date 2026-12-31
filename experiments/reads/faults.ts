// Replace the stream on the same document while work is in flight.
import { assert, assertEquals } from '@std/assert';
import { cohort, connect, livePage, renderRegion } from '../../tools/browser/live.ts';
import { pause, start } from './lab.ts';

const server = await start();
async function expect(owner: number, worker: number) {
  const begin = performance.now();
  while (true) {
    const s = await server.command('status');
    if (s.owner === owner && s.worker === worker && s.guard === worker && (owner || !s.streams)) return s;
    if (performance.now() - begin > 3000) throw Error(JSON.stringify(s));
    await pause(5);
  }
}

async function stream(page: Awaited<ReturnType<typeof livePage>>, region: string) {
  const reader = await page.stream(region);
  let connection = '', instance = 0, version = -1, html = '', buffer = '';
  async function wait(state: string) {
    const timeout = setTimeout(() => reader.cancel(), 3000);
    try {
      while (true) {
        const end = buffer.indexOf('\n');
        if (end < 0) {
          const { value, done } = await reader.read();
          assert(!done, 'missing ' + state);
          buffer += value;
          continue;
        }
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        if (!line.startsWith('data:')) continue;
        const frame = JSON.parse(line.slice(5)), view = frame.regions[region];
        assert(!view.failed && !view.ended);
        if (!view.pending) html = renderRegion(html, view, version);
        connection = frame.connection;
        instance = view.instance;
        version = frame.version;
        if (html.includes('data-status="' + state + '"')) return html;
      }
    } finally {
      clearTimeout(timeout);
    }
  }
  await wait('idle');
  return {
    connection,
    close: () => reader.cancel().catch(() => {}),
    wait,
    async run(q: string) {
      const r = await page.post({
        op: 'event',
        connection,
        instance,
        region,
        seq: 1,
        event: 'run',
        fields: { q },
      });
      await r.body?.cancel();
      assertEquals(r.status, 204);
      await wait('loading');
    },
  };
}

async function check(mode: string, region: string) {
  const url = server.origin + '/' + mode;
  const page = await livePage(url);
  const old = await stream(page, region);
  await old.run('old');
  const before = await expect(1, 1);
  const replacement = await stream(page, region);
  assert(old.connection !== replacement.connection);
  await expect(1, 0);
  await replacement.run('new');
  assert((await replacement.wait('ready')).includes('new ·'));
  await pause(400);
  await old.close();
  await replacement.close();
  const after = await expect(0, 0);
  assertEquals(after.finished - before.finished, 1);
  assertEquals(after.started - before.started, 1);
  const client = await connect(url, { region });
  await client.send('run', { q: 'old' });
  await expect(1, 1);
  await server.command('deny');
  await client.until((h) => h.includes('data-status="denied"'));
  await expect(1, 0);
  await server.command('allow');
  await pause(400);
  await client.until(() => true);
  assert(!client.html().includes('old ·'));
  await client.send('run', { q: 'new' });
  await client.until((h) => h.includes('new ·'));
  await server.command('deny');
  await client.until((h) => h.includes('data-status="denied"') && !h.includes('new ·'));
  await client.close();
  await expect(0, 0);
  await server.command('allow');
  const timings: Record<string, number> = {};
  for (const how of ['kill', 'disconnect']) {
    const s = await stream(await livePage(url), region);
    await s.run('timeout');
    const a = await expect(1, 1);
    const t = performance.now();
    if (how === 'kill') {
      await server.command('kill');
      await s.wait('idle'); // Live restarts a crashed component on the same stream
    } else await s.close();
    const b = await expect(how === 'kill' ? 1 : 0, 0);
    timings[how + '_ms'] = +(performance.now() - t).toFixed(2);
    assertEquals(b.started, a.started);
    assertEquals(b.finished, a.finished);
    if (how === 'kill') {
      await s.close();
      await expect(0, 0);
    }
  }
  const n = 25;
  await cohort(n, () => connect(url, { region }), async (clients) => {
    await Promise.all(clients.map((c) => c.send('run', { q: 'timeout' })));
    await expect(n, n);
    await server.command('deny');
    await Promise.all(clients.map((c) => c.until((h) => h.includes('data-status="denied"'))));
    await expect(n, 0);
    await server.command('allow');
    await Promise.all(clients.map((c) => c.send('run', { q: 'timeout' })));
    await expect(n, n);
  });
  await expect(0, 0);
  console.log(JSON.stringify({ mode, region, replacement: true, access: true, churn: n, ...timings }));
}

try {
  for (const mode of ['otp', 'helper', 'replace', 'drain']) {
    for (const region of ['search', 'report']) await check(mode, region);
  }
} finally {
  await server.stop();
}
