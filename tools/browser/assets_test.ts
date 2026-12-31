import { assert, assertEquals, assertNotEquals } from '@std/assert';
import { engines, env, join, launch, pageErrors } from './harness.ts';
const base = env('ZEV_TEST_BASE');
for (const engine of engines(['chromium'])) {
  Deno.test(`assets: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const statuses: number[] = [];
      if (engine.name() === 'chromium') {
        const session = await page.context().newCDPSession(page);
        await session.send('Network.enable');
        session.on('Network.responseReceivedExtraInfo', (event) => statuses.push(event.statusCode));
      }
      await page.goto(base);
      await page.waitForFunction(() => document.documentElement.dataset.assetRevision === 'first');
      assertEquals(
        await page.locator('.asset-probe').evaluate((el) => getComputedStyle(el).color),
        'rgb(10, 20, 30)',
      );
      const css = await page.request.get(base + '/assets/site.css');
      const js = await page.request.get(base + '/assets/site.js');
      assertEquals(css.headers()['cache-control'], 'no-cache');
      assertEquals(css.headers()['content-encoding'], 'gzip');
      await page.reload();
      await page.waitForFunction(() => document.documentElement.dataset.assetRevision === 'first');
      if (engine.name() === 'chromium') {
        assert(statuses.includes(304), 'Normal browser reload did not revalidate cached assets');
      }
      const root = join(env('ZEV_TEST_APP'), 'priv/static');
      const cssPath = join(root, 'site.css');
      await Deno.writeTextFile(
        cssPath,
        (await Deno.readTextFile(cssPath)).replace('rgb(10, 20, 30)', 'rgb(30, 20, 10)'),
      );
      await page.waitForFunction(() =>
        getComputedStyle(document.querySelector('.asset-probe')!).color === 'rgb(30, 20, 10)'
      );
      const changedCss = await page.request.get(base + '/assets/site.css', {
        headers: { 'If-None-Match': css.headers().etag },
      });
      assertEquals(changedCss.status(), 200);
      assertNotEquals(changedCss.headers().etag, css.headers().etag);
      const jsPath = join(root, 'site.js');
      await Deno.writeTextFile(jsPath, (await Deno.readTextFile(jsPath)).replace("'first'", "'second'"));
      await page.waitForFunction(() => document.documentElement.dataset.assetRevision === 'second');
      const changedJs = await page.request.get(base + '/assets/site.js', {
        headers: { 'If-None-Match': js.headers().etag },
      });
      assertEquals(changedJs.status(), 200);
      assertNotEquals(changedJs.headers().etag, js.headers().etag);
      assertEquals(
        (await page.request.get(base + '/assets/site.js', {
          headers: { 'If-None-Match': changedJs.headers().etag },
        })).status(),
        304,
      );
      assertEquals(errors, []);
      console.log('PASS: browser revalidation and automatic CSS/JavaScript edits under /assets.');
    } finally {
      await browser.close();
    }
  });
}
