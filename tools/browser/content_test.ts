import { assertEquals, assertMatch, equal } from '@std/assert';
import {
  engines,
  env,
  exists,
  join,
  launch,
  navigations,
  pageErrors,
  screenshotsDefault,
  until,
} from './harness.ts';
const base = env('ZEV_TEST_BASE');
const app = env('ZEV_TEST_APP');
const article = join(app, 'priv/views/articles/welcome-file.md');
const original = Deno.readTextFileSync(article);
const added = join(app, 'priv/views/articles/added.md');
const bundle = join(app, 'priv/views/articles/my-trip/my-trip.md');
const photo1 = join(app, 'priv/views/articles/my-trip/photo-1.png');
const photo2 = join(app, 'priv/views/articles/my-trip/photo-2.png');
const originalBundle = Deno.readTextFileSync(bundle);
const originalPhoto1 = Deno.readFileSync(photo1);
const originalPhoto2 = Deno.readFileSync(photo2);
const screenshots = Deno.env.get('CONTENT_SCREENSHOTS') || screenshotsDefault('zev-content-review');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`content: ${engine.name()}`, async () => {
    await Deno.mkdir(screenshots, { recursive: true });

    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const navigation = navigations(page);
      const errors = pageErrors(page);
      await page.goto(base + '/journal/welcome/');
      assertEquals(await page.title(), 'Welcome to the garden');
      assertMatch((await page.locator('pre code').textContent())!, /\{\{data.name\}\}/);
      const title = '<img src=x onerror=alert(1)>';
      await Deno.writeTextFile(
        article,
        original.replace('title: Welcome to the garden', 'title: "' + title + '"'),
      );
      await page.waitForFunction((expected) => document.title === expected, title, { timeout: 15000 });
      assertEquals(await page.locator('img').count(), 0);
      await page.goto(base + '/journal');
      assertEquals(await page.locator('a[href="/journal/welcome/"]').textContent(), title);
      await Deno.writeTextFile(added, '---\ntitle: Added article\n---\n# Added article\n');
      await page.waitForSelector('a[href="/journal/added/"]', { timeout: 15000 });
      await Deno.writeTextFile(article, original.replace('draft: false', 'draft: true'));
      await page.waitForSelector('a[href="/journal/welcome/"]', { state: 'detached', timeout: 15000 });
      assertEquals((await page.request.get(base + '/journal/welcome/')).status(), 404);
      await Deno.remove(added);
      await page.waitForSelector('a[href="/journal/added/"]', { state: 'detached', timeout: 15000 });
      assertEquals((await page.request.get(base + '/journal/added/')).status(), 404);
      await Deno.writeTextFile(article, original);
      await page.waitForSelector('a[href="/journal/welcome/"]', { timeout: 15000 });
      await page.goto(base + '/journal/welcome/');
      assertEquals(await page.title(), 'Welcome to the garden');
      await page.goto(base + '/journal/my-trip?view=photos');
      assertEquals(new URL(page.url()).pathname, '/journal/my-trip/');
      assertEquals(new URL(page.url()).search, '?view=photos');
      await page.waitForFunction(() =>
        [...document.images].length === 2 &&
        [...document.images].every((image) => image.complete && image.naturalWidth > 0)
      );
      assertEquals(await page.locator('img').first().getAttribute('src'), 'photo-1.png');
      const photoUrl = base + '/journal/my-trip/photo-1.png';
      const served = async () => new Uint8Array(await (await page.request.get(photoUrl)).body());
      assertEquals(await served(), originalPhoto1);
      const beforePhotoReplacement = navigation.count;
      await Deno.writeFile(photo1, originalPhoto2);
      await until(async () => equal(await served(), originalPhoto2), 'replaced image was not served', 15000);
      await until(
        () => navigation.count > beforePhotoReplacement,
        'replaced image did not refresh browser',
        15000,
      );
      await page.waitForLoadState();
      await page.goto(base + '/journal');
      await Deno.writeTextFile(
        bundle,
        originalBundle.replace('title: My trip', 'title: My trip\nslug: mountain-trip'),
      );
      await page.waitForSelector('a[href="/journal/mountain-trip/"]', { timeout: 15000 });
      assertEquals((await page.request.get(base + '/journal/my-trip/photo-1.png')).status(), 404);
      await page.goto(base + '/journal/mountain-trip/');
      await page.waitForFunction(() =>
        [...document.images].every((image) => image.complete && image.naturalWidth > 0)
      );
      const beforePhotoRemoval = navigation.count;
      await Deno.remove(photo2);
      await page.waitForFunction(
        async () => (await fetch('photo-2.png', { cache: 'no-store' })).status === 404,
        null,
        { timeout: 15000 },
      );
      await until(
        () => navigation.count > beforePhotoRemoval,
        'removed image did not refresh browser',
        15000,
      );
      await page.waitForLoadState();
      await page.goto(base + '/journal');
      await Deno.writeTextFile(bundle, originalBundle.replace('draft: false', 'draft: true'));
      await page.waitForSelector('a[href="/journal/mountain-trip/"]', { state: 'detached', timeout: 15000 });
      assertEquals((await page.request.get(base + '/journal/my-trip/photo-1.png')).status(), 404);
      assertEquals((await page.request.get(base + '/journal/mountain-trip/photo-1.png')).status(), 404);
      await Deno.writeFile(photo1, originalPhoto1);
      await Deno.writeFile(photo2, originalPhoto2);
      await Deno.writeTextFile(bundle, originalBundle);
      await page.waitForSelector('a[href="/journal/my-trip/"]', { timeout: 15000 });
      await page.goto(base + '/journal/my-trip/');
      await page.waitForFunction(() =>
        [...document.images].every((image) => image.complete && image.naturalWidth > 0)
      );
      await page.setViewportSize({ width: 390, height: 844 });
      assertEquals(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
      await page.screenshot({ path: join(screenshots, engine.name() + '-article.png'), fullPage: true });
      assertEquals(errors, []);
      console.log(
        'PASS: ' + engine.name() +
          ' relative bundle images, slash redirects, slug overrides, image reload/deletion, drafts, and recovery.',
      );
    } finally {
      try {
        await Deno.writeTextFile(article, original);
        await Deno.writeTextFile(bundle, originalBundle);
        await Deno.writeFile(photo1, originalPhoto1);
        await Deno.writeFile(photo2, originalPhoto2);
        if (exists(added)) await Deno.remove(added);
      } finally {
        await browser.close();
      }
    }
  });
}
