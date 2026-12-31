import { assert, assertEquals, assertStringIncludes } from '@std/assert';
import { cspViolations, engines, env, launch, pageErrors, signal, until } from './harness.ts';
import type { Page } from 'playwright';

const base = env('ZEV_TEST_BASE');
const control = Deno.env.get('ZEV_LIVE_CONTROL');
async function command(op: string): Promise<Record<string, unknown>> {
  assert(control);
  const id = crypto.randomUUID();
  await signal(control, JSON.stringify({ id, op }));
  let result = {};
  await until(async () => {
    try {
      const reply = JSON.parse(await Deno.readTextFile(`${control}.reply`));
      if (reply.id !== id) return false;
      result = reply.result;
      return true;
    } catch {
      return false;
    }
  }, `driver command ${op}`);
  return result;
}
async function ready(page: Page) {
  await page.waitForFunction(() =>
    [...document.querySelectorAll('[data-zev-live]')].length === 2 &&
    [...document.querySelectorAll('[data-zev-live]')].every((root) =>
      root.getAttribute('data-zev-state') === 'connected'
    )
  );
}
async function signIn(page: Page, profile: string) {
  await page.goto(base);
  await page.getByRole('button', { name: `Continue as ${profile}` }).click();
  await ready(page);
}
async function saved(page: Page, name: string) {
  await until(async () => await page.locator('#saved-name').textContent() === name, `saved name ${name}`);
}
for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`${engine.name()}: canonical live editor preserves drafts and recovers without replaying saves`, async () => {
    if (control) await command('reset');
    const browser = await launch(engine);
    const a = await browser.newContext(), b = await browser.newContext();
    const alice = await a.newPage(), bob = await b.newPage();
    const errors = [pageErrors(alice), pageErrors(bob)];
    const violations = [await cspViolations(alice), await cspViolations(bob)];
    try {
      await signIn(alice, 'Alice');
      await signIn(bob, 'Bob');
      const token = await alice.locator('[data-zev-region="editor"]').getAttribute('data-zev-csrf');
      const connectBody = JSON.stringify({
        op: 'connect',
        document: crypto.randomUUID(),
        regions: ['editor', 'summary'],
      });
      const rejected = await a.request.post(`${base}/member`, {
        headers: { origin: base, 'content-type': 'application/json', 'x-zev-live': 'components' },
        data: connectBody,
      });
      assertEquals(rejected.status(), 403);
      const wrongOrigin = await a.request.post(`${base}/member`, {
        headers: {
          origin: 'https://evil.example',
          'content-type': 'application/json',
          'x-csrf-token': token!,
          'x-zev-live': 'components',
        },
        data: connectBody,
      });
      assertEquals(wrongOrigin.status(), 403);
      await alice.locator('#name').fill('Alice draft');
      await alice.locator('#team').fill('Unfocused draft');
      await alice.locator('#name').focus();
      await alice.locator('#name').evaluate((node) => {
        (node as HTMLInputElement).setSelectionRange(2, 7, 'backward');
        (globalThis as unknown as { savedInput: Element }).savedInput = node;
      });
      await bob.locator('#name').fill('Bob saved');
      await bob.locator('#team').fill('Bob team');
      await bob.locator('#save-member').click();
      await saved(alice, 'Bob saved');
      assertEquals(await alice.locator('#name').inputValue(), 'Alice draft');
      assertEquals(await alice.locator('#team').inputValue(), 'Unfocused draft');
      assertEquals(
        await alice.locator('#name').evaluate((node) => {
          const input = node as HTMLInputElement;
          return [
            document.activeElement === node,
            input.selectionStart,
            input.selectionEnd,
            input.selectionDirection,
            (globalThis as unknown as { savedInput: Element }).savedInput === node,
          ];
        }),
        [true, 2, 7, 'backward', true],
      );
      // Save carries current values; no wait for the validation round-trip.
      await alice.locator('#name').fill('Last commit');
      await alice.locator('#save-member').click();
      await saved(bob, 'Last commit');
      await alice.locator('#name').fill('');
      await alice.locator('#save-member').click();
      await until(async () => (await alice.locator('#name-error').textContent()) !== '', 'validation error');
      assertEquals(await alice.locator('#saved-name').textContent(), 'Last commit');
      await alice.locator('#name').fill('<img src=x onerror=alert(1)>');
      await alice.locator('#save-member').click();
      await saved(bob, '<img src=x onerror=alert(1)>');
      assertEquals(await bob.locator('#saved-name img').count(), 0);
      if (control) {
        await alice.locator('#name').fill('Recovery draft');
        await alice.locator('#team').fill('Recovery team');
        const before = await command('stats');
        // Only the saved summaries subscribe. Killing both must leave each
        // editor on its original connection with its draft untouched.
        await alice.evaluate(() => {
          document.querySelectorAll<HTMLElement>('[data-zev-live]').forEach((root) => {
            root.addEventListener('zev:connected', () => root.dataset.remounted = 'yes');
          });
        });
        await command('crash');
        await alice.locator('[data-zev-region="summary"][data-remounted="yes"]').waitFor();
        await until(async () => (await command('stats')).subscribers === 2, 'summaries remounted');
        assertEquals(await alice.locator('[data-zev-region="editor"]').getAttribute('data-remounted'), null);
        await ready(alice);
        assertEquals(await alice.locator('#name').inputValue(), 'Recovery draft');
        assertEquals(await alice.locator('#team').inputValue(), 'Recovery team');
        assertEquals((await command('stats')).saves, before.saves);
        await a.setOffline(true);
        await alice.locator('#name').fill('Offline draft');
        await a.setOffline(false);
        await ready(alice);
        assertEquals(await alice.locator('#name').inputValue(), 'Offline draft');
        assertEquals((await command('stats')).saves, before.saves);
        // Permission loss removes protected content, even with a dirty form.
        await command('revoke-alice');
        await until(async () => await alice.locator('#member-editor').count() === 0, 'private root cleared');
        assertStringIncludes(await alice.locator('[data-zev-region="editor"]').textContent() || '', 'Access');
        assertEquals(await bob.locator('#member-editor').count(), 1);
      }
      await bob.getByRole('link', { name: 'Leave the editor' }).click();
      if (control) {
        await until(async () => (await command('stats')).subscribers === 0, 'navigation releases workers');
      }
      await bob.goBack();
      await ready(bob);
      await bob.locator('#name').fill('Draft before logout');
      const logoutTab = await b.newPage();
      await logoutTab.goto(base);
      await logoutTab.getByRole('button', { name: 'Sign out' }).click();
      await until(async () => await bob.locator('#member-editor').count() === 0, 'logout clears another tab');
      if (control) {
        await until(async () => (await command('stats')).subscribers === 0, 'logout releases workers');
      }
      await logoutTab.close();
      assertEquals(errors.flat(), []);
      assertEquals(violations.flat(), []);
    } finally {
      await browser.close();
    }
  });
}
