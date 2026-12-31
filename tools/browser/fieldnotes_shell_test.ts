import { assertEquals, assertMatch } from '@std/assert';
import { engines, env, launch } from './harness.ts';

// Each phase runs once. The guide driver keeps the server and shell open between them.
const phase = env('ZEV_MEMBER_PHASE');
const base = env('ZEV_TEST_BASE');

Deno.test(`Fieldnotes shell: ${phase}`, async () => {
  const browser = await launch(engines(['chromium'])[0]);
  try {
    const page = await browser.newPage();
    await page.goto(base + '/members');
    if (phase === 'create') {
      for (const [name, active] of [['Nora Reed', 'true'], ['Eli Reed', 'false']]) {
        await page.getByRole('link', { name: 'Create a record' }).click();
        await page.locator('input[name="name"]').fill(name);
        await page.locator('select[name="active"]').selectOption(active);
        await page.getByRole('button', { name: 'Create', exact: true }).click();
        await page.waitForURL(/\/members\/[1-9][0-9]*$/);
        assertMatch(await page.locator('main').innerText(), new RegExp(name));
        await page.getByRole('link', { name: 'Back to records' }).click();
      }
    } else {
      assertEquals(phase, 'edit');
      await page.getByRole('link', { name: 'Nora Reed' }).click();
      const member = page.url();
      await page.getByRole('link', { name: 'Edit', exact: true }).click();
      const active = page.locator('select[name="active"]');
      assertEquals(await active.inputValue(), 'true');
      await active.selectOption('false');
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.waitForURL(member);
    }
  } finally {
    await browser.close();
  }
});
