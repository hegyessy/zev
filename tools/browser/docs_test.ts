import { assert, assertEquals, assertMatch } from '@std/assert';
import type { Browser, Page } from 'playwright';
import { engines, join, launch, pageErrors, screenshotsDefault } from './harness.ts';
// Inspect all catalog pages at desktop/mobile widths and save review screenshots.
const base = Deno.env.get('ZEV_TEST_BASE') || 'http://127.0.0.1:8080';
const origin = new URL(base).origin;
const prefix = new URL(base).pathname.replace(/\/$/, '');
const staticExport = Deno.env.get('DOCS_STATIC') === '1';
const address = (path: string) => origin + prefix + path + (staticExport ? '/' : '');
const screenshots = Deno.env.get('DOCS_SCREENSHOTS') || screenshotsDefault('zev-docs-review');

async function withoutScripts(browser: Browser) {
  const page = await browser.newPage({ javaScriptEnabled: false, viewport: { width: 320, height: 700 } });
  await page.goto(base);
  assertEquals(await page.getByRole('button', { name: /Search|Copy|Wrap/ }).count(), 0);
  await page.locator('.mobile-toc summary').click();
  await page.getByRole('link', { name: 'Choose a starting point' }).click();
  assertEquals(new URL(page.url()).hash, '#start');
  await page.getByText('Browse documentation', { exact: true }).click();
  const menu = page.locator('.mobile-nav');
  await menu.getByText('Concepts', { exact: true }).click();
  assertEquals(await menu.locator('details[open]').count(), 1);
  await menu.getByRole('link', { name: 'Routing', exact: true }).click();
  await page.waitForURL(address('/docs/routing'));
  assert(await page.locator('pre code').first().isVisible());
  await page.goto(address('/docs/libraries'));
  assert(
    await page.locator('pre').evaluateAll((blocks) =>
      blocks.every((el) => el.hasAttribute('tabindex') || el.scrollWidth <= el.clientWidth)
    ),
  );
  await page.close();
}

async function searchGuides(page: Page) {
  await page.goto(base);
  await page.getByRole('button', { name: 'Search guides' }).click();
  const input = page.getByRole('searchbox');
  await input.fill('Ze’ev plain Erlang');
  assert(await page.getByRole('dialog').getByRole('link', { name: /Overview/ }).isVisible());
  // A section heading and a description can each find a guide by themselves.
  await input.fill('testing troubleshooting');
  assert(await page.getByRole('dialog').getByRole('link', { name: /Development/ }).isVisible());
  await input.fill('passkey');
  assert(await page.getByRole('dialog').getByRole('link', { name: /Sign in/ }).isVisible());
  const routingQueries = [
    'route helpers',
    'zev:get/2',
    'zev:get/3',
    'zev:post/2',
    'zev_web:group/2',
    'path helpers',
    'zev_router:path/2',
    'zev_router:path/3',
    'zev_router:prefix/2',
  ];
  for (const query of routingQueries) {
    await input.fill(query);
    assert(await page.getByRole('dialog').getByRole('link', { name: /Routing/ }).isVisible(), query);
  }
  await input.fill('unmatched search');
  assertEquals(await page.getByRole('status').textContent(), 'No guides found');
  await page.keyboard.press('Escape');
  assertEquals(await page.getByRole('dialog').isVisible(), false);
  await page.keyboard.press('/');
  await page.keyboard.type('sessions');
  await page.keyboard.press('ArrowDown');
  assertEquals(
    await page.locator('dialog a:focus').evaluate((a) => (a as HTMLAnchorElement).href),
    address('/docs/sessions'),
  );
  await page.keyboard.press('Enter');
  await page.waitForURL(address('/docs/sessions'));
  await page.keyboard.press('/');
  for (const query of ['zev_batch', 'zev_presence', 'zev_events:replace/2', 'share updates across tabs']) {
    await input.fill(query);
    assert(await page.getByRole('dialog').getByRole('link', { name: /Live components/ }).isVisible(), query);
  }
  await input.fill('connect two components');
  await page.keyboard.press('Enter');
  await page.waitForURL(address('/docs/live-components'));
}

