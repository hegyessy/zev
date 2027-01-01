import { assertEquals } from '@std/assert';
import { engines, launch } from '../../../tools/browser/harness.ts';
import { fixture } from './edge.ts';

const snippet = (name: string) =>
  Deno.readTextFile(
    new URL('../../../docs/site/priv/docs/snippets/channels_' + name + '.txt', import.meta.url),
  );

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test('tutorial: HTTP move updates a browser in ' + engine.name(), async () => {
    const site = await fixture();
    try {
      const browser = await launch(engine);
      try {
        const page = await browser.newPage({ ignoreHTTPSErrors: true });
        await page.goto(site.origin);
        await page.addScriptTag({ content: await snippet('watch') });
        await page.evaluate(async (token) => {
          const login = await fetch('/login', { method: 'POST', body: token });
          if (!login.ok) throw Error('Login failed');
          document.body.innerHTML = '<output id="column"></output>';
        }, site.token);
        await page.evaluate('void (window.board = watchBoard())');
        const column = page.locator('#column');
        await page.waitForFunction(() => document.querySelector('#column')?.textContent === 'todo');
        // Load the exact standalone helper shown in the tutorial.
        const source = await snippet('move') + '\nexport { moveCard };';
        const { moveCard } = await import('data:text/javascript,' + encodeURIComponent(source));
        const base = site.native.replace('ws:', 'http:');
        const command = { revision: 0, column: 'doing', key: crypto.randomUUID() };
        const board = { revision: 1, column: 'doing' };
        assertEquals(await moveCard(base, site.token, command), { result: 'applied', board });
        await page.waitForFunction(() => document.querySelector('#column')?.textContent === 'doing');
        assertEquals(await column.textContent(), 'doing');
        assertEquals(await moveCard(base, site.token, command), { result: 'replayed', board });
        const states = await page.evaluate(
          'window.board.then(b => { b.stop(); return [b.initial, b.latest()] })',
        );
        assertEquals(await column.textContent(), 'offline');
        assertEquals(states, [{ revision: 0, column: 'todo' }, board]);
      } finally {
        await browser.close();
      }
    } finally {
      await site.close();
    }
  });
}
