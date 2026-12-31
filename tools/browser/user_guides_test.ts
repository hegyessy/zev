import { assertEquals, assertMatch, assertNotMatch } from '@std/assert';
import { engines, env, launch } from './harness.ts';
// Real browser journeys against disposable apps owned by the Erlang guide driver.
const records = env('ZEV_TEST_RECORDS');

for (const engine of engines(['chromium'])) {
  Deno.test(`user guides: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const context = await browser.newContext();
      const page = await context.newPage();
      const tab = await context.newPage();
      await page.goto(records + '/members');
      assertMatch(await page.locator('main').innerText(), /Ada Lovelace/);
      await page.getByRole('link', { name: 'Next', exact: true }).click();
      assertMatch(await page.locator('main').innerText(), /Katherine Johnson/);
      await page.getByRole('link', { name: 'Previous', exact: true }).click();
      assertMatch(await page.locator('main').innerText(), /Ada Lovelace/);
      await page.getByLabel('Search names or email addresses').fill('Hopper');
      await page.getByRole('button', { name: 'Search', exact: true }).click();
      assertMatch(await page.locator('main').innerText(), /Grace Hopper/);
      assertNotMatch(await page.locator('main').innerText(), /Ada Lovelace/);
      await page.getByLabel('Search names or email addresses').fill('nobody');
      await page.getByRole('button', { name: 'Search', exact: true }).click();
      assertMatch(await page.locator('main').innerText(), /No members/);

      await page.goto(records + '/members/1');
      await page.getByLabel('Name', { exact: true }).fill('');
      const invalid = page.waitForResponse((r) => r.request().method() === 'POST');
      await page.getByRole('button', { name: 'Save name', exact: true }).click();
      assertEquals((await invalid).status(), 422);
      assertMatch(await page.locator('main').innerText(), /Enter a name/);
      await tab.goto(records + '/members/1');
      const originalRevision = await tab.locator('input[name="revision"]').inputValue();
      await page.getByLabel('Name', { exact: true }).fill('Browser Saved');
      await page.getByRole('button', { name: 'Save name', exact: true }).click();
      assertEquals(await page.getByLabel('Name', { exact: true }).inputValue(), 'Browser Saved');
      await tab.getByLabel('Name', { exact: true }).fill('Competing browser edit');
      const conflict = tab.waitForResponse((r) => r.request().method() === 'POST');
      await tab.getByRole('button', { name: 'Save name', exact: true }).click();
      assertEquals((await conflict).status(), 409);
      assertEquals(await tab.getByLabel('Name', { exact: true }).inputValue(), 'Competing browser edit');
      assertEquals(await tab.locator('input[name="revision"]').inputValue(), originalRevision);
      await tab.getByRole('link', { name: 'Open the latest profile', exact: true }).click();
      assertEquals(await tab.getByLabel('Name', { exact: true }).inputValue(), 'Browser Saved');
      await context.close();
      console.log(
        'PASS: independent manual-record validation, search, paging, and two-tab conflicts.',
      );
    } finally {
      await browser.close();
    }
  });
}