async function codeExamples(page: Page) {
  // Keep browser checks off the system clipboard.
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', {
      value: { writeText: (text: string) => document.body.dataset.copied = text },
    });
  });
  await page.goto(base);
  await page.setViewportSize({ width: 390, height: 844 });
  assertEquals(await page.getByRole('button', { name: 'Wrap' }).count(), 0);
  await page.goto(address('/docs/routing'));
  const example = page.locator('.code-block').first();
  const pre = example.locator('pre');
  const source = await pre.textContent();
  assert(await pre.evaluate((el) => el.scrollWidth > el.clientWidth));
  const wrap = example.getByRole('button', { name: 'Wrap' });
  await wrap.click();
  assert(await pre.evaluate((el) => el.scrollWidth <= el.clientWidth));
  const top = await pre.evaluate((el) => el.getBoundingClientRect().top);
  const copy = example.getByRole('button', { name: /^(Copy|Copied)$/ });
  await copy.click();
  assertEquals(await page.locator('body').getAttribute('data-copied'), source);
  assertEquals(await pre.evaluate((el) => el.getBoundingClientRect().top), top);
  await wrap.click();
  assert(await pre.evaluate((el) => el.scrollWidth > el.clientWidth));

  // With clipboard permission denied, readers can still copy the selection.
  await page.evaluate(() => {
    navigator.clipboard.writeText = () => Promise.reject(new Error('denied'));
  });
  await copy.click();
  // Chromium trims the trailing newline when it converts a selection to visible text.
  assertEquals(await page.evaluate(() => document.getSelection()?.getRangeAt(0).toString()), source);
}

