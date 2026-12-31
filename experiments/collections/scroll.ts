// Isolate a browser's own scroll-to-selection behavior. Compare the
// immediate state in the Live event to the state after two paints.
import { assert, assertEquals } from '@std/assert';
import { engines, launch } from '../../tools/browser/harness.ts';
import { isolated, origin, start } from '../commons/lab.ts';
for (const engine of engines(['chromium', 'webkit'])) {
  await isolated(async (dir) => {
    const server = await start(dir);
    try {
      const browser = await launch(engine);
      try {
        const page = await browser.newPage();
        page.setDefaultTimeout(5000);
        await page.goto(origin + '/inbox');
        await page.locator('[data-zev-state=connected]').waitFor();
        for (const id of [51, 52, 53]) {
          const selector = '#draft-' + id;
          await page.fill(selector, 'Draft café 🌊');
          const probe = await page.evaluateHandle(async (selector) => {
            const field = document.querySelector<HTMLInputElement>(selector)!;
            const box = document.getElementById('inbox')!;
            const live = document.querySelector('[data-zev-live]')!;
            field.setSelectionRange(1, 5, 'backward');
            field.scrollIntoView({ block: 'center' });
            await new Promise(requestAnimationFrame);
            await new Promise(requestAnimationFrame);
            const sample = () => [
              box.scrollTop,
              field === document.activeElement,
              field.selectionStart,
              field.selectionEnd,
              field.selectionDirection,
            ];
            const steps = [sample()];
            live.addEventListener('zev:updating', () => steps.push(sample()), { once: true });
            live.addEventListener('zev:updated', () => {
              steps.push(sample());
              requestAnimationFrame(() => {
                steps.push(sample());
                requestAnimationFrame(() => steps.push(sample()));
              });
            }, { once: true });
            return { steps, moveBefore: typeof box.moveBefore === 'function' };
          }, selector);
          const { version } = await server.command('inbox move ' + id);
          await page.locator('#inbox[data-version="' + version + '"]').waitFor();
          await page.waitForFunction(({ steps }) => steps.length === 5, probe);
          const { steps, moveBefore } = await probe.jsonValue();
          assert(Number(steps[0][0]) > 0);
          assertEquals(steps[4][0], steps[0][0]);
          assertEquals(steps[4].slice(1), [true, 1, 5, 'backward']);
          console.log(
            JSON.stringify({
              engine: engine.name(),
              mode: Deno.env.get('COLLECTIONS'),
              id,
              moveBefore,
              scroll: steps.map((s) => s[0]),
            }),
          );
          await probe.dispose();
        }
      } finally {
        await browser.close();
      }
    } finally {
      await server.stop();
    }
  });
}
