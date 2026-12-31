// Actual generated-app CSS, including precedence over existing handwritten CSS.
import { assert, assertEquals } from '@std/assert';
import { engines, env, launch } from './harness.ts';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Tailwind classes style the generated page: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      await page.goto(env('ZEV_TEST_BASE'));
      if (!Deno.env.has('ZEV_TEST_PREFLIGHT')) {
        assertEquals(await page.locator('article').evaluate((el) => getComputedStyle(el).padding), '24px');
        assertEquals(await page.locator('h1').evaluate((el) => getComputedStyle(el).fontSize), '30px');
        assert(
          await page.locator('article span').evaluate((el) =>
            parseFloat(getComputedStyle(el).borderRadius) > 10000
          ),
        );
      }
      const reset = Deno.env.get('ZEV_TEST_PREFLIGHT') !== 'false';
      const styles = await page.evaluate(() => {
        const probe = document.createElement('div');
        probe.innerHTML = '<h2>Plain heading</h2><ul><li>Plain list</li></ul><img alt="Probe">';
        document.body.append(probe);
        const heading = getComputedStyle(probe.querySelector('h2')!);
        const list = getComputedStyle(probe.querySelector('ul')!);
        const image = getComputedStyle(probe.querySelector('img')!);
        const result = {
          headingSize: heading.fontSize,
          headingWeight: heading.fontWeight,
          headingHasMargin: parseFloat(heading.marginTop) > 0,
          listStyle: list.listStyleType,
          imageDisplay: image.display,
          imageMaxWidth: image.maxWidth,
        };
        probe.remove();
        return result;
      });
      assertEquals(
        styles,
        reset
          ? {
            headingSize: '16px',
            headingWeight: '400',
            headingHasMargin: false,
            listStyle: 'none',
            imageDisplay: 'block',
            imageMaxWidth: '100%',
          }
          : {
            headingSize: '24px',
            headingWeight: '700',
            headingHasMargin: true,
            listStyle: 'disc',
            imageDisplay: 'inline',
            imageMaxWidth: 'none',
          },
      );
      await page.setViewportSize({ width: 390, height: 844 });
      assert(
        await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
        'no sideways scrolling at 390px',
      );
    } finally {
      await browser.close();
    }
  });
}