for (const engine of engines(['chromium'])) {
  Deno.test(`docs: ${engine.name()}`, async () => {
    await Deno.mkdir(screenshots, { recursive: true });
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.goto(base);
      const paths = await page.locator('.desktop-nav nav a').evaluateAll((links) =>
        links.map((a) => new URL((a as HTMLAnchorElement).href).pathname)
      );
      assertEquals(paths.length, new Set(paths).size, 'Every guide has one navigation entry');
      const focus = [
        '',
        '/docs/installation',
        '/docs/getting-started',
        '/docs/fieldnotes-start',
        '/docs/fieldnotes-forms',
        '/docs/development',
        '/docs/local-examples',
        '/docs/erlang-basics',
        '/docs/how-it-works',
        '/docs/adapters',
        '/docs/routing',
        '/docs/live-components',
        '/docs/views',
        '/docs/static-assets',
        '/docs/page-behavior',
        '/docs/asset-manifests',
        '/docs/state',
        '/docs/sessions',
        '/docs/auth',
        '/docs/postgresql',
        '/docs/postgresql-app',
        '/docs/supabase',
        '/docs/supabase-existing',
        '/docs/releases',
        '/docs/docker',
        '/docs/https-deployment',
        '/docs/database-operations',
        '/docs/static-export',
        '/docs/cli',
        '/docs/libraries',
        '/docs/channels',
        '/docs/configuration',
        '/docs/versioning',
        '/docs/glossary',
        '/docs/release-history',
        '/docs/release-alpha-6',
        '/docs/release-alpha-7',
        '/docs/release-alpha-8',
      ];
      for (const viewport of [{ width: 1440, height: 1000 }, { width: 390, height: 844 }]) {
        await page.setViewportSize(viewport);
        await searchGuides(page);
        for (const guide of paths) {
          const response = await page.goto(origin + guide);
          if (response!.status() === 304) {
            // WebKit exposes the revalidation status while rendering the cached document.
            const etag = await response!.headerValue('etag');
            assert(etag, guide + ' revalidation ETag');
            assertEquals(await response!.request().headerValue('if-none-match'), etag, guide);
          } else {
            assertEquals(response!.status(), 200, guide);
          }
          assertEquals(await page.locator('h1').count(), 1, guide);
          assertEquals(
            await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
            true,
            guide,
          );
          const nav = await page.locator('.desktop-nav').isVisible() ? '.desktop-nav' : '.mobile-nav';
          assertEquals(await page.locator(nav + ' a[aria-current="page"]').getAttribute('href'), guide);
          // Open explanations too: hidden code and tables must not widen the page.
          await page.locator('.article-body details').evaluateAll((items) =>
            items.forEach((item) => (item as HTMLDetailsElement).open = true)
          );
          assertEquals(
            await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
            true,
            'expanded ' + guide,
          );
          const headings = await page.locator('.on-this-page a').evaluateAll((items) =>
            items.map((item) => item.getAttribute('href')!.slice(1))
          );
          for (const id of headings) {
            assertEquals(await page.locator('[id="' + id + '"]').count(), 1, guide + '#' + id);
          }
          const invalidCode = await page.locator('pre code').evaluateAll((items) =>
            items.some((item) => item.children.length || !item.textContent.trim())
          );
          assertEquals(invalidCode, false, 'Literal nonempty code: ' + guide);
          const slug = guide.slice(prefix.length).replace(/\/$/, '');
          if (focus.includes(slug)) {
            const name = slug.split('/').pop() || 'overview';
            await page.screenshot({ path: join(screenshots, name + '-' + viewport.width + '-top.png') });
            const diagram = page.locator('.journey').first();
            if (await diagram.count()) {
              await diagram.screenshot({
                path: join(screenshots, name + '-' + viewport.width + '-diagram.png'),
              });
            }
            await page.screenshot({
              path: join(screenshots, name + '-' + viewport.width + '.png'),
              fullPage: true,
            });
          }
        }
      }
      // On macOS, WebKit's full keyboard navigation shortcut includes links.
      await page.goto(address('/docs/state'));
      const fullTab = engine.name() === 'webkit' && Deno.build.os === 'darwin';
      await page.keyboard.press(fullTab ? 'Alt+Tab' : 'Tab');
      assertEquals(await page.locator('.skip-link').evaluate((el) => el === document.activeElement), true);
      await page.keyboard.press('Enter');
      assertEquals(await page.locator('#content').evaluate((el) => el === document.activeElement), true);
      await page.getByText('Browse documentation', { exact: true }).click();
      await page.locator('.mobile-nav').getByRole('link', { name: 'Sessions', exact: true })
        .click();
      await page.waitForURL(address('/docs/sessions'));
      assertEquals(await page.locator('.mobile-nav').getAttribute('open'), null);
      await page.getByText('Use the libraries without the zev bundle', { exact: true }).click();
      assertEquals(
        await page.locator('details.explainer').filter({
          hasText: 'Use the libraries without the zev bundle',
        })
          .getAttribute('open'),
        '',
      );
      if (staticExport) {
        assertEquals(await page.locator('form').count(), 0);
        await page.getByRole('link', { name: 'Try the guides locally', exact: false }).first().click();
        await page.waitForURL(address('/docs/local-examples'));
        await page.reload();
        assertEquals(await page.locator('h1').textContent(), 'Try the guides locally');
        const style = await page.locator('link[rel="stylesheet"]').getAttribute('href');
        const css = await page.request.get(origin + style);
        assertEquals(css.status(), 200);
        assertMatch(await css.text(), /tailwindcss/);
      }
      await codeExamples(page);
      await withoutScripts(browser);
      assertEquals(errors, []);
      console.log(
        `PASS: ${paths.length} guides at desktop/mobile sizes, active/mobile navigation, headings, expanded explanations, tables, diagrams, and literal code. Screenshots: ${screenshots}`,
      );
    } finally {
      await browser.close();
    }
  });
}
