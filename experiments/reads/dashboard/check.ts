// Run from tools/browser. Optionally pass a directory for desktop and narrow captures.
import { assert, assertEquals } from '@std/assert';
import { engines, launch, sleep } from '../../../tools/browser/harness.ts';

const port = Deno.env.get('PORT') || '4596';
const origin = 'http://127.0.0.1:' + port;
const folder = Deno.args[0];
const viewer = await launch(engines(['chromium'])[0]);

async function serve(enabled: boolean) {
  const child = new Deno.Command('escript', {
    cwd: new URL('../../../', import.meta.url),
    args: ['experiments/reads/run', ...(enabled ? ['dashboard'] : [])],
    env: { PORT: port },
    stdin: 'piped',
    stdout: 'piped',
  }).spawn();
  const out = child.stdout.pipeThrough(new TextDecoderStream()).getReader();
  const input = child.stdin.getWriter();
  let buf = '';
  async function line(prefix: string) {
    while (true) {
      const i = buf.indexOf('\n');
      if (i < 0) {
        const r = await out.read();
        if (r.done) throw Error('server stopped');
        buf += r.value;
        continue;
      }
      const text = buf.slice(0, i);
      buf = buf.slice(i + 1);
      if (text.startsWith(prefix)) return text.slice(prefix.length);
    }
  }
  async function command(op: string) {
    await input.write(new TextEncoder().encode(op + '\n'));
    return JSON.parse('{' + await line('{'));
  }
  async function stop() {
    await input.close();
    assert((await child.status).success);
  }
  const url = await line(enabled ? 'Dashboard ' : 'Open ');
  return { url, command, stop };
}

try {
  const regular = await serve(false);
  try {
    for (const path of ['/dashboard', '/dashboard/sample']) {
      const r = await fetch(origin + path);
      assertEquals(r.status, 404);
      await r.body?.cancel();
    }
  } finally {
    await regular.stop();
  }
  const server = await serve(true);
  const page = await viewer.newPage();
  page.setDefaultTimeout(6000);
  const wait = (state: string) => page.locator('body[data-state=' + state + ']').waitFor();
  const cell = async (id: string) => await page.locator('#' + id).innerText();
  const capture = async (state: string) => {
    await wait(state);
    for (const [width, height] of [[1200, 720], [390, 820]]) {
      await page.setViewportSize({ width, height });
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      await wait(state);
      if (folder) {
        await page.screenshot({
          path: folder + '/' + state.toLowerCase() + '-' + width + '.png',
          fullPage: true,
        });
      }
    }
  };
  try {
    for (const headers of [new Headers(), new Headers({ 'x-dashboard-key': 'wrong' })]) {
      const r = await fetch(origin + '/dashboard/sample', { headers });
      assertEquals(r.status, 403);
      await r.body?.cancel();
    }
    assertEquals((await server.command('status')).observing, false);
    await page.goto(origin + '/dashboard#expired');
    await wait('Disconnected');
    assert((await cell('summary')).includes('new dashboard link'));
    assertEquals((await server.command('status')).observing, false);
    await page.goto(server.url);
    await wait('Idle');
    assertEquals(page.url(), origin + '/dashboard');
    await page.waitForFunction(() => document.querySelector('#rate')?.textContent === '0.0');
    assertEquals(await cell('streams'), '0');
    assertEquals(await cell('regions'), '0');
    assertEquals(await cell('render'), '—');
    await capture('Idle');
    const desk = await viewer.newPage();
    await desk.goto(origin + '/helper');
    await desk.locator('[data-zev-state=connected] #report').waitFor();
    await desk.locator('#search-q').fill('private-query');
    await desk.locator('#search[data-status=ready]').waitFor();
    await wait('Active');
    assertEquals(await cell('streams'), '1');
    assertEquals(await cell('regions'), '2');
    assert(!(await page.content()).includes('private-query'));
    await page.waitForFunction(() =>
      document.querySelector('#window')?.textContent?.includes('0 publishes and 0 renders')
    );
    const expected = await server.command('burst');
    assertEquals(expected, { reports: 1, queued_each: 32, publications: 100 });
    await wait('Overloaded');
    const queued = Number(await cell('report td:nth-child(4)'));
    // One coalesced wake-up, plus a possible one-second access check.
    assert(queued >= expected.queued_each + 1 && queued <= expected.queued_each + 2);
    assertEquals(await cell('report td:nth-child(5)'), '+' + queued);
    assertEquals(await cell('search td:nth-child(4)'), '0');
    assert((await cell('window')).includes('100 publishes'));
    console.log('Burst', await cell('report'), await cell('window'));
    await capture('Overloaded');
    await wait('Active');
    const render = parseFloat(await cell('render'));
    assert(render >= 1800 && render < 5000);
    assertEquals(await cell('report td:nth-child(4)'), '0');
    console.log('Render ms', render);
    await capture('Active');
    await desk.close();
    await wait('Idle');
    assertEquals((await server.command('status')).observing, true);
    await page.goto('about:blank');
    await sleep(3400);
    assertEquals((await server.command('status')).observing, false);
    await page.goto(server.url);
    await wait('Idle');
  } finally {
    await server.stop();
  }
  await capture('Disconnected');
  assertEquals(await cell('streams'), '—');
  await page.close();
  console.log('Dashboard passed');
} finally {
  await viewer.close();
}
