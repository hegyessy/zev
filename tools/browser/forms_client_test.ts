import { assertEquals } from '@std/assert';
import { engines, launch } from './harness.ts';

const script = await Deno.readTextFile(new URL('../../apps/zev_web/priv/zev-forms.js', import.meta.url));

function form(revision: string, message: string) {
  return `<form id="draft" method="post" action="/save" data-zev-submit="inline">
    <input name="title" value="original">
    <input type="hidden" name="revision" data-zev-revision value="${revision}">
    <output id="notice">${message}</output><button>Save</button></form>`;
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Ordinary forms preserve drafts and require a save acknowledgement in ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      page.setDefaultTimeout(5000);
      await page.route('https://forms.test/', (route) =>
        route.fulfill({
          contentType: 'text/html',
          body: form('1', '') +
            '<form id="password" method="post" data-zev-submit="inline">' +
            '<input type="password"><output id="status"></output></form>',
        }));
      const requests: string[] = [];
      await page.route('https://forms.test/save', (route) => {
        const request = route.request();
        requests.push([request.method(), request.headers()['zev-form'], request.postData()].join(' '));
        const first = requests.length === 1;
        return route.fulfill({
          contentType: 'text/html',
          headers: first ? { 'zev-form': 'saved' } : {},
          body: form(first ? '2' : '3', '<b>Saved</b>'),
        });
      });
      await page.goto('https://forms.test/');
      await page.addScriptTag({ content: script });
      assertEquals(await page.locator('form[data-zev-enhanced]').count(), 1);
      assertEquals(await page.locator('#password').getAttribute('data-zev-enhanced'), null);
      await page.locator('[name=title]').fill('my draft');
      await page.getByText('Save', { exact: true }).click();
      await page.locator('#notice').filter({ hasText: 'Saved' }).waitFor();
      assertEquals(await page.locator('#notice b').count(), 0);
      assertEquals(await page.inputValue('[name=revision]'), '2');
      await page.locator('button').click();
      await page.locator('#notice').filter({ hasText: 'Save unconfirmed' }).waitFor();
      assertEquals(await page.inputValue('[name=revision]'), '2');
      assertEquals(await page.inputValue('[name=title]'), 'my draft');
      assertEquals(requests, ['POST save title=my+draft&revision=1', 'POST save title=my+draft&revision=2']);
    } finally {
      await browser.close();
    }
  });
}
