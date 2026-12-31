// Interpose only between the lab's SSE parser and the regular Live dispatcher.
// Force a real remount on a broken baseline and verify the next write as well.
import { assertEquals } from '@std/assert';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';
import { isolated, origin, start } from '../commons/lab.ts';

declare global {
  var damage: string;
  var injected: number;
  var intercept: (value: string) => string[];
}

for (const engine of engines(['chromium', 'webkit'])) {
  const browser = await launch(engine);
  try {
    await isolated(async (dir) => {
      const server = await start(dir);
      try {
        const mode = Deno.env.get('COLLECTIONS');
        const cases = ['drop', 'duplicate', 'missing', 'replay', 'mutated', 'detached'];
        for (const which of cases) {
          const page = await browser.newPage();
          try {
            page.setDefaultTimeout(8000);
            const errors = pageErrors(page);
            let remounts = 0;
            page.on('request', (r) => {
              if (r.postData()?.includes('"op":"remount"')) remounts++;
            });
            await page.addInitScript(() => {
              globalThis.injected = 0;
              let previous = '';
              globalThis.intercept = (text: string) => {
                const frame = JSON.parse(text);
                const region = frame.regions.main;
                if (!region?.parts) return [text];
                const fault = globalThis.damage;
                const stale = previous;
                previous = text;
                if (!fault) return [text];
                globalThis.damage = '';
                globalThis.injected++;
                if (fault === 'drop') return [];
                if (fault === 'replay') return [text, stale];
                const span = region.parts.find(Array.isArray);
                if (fault === 'duplicate') {
                  // Keep the expected length consistent so overlap is the only fault.
                  region.parts.push(span);
                  region.units += span[1];
                }
                if (fault === 'missing') span[0] = Number.MAX_SAFE_INTEGER;
                if (fault === 'detached') document.getElementById('row-40')!.remove();
                if (fault === 'mutated') {
                  document.querySelector('#row-40 span')!.textContent = 'Edited locally';
                }
                return [JSON.stringify(frame)];
              };
            });
            await page.goto(origin + '/inbox');
            await page.locator('[data-zev-state=connected]').waitFor();
            const advance = async (id: number, wait = true) => {
              const { version } = await server.command('inbox move ' + id);
              if (wait) await page.locator('#inbox[data-version="' + version + '"]').waitFor();
            };
            await advance(90);
            await page.fill('#draft-12', 'unsaved');
            await page.evaluate((fault) => globalThis.damage = fault, which);
            await advance(80, which !== 'drop');
            if (which === 'drop') await page.waitForFunction(() => globalThis.injected === 1);
            await advance(70);
            assertEquals(await page.evaluate(() => globalThis.injected), 1);
            assertEquals(remounts, ['replay', 'mutated', 'detached'].includes(which) ? 0 : 1);
            assertEquals(await page.inputValue('#draft-12'), 'unsaved');
            const match = await page.evaluate(async () => {
              const res = await fetch(location.href);
              const server = new DOMParser().parseFromString(await res.text(), 'text/html');
              const visible = (doc: Document) =>
                Array.from(
                  doc.querySelectorAll('#inbox article'),
                  (row) => [row.id, (row as HTMLElement).dataset.rev, row.textContent],
                );
              return res.ok && JSON.stringify(visible(document)) === JSON.stringify(visible(server));
            });
            // A complete morph repairs third-party changes even on unchanged rows.
            assertEquals(match, true);
            // Let a controller edit text and a property on unchanged rows.
            // The next server render must repair both without a remount.
            await page.evaluate(() => {
              document.querySelector('[data-zev-live]')!.addEventListener('zev:updating', (e) => {
                const fragment: DocumentFragment = (e as CustomEvent).detail.fragment;
                fragment.querySelector('#row-42 span')!.textContent = 'Controller';
                fragment.querySelector<HTMLInputElement>('#draft-43')!.value = 'Controller';
              }, { once: true });
            });
            await advance(60);
            assertEquals(await page.textContent('#row-42 span'), 'Controller');
            assertEquals(await page.inputValue('#draft-43'), 'Controller');
            await advance(50);
            assertEquals(await page.textContent('#row-42 span'), 'Internal 42');
            assertEquals(await page.inputValue('#draft-43'), '');
            assertEquals(errors, []);
            console.log(JSON.stringify({ mode, engine: engine.name(), which, remounts, match }));
          } finally {
            await page.close();
          }
        }
      } finally {
        await server.stop();
      }
    });
  } finally {
    await browser.close();
  }
}
