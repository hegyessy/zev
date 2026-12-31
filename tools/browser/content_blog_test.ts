import { assertEquals, assertMatch } from '@std/assert';
import {
  engines,
  env,
  exists,
  join,
  launch,
  navigations,
  pageErrors,
  screenshotsDefault,
  sleep,
} from './harness.ts';

const base = env('ZEV_TEST_BASE');
const app = env('ZEV_TEST_APP');
const directory = join(app, 'priv/content/posts');
const welcome = join(directory, 'welcome.md');
const feature = join(directory, 'field-notes/index.md');
const added = join(directory, 'one-more.md');
const unsafe = join(directory, 'field-notes/unsafe.png');
const original = Deno.readTextFileSync(welcome);
const originalFeature = Deno.readTextFileSync(feature);
const screenshots = Deno.env.get('CONTENT_BLOG_SCREENSHOTS') || screenshotsDefault('zev-content-blog-review');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`generated blog: ${engine.name()}`, async () => {
    await Deno.mkdir(screenshots, { recursive: true });
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const navigation = navigations(page);
      await page.goto(base + '/journal');
      const links = page.locator('article h2 a');
      assertEquals(await links.allTextContents(), [
        'Offset second',
        'Offset first',
        'Field notes from a slower afternoon',
        'Welcome to the journal',
        'Undated note',
      ]);
      assertEquals(await links.evaluateAll((items) => items.map((item) => item.getAttribute('href'))), [
        '/journal/offset-second/',
        '/journal/offset-first/',
        '/journal/field-notes/',
        '/journal/welcome/',
        '/journal/undated/',
      ]);
      assertEquals(await page.locator('time').first().textContent(), '2030-12-31T23:00:00Z');
      assertEquals((await page.request.get(base + '/journal/draft/')).status(), 404);

      // Capture the generated result at both widths, before changing its files.
      for (
        const [name, path] of [
          ['index', '/journal'],
          ['native-post', '/journal/welcome/'],
          ['feature-post', '/journal/field-notes/'],
        ]
      ) {
        for (const [widthName, width] of [['desktop', 1440], ['narrow', 390]] as const) {
          await page.setViewportSize({ width, height: 960 });
          await page.goto(base + path);
          if (name === 'feature-post') {
            assertEquals(await page.locator('body').getAttribute('class'), 'field-notes');
            assertEquals(
              await page.locator('body').evaluate((item) => getComputedStyle(item).backgroundColor),
              'rgb(241, 238, 229)',
            );
            assertEquals(
              await page.locator('link[rel="stylesheet"]').getAttribute('href'),
              '/journal/field-notes/feature.css',
            );
            await page.waitForFunction(() =>
              document.images.length === 1 &&
              [...document.images].every((img) => img.complete && img.naturalWidth > 0)
            );
          }
          if (name === 'native-post') assertEquals(await page.locator('link[rel="stylesheet"]').count(), 0);
          assertEquals(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
          await page.screenshot({
            path: join(screenshots, `${engine.name()}-${name}-${widthName}.png`),
            fullPage: true,
          });
        }
      }

      await page.goto(base + '/journal/field-notes?read=slowly');
      assertEquals(new URL(page.url()).pathname, '/journal/field-notes/');
      assertEquals(new URL(page.url()).search, '?read=slowly');
      assertEquals((await page.request.get(base + '/journal/field-notes/photo.png')).status(), 200);
      assertEquals((await page.request.get(base + '/journal/field-notes/feature.css')).status(), 200);

      // Publishing requires only a new Markdown file: no route or index edit.
      await page.goto(base + '/journal');
      await Deno.writeTextFile(
        added,
        '---\ntitle: One more observation\ndate: "2033-01-01"\n---\n# One more observation\n',
      );
      await page.waitForSelector('a[href="/journal/one-more/"]', { timeout: 15000 });
      assertEquals(await links.first().textContent(), 'One more observation');
      await page.locator('a[href="/journal/one-more/"]').click();
      assertEquals(await page.locator('h1').textContent(), 'One more observation');
      await page.goto(base + '/journal');
      await Deno.writeTextFile(
        added,
        '---\ntitle: One more observation\ndate: "2033-01-01"\ndraft: true\n---\n# One more observation\n',
      );
      await page.waitForSelector('a[href="/journal/one-more/"]', { state: 'detached', timeout: 15000 });
      assertEquals((await page.request.get(base + '/journal/one-more/')).status(), 404);
      await Deno.remove(added);

      // Invalid metadata and unsafe asset publication retain the last snapshot.
      await page.goto(base + '/journal/welcome/');
      const lastGood = async () => {
        assertEquals((await page.request.get(base + '/journal/welcome/')).status(), 200);
        assertMatch(
          await (await page.request.get(base + '/journal/welcome/')).text(),
          /Welcome to the journal/,
        );
      };
      let before = navigation.count;
      await Deno.writeTextFile(
        welcome,
        original.replace('2026-01-12', '2026-02-30').replaceAll(
          'Welcome to the journal',
          'Invalid date leaked',
        ),
      );
      await sleep(2800);
      assertEquals(navigation.count, before, 'invalid date refreshed the browser');
      await lastGood();
      await Deno.writeTextFile(welcome, original.replaceAll('Welcome to the journal', 'Recovered journal'));
      await page.getByRole('heading', { name: 'Recovered journal', exact: true }).waitFor({ timeout: 15000 });
      await Deno.writeTextFile(welcome, original);
      await page.getByRole('heading', { name: 'Welcome to the journal', exact: true }).waitFor({
        timeout: 15000,
      });
      before = navigation.count;
      await Deno.writeTextFile(feature, originalFeature.replace('  - feature.css', '  - ../outside.css'));
      await sleep(2800);
      assertEquals(navigation.count, before, 'unsafe stylesheet refreshed the browser');
      await lastGood();
      assertEquals((await page.request.get(base + '/journal/field-notes/feature.css')).status(), 200);
      await Deno.writeTextFile(feature, originalFeature);
      await sleep(1200);
      await Deno.symlink(join(directory, 'field-notes/photo.png'), unsafe);
      await sleep(2800);
      await lastGood();
      assertEquals((await page.request.get(base + '/journal/field-notes/unsafe.png')).status(), 404);
      await Deno.remove(unsafe);
      assertEquals(errors, []);
      console.log(
        `PASS: ${engine.name()} canonical listing, normalized dates, native/feature layouts, images/CSS, Markdown-only publish, drafts and failed-reload recovery.`,
      );
    } finally {
      try {
        await Deno.writeTextFile(welcome, original);
        await Deno.writeTextFile(feature, originalFeature);
        if (exists(added)) await Deno.remove(added);
        if (exists(unsafe)) await Deno.remove(unsafe);
        await sleep(1200);
      } finally {
        await browser.close();
      }
    }
  });
}
