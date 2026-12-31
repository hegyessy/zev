import { assertEquals, assertStringIncludes } from '@std/assert';
import { engines, env, launch } from './harness.ts';

const base = env('ZEV_TEST_BASE');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`generated form follows development listener: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const context = await browser.newContext();
      const page = await context.newPage();
      const response = await page.goto(base + '/books/new');
      assertEquals(response?.status(), 200);
      const csrf = await page.locator('input[name="csrf"]').inputValue();
      const cookies = await context.cookies();
      assertEquals(cookies.length, 1);
      assertEquals(cookies[0].secure, false);
      const title = `Listener origin ${engine.name()}`;
      const form = { csrf, title };
      const hostileHeaders: Record<string, string>[] = [
        { origin: 'http://hostile.invalid' },
        { origin: 'http://hostile.invalid', host: 'hostile.invalid' },
        { origin: 'http://hostile.invalid', 'x-forwarded-host': 'hostile.invalid' },
      ];
      for (const headers of hostileHeaders) {
        const rejected = await context.request.post(base + '/books', {
          form,
          headers,
          maxRedirects: 0,
        });
        assertEquals(rejected.status(), 403);
      }
      await page.locator('input[name="title"]').fill(title);
      const submitted = page.waitForResponse((r) => r.request().method() === 'POST');
      await page.getByRole('button', { name: 'Create', exact: true }).click();
      assertEquals((await submitted).status(), 303);
      await page.waitForURL((url) => /^\/books\/[A-F0-9]+$/.test(url.pathname));
      assertStringIncludes(await page.locator('main').innerText(), title);
      await context.close();
    } finally {
      await browser.close();
    }
  });
}
