import { assert, assertEquals, base, start } from './lab.ts';
import { engines, launch } from '../../tools/browser/harness.ts';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(engine.name() + ' · board links, navigation and drafts', async () => {
    const server = await start();
    const browser = await launch(engine);
    try {
      const plain = await browser.newPage({ javaScriptEnabled: false });
      plain.setDefaultTimeout(6000);
      await plain.goto(base + '/board');
      await plain.getByRole('link', { name: 'Done', exact: true }).click();
      assertEquals(await plain.locator('#selection li').count(), 3);
      await plain.locator('#selection li a').first().click();
      assertEquals(await plain.locator('#selection h1').innerText(), 'Clear the switchbacks');
      await plain.goBack();
      assertEquals(plain.url(), base + '/board?filter=done');
      assertEquals(await plain.locator('#memo').count(), 0);
      await plain.close();
      const fallback = await browser.newPage();
      let blocked = 0;
      await fallback.route('**/*', (route) => {
        if (route.request().resourceType() === 'script' && route.request().url().includes('zev-live')) {
          blocked++;
          return route.abort();
        }
        return route.continue();
      });
      await fallback.goto(base + '/board');
      await fallback.locator('#selection li a').first().click();
      assertEquals(fallback.url(), base + '/board?card=1');
      await fallback.waitForLoadState('load');
      assert(blocked >= 2);
      assertEquals(await fallback.locator('#memo').count(), 0);
      await fallback.close();
      const page = await browser.newPage({ viewport: { width: 390, height: 640 } });
      page.setDefaultTimeout(6500);
      const ready = () =>
        page.locator('[data-zev-region=browse][data-zev-state=connected]').waitFor({ state: 'attached' });
      const visit = (id: string) => page.locator('#selection a[href="/board?card=' + id + '"]').click();
      const heading = (text: string) => page.locator('#selection h1').filter({ hasText: text }).waitFor();
      const capture = async (state: string) => {
        const dir = Deno.env.get('CARDS_SHOTS');
        if (!dir || engine.name() !== 'chromium') return;
        for (const width of [1200, 390]) {
          await page.setViewportSize({ width, height: 640 });
          assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
          await page.screenshot({ path: dir + '/' + state + '-' + width + '.png', fullPage: true });
        }
      };
      const response = await page.goto(base + '/board');
      assertEquals(response?.status(), 200);
      await ready();
      await page.locator('[data-zev-region=memo][data-zev-state=connected]').waitFor();
      await capture('board');
      const historyLength = () => page.evaluate(() => history.length);
      const length = await historyLength();
      await page.fill('#message', 'Meet at the east gate');
      await page.click('#memo button');
      await page.locator('#saved[data-count="1"]').waitFor();
      await page.fill('#message', 'Keep my unsaved edit');
      await page.locator('#selection nav').getByText('Open').click();
      await heading('Open cards');
      assertEquals(page.url(), base + '/board?filter=open');
      assertEquals(await historyLength(), length);
      const last = page.locator('#selection li a').last();
      await last.focus();
      await page.evaluate(() => scrollTo(0, 230));
      const y = await page.evaluate(() => scrollY);
      assert(y > 0);
      await last.press('Enter');
      await heading('Count the summit signs');
      assertEquals(page.url(), base + '/board?card=8');
      assertEquals(await historyLength(), length + 1);
      assertEquals(await page.evaluate(() => document.activeElement?.tagName), 'H1');
      await capture('detail');
      const copy = await browser.newPage({ javaScriptEnabled: false });
      await copy.goto(page.url());
      assertEquals(await copy.locator('#selection h1').innerText(), 'Count the summit signs');
      await copy.close();
      await page.goBack();
      await heading('Open cards');
      assertEquals(await page.evaluate(() => document.activeElement?.getAttribute('href')), '/board?card=8');
      assertEquals(await page.evaluate(() => scrollY), y);
      await page.goForward();
      await heading('Count the summit signs');
      assertEquals(await page.inputValue('#message'), 'Keep my unsaved edit');
      await page.reload();
      await ready();
      await heading('Count the summit signs');
      assertEquals(await server.command('stats'), { saves: 1 });
      await page.click('#selection a');
      await heading('Trail board');
      await page.fill('#message', 'Never send on reconnect');
      let mode = 'delay';
      const held = Promise.withResolvers<void>();
      const release = Promise.withResolvers<void>();
      await page.route('**/board*', async (route) => {
        const r = route.request();
        if (r.method() === 'POST' && r.postDataJSON()?.event === 'select') {
          if (mode === 'delay') {
            mode = 'pass';
            held.resolve();
            await release.promise;
          } else if (mode === 'drop') {
            mode = 'pass';
            return route.abort();
          }
        }
        await route.continue();
      });
      await page.evaluate(() => {
        const el = document.querySelector('#selection')!;
        new MutationObserver(() => {
          if (el.querySelector('h1')?.textContent === 'Survey the north trail') {
            el.setAttribute('data-stale', 'yes');
          }
        }).observe(el, { childList: true, subtree: true });
      });
      await visit('1');
      await Promise.race([
        held.promise,
        page.waitForTimeout(4000).then(() => {
          throw Error('No selection request');
        }),
      ]);
      await visit('2');
      await page.fill('#message', 'Editing while the card loads');
      release.resolve();
      await heading('Clear the switchbacks');
      assertEquals(await page.locator('#selection').getAttribute('data-stale'), null);
      assertEquals(await page.evaluate(() => document.activeElement?.id), 'message');
      await page.click('#selection a');
      await heading('Trail board');
      const unsafe = page.locator('#selection li a').first();
      await unsafe.evaluate((el) => el.setAttribute('href', '//invalid.example'));
      await unsafe.click();
      assertEquals(page.url(), base + '/board');
      assertEquals((await page.request.get(base + '/board?card=1&card=2')).status(), 400);
      const third = page.locator('#selection a[href="/board?card=3"]');
      await third.focus();
      await page.evaluate(() => scrollTo(0, 160));
      await third.press('Enter');
      await heading('Check the creek crossing');
      mode = 'drop';
      await page.goBack();
      await heading('Trail board');
      assertEquals(mode, 'pass');
      assertEquals(await page.evaluate(() => document.activeElement?.getAttribute('href')), '/board?card=3');
      assertEquals(await page.evaluate(() => scrollY), 160);
      assertEquals(await page.inputValue('#message'), 'Editing while the card loads');
      assertEquals(await server.command('stats'), { saves: 1 });
      await visit('1');
      await heading('Survey the north trail');
      await server.command('delete');
      await heading('Card removed');
      assertEquals((await page.request.get(page.url())).status(), 404);
      await page.goBack();
      await heading('Trail board');
      await server.command('deny');
      await heading('Access ended');
      const previous = await page.locator('#result').getAttribute('data-stamp');
      await page.goForward();
      await page.waitForFunction((stamp) => {
        const view = document.querySelector<HTMLElement>('#result');
        return view && view.dataset.stamp !== stamp && view.dataset.denied === 'true' &&
          document.querySelector('#route-status')?.textContent === '';
      }, previous);
      assertEquals(page.url(), base + '/board?card=1');
      await heading('Access ended');
      assertEquals((await page.request.get(page.url())).status(), 403);
      assertEquals(await server.command('stats'), { saves: 1 });
    } finally {
      await browser.close();
      await server.stop();
    }
  });
}
