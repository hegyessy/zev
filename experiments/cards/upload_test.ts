import { assert, assertEquals, base, start } from './lab.ts';
import { engines, launch } from '../../tools/browser/harness.ts';
import { Buffer } from 'node:buffer';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(engine.name() + ' · attach notes without blocking edits', async () => {
    const server = await start();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const peer = await browser.newPage();
      for (const p of [page, peer]) {
        p.setDefaultTimeout(7000);
        const res = await p.goto(base);
        assertEquals(res?.status(), 200);
        await p.locator('[data-zev-state=connected]').waitFor();
      }
      const draft = page.locator('#draft');
      const file = page.getByLabel('Field notes', { exact: true });
      const status = (text: string) => page.locator('#feedback').filter({ hasText: text }).waitFor();
      const pick = async (size = 1048576, value = 97) => {
        await file.setInputFiles({
          name: 'route.txt',
          mimeType: 'text/plain',
          buffer: Buffer.alloc(size, value),
        });
        await page.locator('#send').press('Enter');
      };
      const capture = async (state: string) => {
        const dir = Deno.env.get('CARDS_SHOTS');
        if (!dir || engine.name() !== 'chromium') return;
        for (const width of [1200, 390]) {
          await page.setViewportSize({ width, height: 850 });
          assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
          await page.screenshot({ path: dir + '/' + state + '-' + width + '.png', fullPage: true });
        }
      };
      await draft.fill('Mark the creek crossing');
      await capture('ready');
      let hold = 'chunk';
      let block = Promise.withResolvers<void>();
      let finishes = 0;
      await page.route('**/upload', async (route) => {
        const h = route.request().headers();
        if (h['x-action'] === 'finish') {
          finishes++;
          if (hold === 'interrupt') return route.abort();
          if (hold === 'lose') {
            const response = await route.fetch();
            assertEquals(response.status(), 200);
            return route.abort();
          }
        }
        if (h['x-action'] === hold && (hold !== 'chunk' || h['x-bytes'] === '262144')) {
          await block.promise;
        }
        await route.continue().catch(() => {});
      });
      await pick();
      await status('25% received');
      await server.until({ pending: 1, staged: 1 });
      await peer.fill('#draft', 'Check the upper trail');
      await peer.click('#rename button');
      await page.getByRole('heading', { name: 'Check the upper trail' }).waitFor();
      assertEquals(await draft.inputValue(), 'Mark the creek crossing');
      assertEquals(await page.getByRole('progressbar').evaluate((el: HTMLProgressElement) => el.value), 25);
      assertEquals(await page.locator('#feedback').getAttribute('role'), 'status');
      await capture('progress');
      await page.locator('#cancel').press('Space');
      await status('cancelled');
      block.resolve();
      await server.until({ pending: 0, staged: 0, version: 0 });
      hold = 'finish';
      block = Promise.withResolvers<void>();
      await pick(4194304);
      await status('Checking the file');
      await server.until({ pending: 1, version: 0 });
      block.resolve();
      await status('File attached');
      await peer.getByText('Download · v1').waitFor();
      const original = await peer.locator('#download').getAttribute('data-download');
      assert(original);
      const downloaded = peer.waitForEvent('download');
      await peer.click('#download');
      const saved = await downloaded;
      assertEquals(saved.suggestedFilename(), 'field-notes.txt');
      const bytes = await Deno.readFile(await saved.path());
      assertEquals(bytes.length, 4194304);
      assert(bytes.every((x) => x === 97));
      await capture('complete');
      await pick(0);
      await status('nonempty');
      await pick(300000, 0);
      await status('rejected');
      await capture('rejected');
      await server.until({ pending: 0, staged: 0, version: 1 });
      assertEquals(await draft.inputValue(), 'Mark the creek crossing');
      await peer.close();
      await server.until({ owners: 1 });
      block = Promise.withResolvers<void>();
      await pick();
      await status('Checking the file');
      await server.command('lock');
      await page.getByText('Editing paused').waitFor();
      block.resolve();
      await server.until({ pending: 0, staged: 0, version: 1 });
      await server.command('unlock');
      await page.locator('#file:enabled').waitFor();
      hold = 'chunk';
      block = Promise.withResolvers<void>();
      await pick();
      await status('25% received');
      const before = finishes;
      const old = await page.locator('#card').getAttribute('data-key');
      await server.command('kill');
      await server.until({ pending: 0, staged: 0, version: 1 });
      block.resolve();
      await page.waitForFunction(
        (key) => {
          const next = document.querySelector<HTMLElement>('#card')?.dataset.key;
          return next && next !== key;
        },
        old,
        { timeout: 9000 },
      );
      assertEquals(await file.inputValue(), '');
      assertEquals(await draft.inputValue(), 'Mark the creek crossing');
      assertEquals(finishes, before);
      hold = 'interrupt';
      await pick(8);
      await status('Result unknown');
      await server.until({ pending: 0, staged: 0, version: 1 });
      hold = 'lose';
      await pick(9);
      await status('Result unknown');
      await page.getByText('Download · v2').waitFor();
      await server.until({ pending: 0, staged: 0, version: 2 });
      assertEquals(finishes, before + 2);
      hold = 'chunk';
      block = Promise.withResolvers<void>();
      await pick();
      await status('25% received');
      await page.close();
      block.resolve();
      await server.until({ owners: 0, pending: 0, staged: 0, version: 2 });
      const fresh = await browser.newPage();
      await fresh.goto(base);
      await fresh.locator('[data-zev-state=connected]').waitFor();
      const first = await fresh.locator('#card').getAttribute('data-key');
      await server.command('restart');
      await fresh.waitForFunction(
        (old) => {
          const next = document.querySelector<HTMLElement>('#card')?.dataset.key;
          return next && next !== old;
        },
        first,
        { timeout: 9000 },
      );
      await server.until({ owners: 1, pending: 0, staged: 0, version: 0 });
      await fresh.locator('#file').setInputFiles({
        name: 'new.txt',
        mimeType: 'text/plain',
        buffer: Buffer.from('replacement'),
      });
      await fresh.click('#send');
      await fresh.getByText('File attached · v1').waitFor();
      const stale = await fresh.request.get(base + '/note', {
        headers: { 'x-download': original, 'x-bytes': '0' },
      });
      assertEquals(stale.status(), 409);
    } finally {
      await browser.close();
      await server.stop();
    }
  });
}
