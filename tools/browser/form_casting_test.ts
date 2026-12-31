import { assertEquals, assertMatch, assertStringIncludes } from '@std/assert';
import type { Page } from 'playwright';
import { engines, env, launch, pageErrors } from './harness.ts';

const base = env('ZEV_TEST_BASE');
const collection = Deno.env.get('ZEV_TEST_RESOURCE_PATH') ?? '/members';

async function submit(page: Page, button: string, status: number) {
  const pending = page.waitForResponse((response) => response.request().method() === 'POST');
  await page.getByRole('button', { name: button, exact: true }).click();
  assertEquals((await pending).status(), status);
  await page.waitForLoadState();
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`form casting and redisplay: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const context = await browser.newContext();
      const page = await context.newPage();
      const errors = pageErrors(page);
      await page.goto(base + collection + '/new');
      assertEquals(await page.locator('select[name="active"]').inputValue(), 'false');
      assertEquals(await page.locator('select[name="verified"]').inputValue(), '');

      const name = 'Zoë <b>keeps her text</b> & 東京';
      const invalidChoice = '<img src=x onerror="window.castFailure=1">';
      await page.locator('input[name="name"]').fill(name);
      await page.locator('input[name="age"]').fill('0007');
      await page.locator('select[name="verified"]').selectOption('false');
      await page.locator('select[name="active"]').evaluate((element, value) => {
        (element as HTMLSelectElement).add(new Option(value, value));
      }, invalidChoice);
      await page.locator('select[name="active"]').selectOption(invalidChoice);
      await page.evaluate(() => {
        const input = document.createElement('input');
        Object.assign(input, { type: 'hidden', name: 'owner_id', value: 'untrusted-owner' });
        document.querySelector('main form')!.append(input);
      });
      await submit(page, 'Create', 422);
      assertEquals(await page.locator('input[name="name"]').inputValue(), name);
      assertEquals(await page.locator('input[name="age"]').inputValue(), '0007');
      assertEquals(await page.locator('select[name="active"]').inputValue(), invalidChoice);
      assertEquals(await page.locator('select[name="verified"]').inputValue(), 'false');
      assertEquals(await page.locator('select[name="active"] option:checked').count(), 1);
      assertEquals(await page.locator('input[name="owner_id"]').count(), 0);
      assertEquals(await page.locator('main img, main b').count(), 0);
      assertStringIncludes(await page.locator('main').innerText(), invalidChoice);

      await page.locator('select[name="active"]').selectOption('true');
      await submit(page, 'Create', 303);
      await page.waitForURL((url) =>
        url.pathname.startsWith(collection + '/') &&
        /^[A-F0-9]+$/.test(url.pathname.slice(collection.length + 1))
      );
      const path = new URL(page.url()).pathname;
      assertMatch(await page.locator('main').innerText(), /\b7\b/);
      await page.goto(base + path + '/edit');
      const revision = await page.locator('input[name="revision"]').inputValue();

      const competing = await context.newPage();
      await competing.goto(base + path + '/edit');
      await competing.locator('input[name="name"]').fill('Already saved');
      await submit(competing, 'Save', 303);
      await competing.waitForURL(base + path);
      await competing.close();

      const draft = 'My <em>unsaved</em> change';
      await page.locator('input[name="name"]').fill(draft);
      await page.locator('input[name="age"]').fill('-0009');
      await page.locator('select[name="active"]').selectOption('false');
      await page.locator('select[name="verified"]').selectOption('true');
      await submit(page, 'Save', 409);
      assertEquals(await page.locator('input[name="name"]').inputValue(), draft);
      assertEquals(await page.locator('input[name="age"]').inputValue(), '-0009');
      assertEquals(await page.locator('select[name="active"]').inputValue(), 'false');
      assertEquals(await page.locator('select[name="verified"]').inputValue(), 'true');
      assertEquals(await page.locator('input[name="revision"]').inputValue(), revision);
      assertEquals(await page.locator('main em').count(), 0);
      assertStringIncludes(await (await context.request.get(base + path)).text(), 'Already saved');
      assertEquals(errors, []);

      // Delete with the latest revision; the stale form must never retry its write.
      await page.goto(base + path);
      await submit(page, 'Delete this record', 303);
      await page.waitForURL(base + collection);
      await context.close();
    } finally {
      await browser.close();
    }
  });
}
