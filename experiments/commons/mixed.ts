// All three pages share one server under concurrent browser load.
import { assert, assertEquals } from '@std/assert';
import type { Page } from 'playwright';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';
import { isolated, key, origin, start } from './lab.ts';

const n = 12;
const now = () => performance.now();
const all = (pages: Page[], action: (page: Page, i: number) => Promise<unknown>) =>
  Promise.all(pages.map(action));

await isolated(async (dir) => {
  const server = await start(dir);
  try {
    const browser = await launch(engines(['chromium'])[0]);
    try {
      const pages = await Promise.all(Array.from({ length: n * 3 }, () => browser.newPage()));
      const errors = pages.map(pageErrors);
      const boats = pages.slice(0, n), editors = pages.slice(n, n * 2), dashboards = pages.slice(n * 2);
      const ready = (page: Page) => page.locator('[data-zev-state=connected]').waitFor();
      await all(pages, async (p, i) => {
        p.setDefaultTimeout(10000);
        await p.goto(origin + ['/world', '/board', '/pulse'][Math.floor(i / n)]);
        await ready(p);
      });
      await all(editors, async (p, i) => {
        await p.fill('#key', key);
        await p.click('#unlock button');
        await p.locator('#board[data-role=editor]').waitFor();
        await ready(p);
        await p.fill('#new-card input', 'Sample ' + i);
      });
      const boardReady = (version: number) =>
        all(editors, (p) => p.locator('#board[data-version="' + version + '"]').waitFor());
      await all(editors, (p) => p.click('#new-card button'));
      await boardReady(6 + n);
      await all(boats, (p) => p.locator('#map[data-nearby="11"]').waitFor());
      const status = await server.command('status');
      assertEquals(status.streams, n * 3);
      for (let round = 1; round <= 10; round++) {
        const east = round <= 5;
        const x = 3 + (east ? round : 10 - round);
        const lane = round % 2 ? 'doing' : 'todo';
        const startTime = now();
        const [world_ms, board_ms, pulse_ms] = await Promise.all([
          (async () => {
            await all(boats, (p) => p.click('#helm [value=' + (east ? 'east' : 'west') + ']'));
            const pos = '#map[data-nearby="11"][data-zone="' + Math.floor(x / 8) + '"][data-x="' + x % 8 +
              '"]';
            await all(boats, (p) => p.locator(pos).waitFor());
            const max = Math.max(
              ...await all(boats, async (p) => Number(await p.getAttribute('#map', 'data-rev'))) as number[],
            );
            await all(boats, (p) => p.locator(pos + '[data-rev="' + max + '"]').waitFor());
          })(),
          (async () => {
            await all(editors, (p, i) => p.click('#task-' + (7 + i) + ' button[value=' + lane + ']'));
            await boardReady(6 + n * (1 + round));
            await all(editors, async (p) => {
              assertEquals(await p.locator('#' + lane + ' article').count(), n + (lane === 'todo' ? 3 : 2));
              assertEquals(await p.textContent('#notice'), 'Card moved.');
            });
          })(),
          (async () => {
            const { records } = await server.command('all');
            assertEquals(records, 30000);
            await all(
              dashboards,
              (p) =>
                p.waitForFunction(
                  (count) =>
                    document.querySelectorAll('.pulse-card[data-count="' + count + '"]').length === 3,
                  round * 10000,
                ),
            );
          })(),
        ].map((action) => action.then(() => Math.round(now() - startTime))));
        console.log(
          JSON.stringify({
            round,
            browsers: pages.length,
            world_ms,
            board_ms,
            pulse_ms,
            slowest_ms: Math.max(world_ms, board_ms, pulse_ms),
          }),
        );
      }
      assertEquals(errors.flat(), []);
      assert((await server.command('status')).players === n);
    } finally {
      await browser.close();
    }
  } finally {
    await server.stop();
  }
});
