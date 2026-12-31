// One action in an otherwise quiet VM. Correlate by an observation window,
// never by attaching a document, topic or user identifier to the metrics.
import { assert, assertEquals } from '@std/assert';
import { close, delay, drained, join, lab, log, move, now, round, until } from './lab.ts';

await lab('local', async (host) => {
  const base = (await host.status()).subscribers;
  const page = await host.live();
  const tab = await join(host, 1, 'board', false);
  const metrics = () => host.command('metrics');
  const bytes = tab.client.traffic.received_bytes;
  page.reset();
  await host.command('observe');
  const start = now();
  const live = page.until((html) => html.includes('data-version="7"'));
  const reply = await tab.client.request(move(tab.state.cards[0]));
  assert(reply.ok);
  const push = await tab.client.next();
  assertEquals(push.state.version, 7);
  const live_ms = round((await live) - start);
  // Withhold only this subscriber's credit, after the Live page has updated.
  await delay(40);
  assertEquals((await metrics()).channel_seen_us.count, 0);
  tab.client.send({ seen: push.seq });
  await until(async () => (await metrics()).channel_seen_us.count === 1, 'acknowledgement');
  const action = await metrics();
  assertEquals(action.publications, 2); // the board and the rendered document
  assertEquals(action.wakeups, 4); // cache, Live worker, channel and stream
  assertEquals(action.combined, 0);
  assertEquals(action.wakeup_us.count, 4);
  assertEquals(action.channel_view_us.count, 1);
  assertEquals(action.read_us.count, 2);
  assertEquals(action.render_us.count, 1);
  assertEquals(action.websocket_bytes, tab.client.traffic.received_bytes - bytes);
  assertEquals(action.sse_write_us.count, page.counters().frames);
  assert(action.sse_bytes >= page.counters().bytes);
  await close([tab]);
  await page.close();
  await drained(host, base);
  await until(async () => {
    const end = await metrics();
    return end.sse_disconnects === 1 && end.websocket_disconnects === 1;
  }, 'stream and socket termination');

  const fresh = await host.live();
  assert(fresh.html().includes('data-version="7"'));
  await fresh.close();
  await drained(host, base);
  await until(async () => (await metrics()).sse_disconnects === 2, 'resynchronized stream closed');
  const end = await metrics();
  assertEquals(end.sse_syncs, 1);
  await host.command('detach');
  assertEquals(await metrics(), { enabled: false });
  log({ live_ms, action, syncs: end.sse_syncs, closed: end.sse_disconnects + end.websocket_disconnects });
});
