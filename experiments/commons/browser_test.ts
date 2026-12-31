import { assert, assertEquals } from '@std/assert';
import type { Page } from 'playwright';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';
import { isolated, key, origin, start } from './lab.ts';

const ready = (p: Page) => p.locator('[data-zev-state=connected]').waitFor();

async function capture(page: Page, name: string) {
  const dir = Deno.env.get('COMMONS_VISUALS');
  for (const width of [375, 1280]) {
    await page.setViewportSize({ width, height: 960 });
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), name);
    if (dir && page.context().browser()?.browserType().name() === 'chromium') {
      await page.screenshot({ path: dir + '/' + name + '-' + width + '.png', fullPage: true });
    }
  }
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(
    engine.name() + ' · cross a boundary, change a card, follow a feed',
    () =>
      isolated(async (dir) => {
        let server = await start(dir, 'preview');
        try {
          const browser = await launch(engine);
          try {
            const [a, b] = await Promise.all([browser.newPage(), browser.newPage()]);
            const errors = [a, b].map(pageErrors);
            const visit = async (p: Page, path: string) => {
              p.setDefaultTimeout(6500);
              await p.goto(origin + path);
              await ready(p);
            };
            await Promise.all([a, b].map((p) => visit(p, '/world')));
            await b.locator('#map[data-nearby="1"]').waitFor();
            const sail = async (dir: string, zone: number, x: number) => {
              await a.locator('#helm button[value=' + dir + ']').click();
              await a.locator('#map[data-zone="' + zone + '"][data-x="' + x + '"]').waitFor();
            };
            await sail('east', 0, 4);
            await b.locator('.peer').waitFor();
            await capture(b, 'world');
            for (const x of [5, 6, 7]) await sail('east', 0, x);
            await sail('east', 1, 0);
            await b.locator('#map[data-nearby="0"]').waitFor();
            await sail('west', 0, 7);
            await b.locator('#map[data-nearby="1"]').waitFor();
            const guest = await a.getAttribute('#map', 'data-guest');
            await server.command('restart-world');
            await a.locator(`#map[data-x="3"][data-nearby="1"]:not([data-guest="${guest}"])`).waitFor();
            await sail('east', 0, 4);
            await b.locator('.peer').waitFor();
            await visit(a, '/board');
            await b.locator('#map[data-nearby="0"]').waitFor();
            await visit(b, '/board');
            await capture(b, 'reader');
            assertEquals(await b.locator('#new-card').count(), 0);
            await a.fill('#key', key);
            await a.click('#unlock button');
            await a.locator('#board[data-role=editor]').waitFor();
            await ready(a);
            const task = 'Review <bay> & reef 🌊';
            await a.fill('#new-card input', task);
            await a.click('#new-card button');
            await b.getByText(task, { exact: true }).waitFor();
            await a.locator('#task-7 [value=doing]').click();
            await b.locator('#doing #task-7').waitFor();
            await a.locator('#doing #task-7').waitFor();
            assertEquals(await a.inputValue('#new-card input'), '');
            await capture(a, 'board');
            // Type the next title before the previous request reaches the board.
            const release = Promise.withResolvers<void>();
            await a.route(origin + '/board', async (route) => {
              if (route.request().postDataJSON()?.event === 'create') await release.promise;
              await route.continue();
            });
            await a.fill('#new-card input', 'Check buoy');
            await a.click('#new-card button');
            try {
              await a.fill('#new-card input', 'Next draft');
            } finally {
              release.resolve();
            }
            await a.locator('#task-8').waitFor();
            assertEquals(await a.inputValue('#new-card input'), 'Next draft');
            await a.addInitScript(() => {
              const request = globalThis.fetch;
              globalThis.fetch = (url, options) => {
                if (new Headers(options?.headers).get('accept') === 'text/event-stream') {
                  const cut = new AbortController();
                  globalThis.addEventListener('disconnect', () => cut.abort(), { once: true });
                  return request(url, {
                    ...options,
                    signal: AbortSignal.any([cut.signal, options!.signal!]),
                  });
                }
                return request(url, options);
              };
            });
            await visit(a, '/pulse');
            const navigation = await a.evaluate(() => performance.timeOrigin);
            await capture(a, 'pulse');
            await a.click('#feeds button[value="/pulse/api"]');
            await a.locator('#feeds button[value="/pulse/api"][aria-pressed=true]').waitFor();
            assertEquals(a.url(), origin + '/pulse/api');
            assertEquals(await a.evaluate(() => performance.timeOrigin), navigation);
            await a.evaluate(() => globalThis.dispatchEvent(new Event('disconnect')));
            await a.locator('[data-zev-state=connecting]').waitFor();
            await ready(a);
            await a.locator('#feeds button[value="/pulse/api"][aria-pressed=true]').waitFor();
            assertEquals(a.url(), origin + '/pulse/api');
            await a.reload();
            await ready(a);
            const before = Number(await a.getAttribute('#api', 'data-count'));
            await a.waitForFunction(
              (n) => Number(document.querySelector('#api')?.getAttribute('data-count')) > n,
              before,
            );
            assertEquals(await a.locator('#jobs,#edge').count(), 0);
            await capture(a, 'pulse-api');
            await a.click('#feeds button[value="/pulse"]');
            await a.locator('#jobs').waitFor();
            assertEquals(await a.locator('.pulse-card').count(), 3);
            await a.close();
            const fallback = await browser.newPage({ javaScriptEnabled: false });
            await fallback.goto(origin + '/pulse');
            await fallback.click('#feeds button[value="/pulse/api"]', { timeout: 5000 });
            await fallback.waitForURL('**/pulse/api*', { timeout: 5000 });
            assertEquals(await fallback.locator('#api').count(), 1);
            assertEquals(await fallback.locator('#jobs,#edge').count(), 0);
            await fallback.close();
            await b.goto('about:blank');
            await server.stop();
            server = await start(dir);
            await visit(b, '/board');
            await b.locator('#doing #task-7').waitFor();
            assertEquals(await b.textContent('#task-7 h3'), task);
            assertEquals(await b.getAttribute('#board', 'data-role'), 'reader');
            assertEquals(errors.flat(), []);
          } finally {
            await browser.close();
          }
        } finally {
          await server.stop();
        }
      }),
  );
}
