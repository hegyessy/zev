import { assert, assertEquals } from '@std/assert';
import type { Page } from 'playwright';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';

const url = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4472') + '/';
const text = Array.from({ length: 40 }, (_, i) => 'Trail marker ' + i).join('\n');

async function select(page: Page, start: number, end = start) {
  await page.locator('#draft').evaluate((el: HTMLTextAreaElement, [a, b]) => {
    el.focus();
    el.setSelectionRange(a, b);
  }, [start, end]);
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(engine.name() + ' · scrolling hides remote cursors without losing presence', async () => {
    const browser = await launch(engine);
    try {
      const [reader, writer] = await Promise.all([browser.newPage(), browser.newPage()]);
      const errors = [reader, writer].map(pageErrors);
      for (const p of [reader, writer]) {
        p.setDefaultTimeout(8000);
        await p.goto(url);
        await p.locator('[data-zev-state="connected"]').waitFor();
      }
      await writer.fill('#draft', text);
      await reader.waitForFunction(
        (value) => document.querySelector<HTMLTextAreaElement>('#draft')!.value === value,
        text,
      );
      const scroll = (bottom: boolean) =>
        reader.locator('#draft').evaluate((el: HTMLTextAreaElement, down) => {
          el.scrollTop = down ? el.scrollHeight : 0;
        }, bottom);
      await scroll(false);
      await select(writer, 0, 5);
      await reader.locator('#marks i').first().waitFor();
      const name = await reader.locator('#marks b').innerText();
      await scroll(true);
      await reader.locator('#marks b, #marks i').first().waitFor({ state: 'detached' });
      assertEquals(await reader.getAttribute('#people', 'data-peers'), '1');
      assert((await reader.innerText('#people')).includes(name));
      await select(writer, text.length);
      await reader.locator('#marks b').waitFor();
      assertEquals(await reader.locator('#marks b').innerText(), name);
      await scroll(false);
      await reader.locator('#marks b').waitFor({ state: 'detached' });
      await scroll(true);
      await reader.locator('#marks b').waitFor();
      assertEquals(errors.flat(), []);
    } finally {
      await browser.close();
    }
  });
}

Deno.test('Chromium · a newly active guest takes priority in a crowded viewport', async () => {
  const browser = await launch(engines(['chromium'])[0]);
  try {
    const reader = await browser.newPage();
    reader.setDefaultTimeout(10000);
    const errors = pageErrors(reader);
    await reader.goto(url);
    await reader.locator('[data-zev-state="connected"]').waitFor();
    await reader.fill('#draft', text);
    await reader.locator('#sync').filter({ hasText: 'Synced' }).waitFor();
    await reader.locator('#draft').evaluate((el: HTMLTextAreaElement) => el.scrollTop = 0);
    const writers = await Promise.all(Array.from({ length: 14 }, async (_, i) => {
      const p = await browser.newPage();
      await p.goto(url);
      await p.locator('[data-zev-state="connected"]').waitFor();
      await select(p, i + 1);
      return { p, name: 'Guest ' + await p.getAttribute('#presence', 'data-guest') };
    }));
    await reader.locator('#people[data-peers="14"]').waitFor();
    const names = await reader.locator('#marks b').allTextContents();
    assertEquals(names.length, 12);
    assertEquals(await reader.locator('#people span').count(), 0);
    const quiet = writers.find(({ name }) => !names.includes(name))!;
    await select(quiet.p, 0, 5);
    await reader.locator('#marks i').first().waitFor();
    assert((await reader.locator('#marks b').allTextContents()).includes(quiet.name));
    assertEquals(await reader.locator('#marks b').count(), 12);
    await reader.locator('#draft').evaluate((el: HTMLTextAreaElement) => el.scrollTop = el.scrollHeight);
    await reader.locator('#marks b, #marks i').first().waitFor({ state: 'detached' });
    await select(quiet.p, text.length);
    await reader.locator('#marks b').waitFor();
    assertEquals(await reader.locator('#marks b').allTextContents(), [quiet.name]);
    assertEquals(await reader.getAttribute('#people', 'data-peers'), '14');
    assertEquals(errors, []);
  } finally {
    await browser.close();
  }
});
