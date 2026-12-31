import { assertEquals, assertMatch } from '@std/assert';
import { engines, env, join, launch, pageErrors, screenshotsDefault } from './harness.ts';
const base = env('ZEV_TEST_BASE');
const app = env('ZEV_TEST_APP');
const article = join(app, 'priv/views/articles/welcome.md');
const card = join(app, 'priv/views/components/article_card.mustache');
const originalArticle = Deno.readTextFileSync(article);
const originalCard = Deno.readTextFileSync(card);
const screenshots = Deno.env.get('MARKDOWN_SCREENSHOTS') || screenshotsDefault('zev-markdown-review');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`markdown: ${engine.name()}`, async () => {
    await Deno.mkdir(screenshots, { recursive: true });

    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.goto(base + '/blog/welcome');
      assertEquals(await page.title(), 'Welcome to the garden');
      const url = 'https://garden.example/basil';
      assertEquals(await page.getByRole('link', { name: url, exact: true }).getAttribute('href'), url);
      assertMatch((await page.locator('pre code').textContent())!, /\{\{> card\}\}/);
      const visitor = '<img src=x onerror="alert(1)">';
      await page.goto(base + '/featured/' + encodeURIComponent(visitor));
      assertEquals(await page.title(), 'Life in the garden');
      assertEquals(await page.locator('.eyebrow').textContent(), visitor);
      assertEquals(await page.locator('article img').count(), 0);
      assertEquals(await page.locator('article a').getAttribute('href'), url);
      await Deno.writeTextFile(
        article,
        '# Reloaded ' + engine.name() +
          '\n\n&LT;script&GT;bad()&LT;/script&GT;\n\nSee https://garden.example/mint.\n',
      );
      await page.waitForFunction(
        (expected) => document.querySelector('article h1')?.textContent === expected,
        'Reloaded ' + engine.name(),
        { timeout: 15000 },
      );
      assertEquals(await page.locator('article script').count(), 0);
      assertEquals(await page.locator('article a').getAttribute('href'), 'https://garden.example/mint');
      assertMatch((await page.locator('article').textContent())!, /<script>bad\(\)<\/script>/);
      await Deno.writeTextFile(
        card,
        originalCard.replace('<article ', '<article data-proof="' + engine.name() + '" '),
      );
      await page.waitForFunction(
        (expected) => document.querySelector('article')?.dataset.proof === expected,
        engine.name(),
        { timeout: 15000 },
      );
      await Deno.writeTextFile(article, originalArticle);
      await Deno.writeTextFile(card, originalCard);
      await page.waitForFunction(
        () =>
          document.querySelector('article h1')?.textContent === 'Welcome to the garden' &&
          !document.querySelector('article')?.dataset.proof,
        null,
        { timeout: 15000 },
      );
      assertEquals(errors, []);
      await page.screenshot({ path: join(screenshots, engine.name() + '-composition.png'), fullPage: true });
      console.log(
        'PASS: ' + engine.name() + ': metadata, literal examples, safe DOM, Markdown and Mustache reload.',
      );
    } finally {
      try {
        await Deno.writeTextFile(article, originalArticle);
        await Deno.writeTextFile(card, originalCard);
      } finally {
        await browser.close();
      }
    }
  });
}
