import { assertEquals, assertMatch } from '@std/assert';
import { engines, env, join, launch, pageErrors, screenshotsDefault } from './harness.ts';

const base = env('ZEV_TEST_BASE');
const screenshots = Deno.env.get('STATIC_EXPORT_SCREENSHOTS') ||
  screenshotsDefault('zev-static-export-review');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`relocated static export: ${engine.name()}`, async () => {
    await Deno.mkdir(screenshots, { recursive: true });
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      for (const prefix of ['', '/fieldnotes']) {
        const url = (path: string) => base + prefix + path;
        const response = await page.request.get(url('/zev-static.json'));
        assertEquals(response.status(), 200);
        const manifest = await response.json();
        assertEquals(manifest.pages.map((item: { source: string }) => item.source).sort(), [
          '/',
          '/journal',
          '/journal/field-notes/',
          '/journal/welcome/',
        ]);
        for (const asset of manifest.assets) {
          assertEquals((await page.request.get(base + asset.url)).status(), 200, asset.url);
        }
        assertEquals((await page.request.get(url('/journal/draft/'))).status(), 404);
        assertEquals((await page.request.get(url('/unselected/'))).status(), 404);

        for (const [widthName, width] of [['desktop', 1440], ['narrow', 390]] as const) {
          await page.setViewportSize({ width, height: 960 });
          await page.goto(url('/'));
          assertMatch(await page.locator('main').textContent() || '', /Application-owned home/);
          await page.waitForFunction(() => document.documentElement.dataset.exportReady === 'yes');
          assertEquals(
            await page.locator('link[rel="stylesheet"]').getAttribute('href'),
            prefix + '/static/site.css',
          );
          assertEquals(
            await page.locator('body').evaluate((node) => getComputedStyle(node).maxWidth),
            '1024px',
          );
          await page.locator('#read-post').click();
          assertEquals(new URL(page.url()).pathname, prefix + '/journal/welcome/');
          assertEquals(new URL(page.url()).search, '?from=home');
          assertEquals(new URL(page.url()).hash, '#start-with-one-idea');
          assertEquals(await page.locator('#start-with-one-idea').textContent(), 'Start with one idea');
          assertEquals(await page.locator('h1').textContent(), 'Welcome to the journal');

          await page.getByRole('link', { name: 'Journal', exact: true }).click();
          assertEquals(new URL(page.url()).pathname, prefix + '/journal/');
          assertEquals(await page.locator('article h2 a').allTextContents(), [
            'Field notes from a slower afternoon',
            'Welcome to the journal',
          ]);
          await page.getByRole('link', { name: 'Field notes from a slower afternoon', exact: true }).click();
          assertEquals(new URL(page.url()).pathname, prefix + '/journal/field-notes/');
          await page.goto(url('/journal/field-notes/'));
          assertEquals((await page.reload())?.status(), 200);
          assertEquals(await page.locator('body').getAttribute('class'), 'field-notes');
          assertEquals(
            await page.locator('body').evaluate((node) => getComputedStyle(node).backgroundColor),
            'rgb(241, 238, 229)',
          );
          assertEquals(
            await page.locator('link[rel="stylesheet"]').getAttribute('href'),
            prefix + '/journal/field-notes/feature.css',
          );
          assertMatch(
            await page.locator('img').evaluate((node) => getComputedStyle(node).backgroundImage),
            new RegExp(prefix + '/journal/field-notes/photo\\.png'),
          );
          await page.waitForFunction(() =>
            document.images.length === 1 &&
            [...document.images].every((image) => image.complete && image.naturalWidth === 1200)
          );
          assertEquals(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
          await page.screenshot({
            path: join(screenshots, `${engine.name()}-${prefix ? 'project' : 'root'}-${widthName}.png`),
            fullPage: true,
          });
          await page.getByRole('link', { name: 'Journal', exact: true }).click();
          assertEquals(new URL(page.url()).pathname, prefix + '/journal/');
        }
      }
      assertEquals(errors, []);
      console.log(
        `PASS: ${engine.name()} root/hosting-prefix static-only desktop/narrow pages, links, queries, anchors, CSS and raster assets.`,
      );
    } finally {
      await browser.close();
    }
  });
}
