import { assertEquals } from '@std/assert';
import { engines, env, launch, pageErrors } from './harness.ts';

const base = env('ZEV_TEST_BASE');
for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`page behavior: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const failed: string[] = [];
      page.on('requestfailed', (request) => failed.push(request.url()));
      const names = ['Ada', 'Ada "><img src=x onerror=alert(1)> & <tag>'];
      for (const name of names) {
        await page.goto(`${base}/interactive/${encodeURIComponent(name)}`);
        assertEquals(await page.locator('script[type="module"]').count(), 1);
        assertEquals(await page.locator('[data-zev-page]').getAttribute('data-name'), name);
        await page.getByRole('button', { name: 'Try the page script' }).click();
        await page.getByRole('status').filter({ hasText: `Ready, ${name}.` }).waitFor();
        assertEquals(await page.getByRole('status').textContent(), `Ready, ${name}.`);
        assertEquals(
          await page.getByRole('status').evaluate((element) => getComputedStyle(element).color),
          'rgb(10, 80, 30)',
        );
        assertEquals(await page.locator('[data-zev-page] img').count(), 0);
      }
      await page.goto(`${base}/about`);
      assertEquals(await page.locator('script[type="module"]').count(), 0);
      assertEquals(await page.locator('link[href$="/interactive/show.css"]').count(), 0);
      assertEquals(errors, []);
      assertEquals(failed, []);
    } finally {
      await browser.close();
    }
  });
}
