// Run against a fresh, otherwise idle station. One session per simulated tab.
// Reconnects and votes share a burst start, including dispatch. Then time
// a separate edit from POST dispatch with all readers already waiting.
import { livePage, renderRegion } from '../../tools/browser/live.ts';

const origin = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4472');
const now = () => performance.now();
const sustained = Deno.args.includes('--sustained');
const watchdog = setTimeout(() => {
  throw Error('Load run stalled');
}, sustained ? 180000 : 60000);

async function session(path: string) {
  const url = origin + path;
  const { headers, post: live, stream } = await livePage(url);
  const { cookie } = headers;
  // Keep pull-based timing so an intentional takeover can retire the old stream.
  async function connect() {
    const reader = await stream('main');
    let buffer = '', html = '', connection = '';
    let instance = 0, version = -1, ack = 0;
    async function until(done: (html: string) => boolean) {
      while (!done(html)) {
        if (!buffer.includes('\n')) {
          const chunk = await reader.read();
          if (chunk.done) throw Error('stream ended');
          buffer += chunk.value;
          continue;
        }
        const end = buffer.indexOf('\n');
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        if (!line.startsWith('data:')) continue;
        const frame = JSON.parse(line.slice(5));
        if (frame.version <= version) continue;
        const view = frame.regions.main;
        if (view.failed || view.ended) throw Error('component stopped');
        connection = frame.connection;
        html = renderRegion(html, view, version);
        ({ instance, ack } = view);
        version = frame.version;
      }
      return now();
    }
    const ready = await until(Boolean);
    async function vote(seq: number, choice: string, total: number) {
      const result = await live({
        op: 'event',
        connection,
        instance,
        region: 'main',
        seq,
        event: 'vote',
        fields: { choice },
      });
      if (result.status !== 204) throw Error('vote ' + result.status);
      const posted = now();
      const settled = await until((s) =>
        ack === seq && s.includes(`id="${choice}">${total}</strong>`) &&
        s.includes(`>${total} votes<`)
      );
      return { posted, settled };
    }
    return { ready, vote, until, close: () => reader.cancel() };
  }
  async function edit(text: string) {
    const page = await (await fetch(url, { headers: { cookie } })).text();
    const attr = page.match(/data-note="([^"]+)"/)![1];
    const { epoch, version } = JSON.parse(attr.replaceAll('&quot;', '"'));
    const body = JSON.stringify({ epoch, version, parts: [text] });
    const start = now();
    const result = await fetch(url, {
      method: 'POST',
      headers: { ...headers, 'content-type': 'application/json' },
      body,
    });
    if (result.status !== 200 || (await result.json()).text !== text) {
      throw Error('edit ' + result.status);
    }
    return start;
  }
  return { connect, edit, stream: await connect() };
}

const tabs = 256;
const voters = 16;
const all = [];
for (let i = 0; i < tabs; i += 16) {
  all.push(
    ...await Promise.all(
      Array.from({ length: 16 }, () => session(i ? '/' : '/poll')),
    ),
  );
}
const poll = all.slice(0, voters);
const notes = all.slice(voters);
console.log(
  'trial,reconnect_p50_ms,reconnect_p99_ms,vote_post_max_ms,poll_all_ms,edit_p50_ms,edit_p99_ms,edit_all_ms',
);
for (let round = 1; round <= (sustained ? 121 : 6); round++) {
  if (sustained) await new Promise((resolve) => setTimeout(resolve, 500));
  const start = now();
  const reconnect = notes.filter((_, i) => i % 2 === 0).map(async (c) => {
    const old = c.stream;
    c.stream = await c.connect();
    await old.close();
    return c.stream.ready - start;
  });
  const votes = poll.map((c) => c.stream.vote(round, round % 2 ? 'lake' : 'ridge', voters));
  const [times, results] = await Promise.all([
    Promise.all(reconnect),
    Promise.all(votes),
  ]);
  const marker = 'Survey round ' + round;
  const waiting = notes.map((c) => c.stream.until((s) => s.includes('# ' + marker + '\\n')));
  const edited = await notes[0].edit(
    '# ' + marker + '\n\n' + 'Field observation. '.repeat(100),
  );
  const delivery = (await Promise.all(waiting)).map((time) => time - edited);
  const p = (values: number[], q = 1) =>
    values.sort((a, b) => a - b)[Math.ceil(values.length * q) - 1].toFixed(2);
  if (round > 1) {
    console.log([
      round - 1,
      p(times, .5),
      p(times, .99),
      p(results.map((r) => r.posted - start)),
      p(results.map((r) => r.settled - start)),
      p(delivery, .5),
      p(delivery, .99),
      p(delivery),
    ].join(','));
  }
}
await Promise.all(all.map((c) => c.stream.close()));
clearTimeout(watchdog);
