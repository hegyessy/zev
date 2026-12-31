// Check real serializer output in the appropriate document/fragment contexts.
import { assertEquals } from '@std/assert';
import type { Locator } from 'playwright';
import { engines, env, launch } from './harness.ts';

type Tree = string | { tag: string; attributes: Record<string, string>; children: Tree[] };
const node = (tag: string, children: Tree[] = [], attributes: Record<string, string> = {}): Tree => ({
  tag,
  attributes,
  children,
});

// Preserve every child and attribute so browser repair cannot hide behind text assertions.
function tree(locator: Locator): Promise<Tree> {
  return locator.evaluate((root) => {
    const read = (current: Node): Tree => {
      if (current.nodeType === Node.TEXT_NODE) return current.textContent ?? '';
      const element = current as Element;
      return {
        tag: element.localName,
        attributes: Object.fromEntries(Array.from(element.attributes, (attr) => [attr.name, attr.value])),
        children: Array.from(element.childNodes, read),
      };
    };
    return read(root);
  });
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Erlang HTML tree and browser parsing: ${engine.name()}`, async () => {
    const fixtures = JSON.parse(await Deno.readTextFile(env('ZEV_HTML_FIXTURES')));
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      await page.setContent(fixtures.document);
      assertEquals(
        await tree(page.locator('html')),
        node('html', [
          node('head', [node('title', ['Zoë & 東京'])]),
          node('body', [node('main', [
            node('h1', ['5 < 7 & 9 > 3']),
            node('p', ['&amp;'], { 'data-quote': '"<&' }),
          ])]),
        ], { lang: 'en' }),
      );
      assertEquals(await page.evaluate(() => document.doctype?.name), 'html');

      await page.setContent(fixtures.table);
      assertEquals(
        await tree(page.locator('table')),
        node('table', [
          node('caption', ['Team']),
          node('thead', [node('tr', [node('th', ['Name'])])]),
          node('tbody', [node('tr', [node('td', ['Zoë & 東京'])])]),
        ]),
      );
      const cells = await page.evaluate((html: string) => {
        const parent = document.createElement('tbody');
        parent.innerHTML = html;
        return Array.from(parent.querySelectorAll('tr > td'), (el) => el.textContent);
      }, fixtures.row);
      assertEquals(cells, ['A', 'B']);

      await page.setContent(fixtures.form);
      assertEquals(
        await tree(page.locator('form')),
        node('form', [
          node('label', ['Name'], { for: 'name' }),
          node('input', [], { id: 'name', name: 'name', value: '"<&', required: '' }),
          node('input', [], { type: 'checkbox', disabled: '' }),
          node('select', [node('option', ['Member'], { selected: '' })]),
          node('button', ['Save'], { type: 'submit' }),
        ], { action: '/notes', method: 'get' }),
      );
      assertEquals(await page.locator('#name').inputValue(), '"<&');
      assertEquals(await page.locator('#name').getAttribute('required'), '');
      assertEquals(await page.locator('[type=checkbox]').isChecked(), false);
      assertEquals(await page.locator('[type=checkbox]').isDisabled(), true);
      assertEquals(await page.locator('select').inputValue(), 'Member');
      assertEquals(await page.locator('label').getAttribute('for'), 'name');

      await page.setContent(fixtures.states);
      const buttons = page.getByRole('button', { name: 'Details', exact: true });
      assertEquals(
        await tree(buttons.nth(0)),
        node('button', ['Details'], {
          type: 'button',
          class: 'button',
          'aria-expanded': 'false',
          'aria-controls': 'details',
        }),
      );
      assertEquals(
        await tree(buttons.nth(1)),
        node('button', ['Details'], {
          type: 'button',
          class: 'button is-expanded',
          disabled: '',
          'aria-expanded': 'true',
          'aria-controls': 'details',
          'aria-describedby': 'help',
        }),
      );
      assertEquals(await buttons.nth(0).isDisabled(), false);
      assertEquals(await buttons.nth(1).isDisabled(), true);

      await page.setContent(fixtures.raw_text);
      assertEquals(await page.locator('script').textContent(), 'globalThis.htmlFixture = 1 < 2 && 3 > 2;');
      assertEquals(await page.locator('style').textContent(), 'main > p { color: red; }');
      assertEquals(await page.locator('title').textContent(), 'A < B & C');
      assertEquals(await page.locator('iframe').textContent(), 'A < B & C');

      await page.setContent(fixtures.newlines);
      assertEquals(await page.locator('pre').textContent(), '\nLine\nTwo');
      assertEquals(await page.locator('textarea').inputValue(), '\nA < B & C');
      assertEquals(await page.locator('listing').textContent(), '\nCode');

      await page.setContent(fixtures.composition);
      assertEquals(await page.locator('dl > *').allTextContents(), [
        'Alice',
        'Builder',
        'Bob',
        'Writer',
        'Guest',
        'Visitor',
      ]);
      assertEquals(
        await page.locator('dl').evaluate((el) => Array.from(el.children, (child) => child.localName)),
        ['dt', 'dd', 'dt', 'dd', 'dt', 'dd'],
      );

      await page.goto(`${env('ZEV_TEST_BASE')}/notes`);
      assertEquals(await page.locator('html').count(), 1);
      assertEquals(await page.locator('form').count(), 1);
      assertEquals(await page.locator('.p-6').first().evaluate((el) => getComputedStyle(el).padding), '24px');
      await page.locator('#search').fill('Water');
      await page.getByRole('button', { name: 'Search', exact: true }).click();
      assertEquals(await page.locator('article h3').allTextContents(), ['Water seedlings']);
      await page.locator('#search').fill('absent');
      await page.getByRole('button', { name: 'Search', exact: true }).click();
      assertEquals(await page.locator('h1').textContent(), 'No matching notes');
      assertEquals(await page.locator('article').count(), 0);
      await page.goto(`${env('ZEV_TEST_BASE')}/notes/mustache`);
      assertEquals(await page.locator('html').count(), 1);
      assertEquals(await page.locator('form').count(), 1);
    } finally {
      await browser.close();
    }
  });
}
