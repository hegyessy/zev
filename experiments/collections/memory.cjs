// Run inside a disposable Linux guest. Read the guest's own cgroup counters.
const { readFileSync } = require('node:fs');
const assert = require('node:assert/strict');
const { chromium, webkit } = require('./playwright-core');
const [engine, arm] = process.argv.slice(2);
const read = (file) => readFileSync('/sys/fs/cgroup/memory.' + file, 'utf8').trim();
const counter = (file, name) => Number(read(file).match(new RegExp('^' + name + ' (\\d+)', 'm'))[1]);

async function run() {
  const limit = Number(read('max'));
  assert(Number.isSafeInteger(limit));
  assert.match(readFileSync('/proc/meminfo', 'utf8'), /SwapTotal:\s+0 kB/);
  const frames = readFileSync('frames.jsonl', 'utf8').trim().split('\n');
  const first = frames.findIndex((text) => JSON.parse(text).regions.main.html);
  assert(first >= 0);
  const edits = frames.length - first - 1;
  assert(edits === 1000 || edits === 3000);
  const browser = await ({ chromium, webkit })[engine].launch();
  const errors = [];
  try {
    const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
    page.on('pageerror', (error) => errors.push(error.message));
    await page.route('http://127.0.0.1/', (route) =>
      route.fulfill({
        contentType: 'text/html',
        body: '<!doctype html><section data-zev-live data-zev-region="main" data-zev-csrf="lab">' +
          '<div data-zev-content></div><p data-zev-status></p></section>',
      }));
    await page.goto('http://127.0.0.1/');
    await page.evaluate(() => {
      const root = document.querySelector('section');
      const encoder = new TextEncoder();
      let feed;
      window.fetch = async () => {
        if (feed) throw Error('unexpected reconnection');
        return new Response(
          new ReadableStream({
            start(c) {
              feed = c;
            },
          }),
          {
            headers: { 'content-type': 'text/event-stream' },
          },
        );
      };
      let version = 0;
      const send = (text) => feed.enqueue(encoder.encode('event: zev-render\ndata: ' + text + '\n\n'));
      window.replay = async ({ frames, pending }) => {
        for (const text of frames.slice(0, pending)) send(text);
        for (const text of frames.slice(pending)) {
          const done = new Promise((resolve) =>
            root.addEventListener('zev:updated', resolve, { once: true })
          );
          send(text);
          await done;
          const box = document.querySelector('#inbox');
          if (+box.dataset.version !== ++version) throw Error('out of order');
          if (version % 10 === 0) await new Promise(requestAnimationFrame);
        }
        return version;
      };
    });
    await page.addScriptTag({ path: arm + '.js' });
    const cdp = engine === 'chromium' ? await page.context().newCDPSession(page) : null;
    const samples = [];
    const started = Date.now();
    let peakAnon = 0;
    const monitor = setInterval(() => peakAnon = Math.max(peakAnon, counter('stat', 'anon')), 50);
    try {
      for (let stop = 0; stop <= edits; stop += 250) {
        const start = stop === 0 ? 0 : first + stop - 249;
        const version = await page.evaluate((batch) => window.replay(batch), {
          frames: frames.slice(start, first + stop + 1),
          pending: stop === 0 ? first : 0,
        });
        assert.equal(version, stop + 1);
        if (stop === 0) await page.fill('#draft-51', 'Draft café 🌊');
        assert.equal(await page.inputValue('#draft-51'), 'Draft café 🌊');
        assert.equal(await page.locator('#inbox article').count(), 120);
        const sample = { stop, current: Number(read('current')), anon: counter('stat', 'anon') };
        if (cdp) {
          sample.before = await cdp.send('Memory.getDOMCounters');
          // Leave normal memory pressure in place throughout the run.
          if (stop === edits) {
            await cdp.send('HeapProfiler.collectGarbage');
            sample.after = await cdp.send('Memory.getDOMCounters');
          }
        }
        sample.settled = counter('stat', 'anon');
        sample.elapsed = Date.now() - started;
        sample.pressure = counter('events', 'max');
        console.error(JSON.stringify(sample));
        samples.push(sample);
      }
    } finally {
      clearInterval(monitor);
    }
    const peak = Number(read('peak'));
    assert(peak > 0 && peakAnon > 0);
    const killed = counter('events', 'oom_kill');
    assert.equal(killed, 0);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({
      engine,
      version: browser.version(),
      arm,
      limit,
      peak,
      peakAnon,
      killed,
      samples,
    }));
  } finally {
    await browser.close();
  }
}
run().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
