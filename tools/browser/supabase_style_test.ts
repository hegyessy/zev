// Plain account controls must remain usable with new-app Tailwind Preflight.
import { assert, assertEquals } from '@std/assert';
import { engines, env, launch } from './harness.ts';

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Supabase account controls with Tailwind: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    const observations = [];
    try {
      const page = await browser.newPage();
      for (const route of ['/register', '/login']) {
        await page.setViewportSize({ width: 1280, height: 720 });
        await page.goto(env('ZEV_TEST_BASE') + route);
        const styles = await page.evaluate(() => {
          const input = document.querySelector<HTMLInputElement>('input:not([type="hidden"])')!;
          const button = document.querySelector<HTMLButtonElement>('button[type="submit"]')!;
          const link = document.querySelector<HTMLAnchorElement>('main p a')!;
          const control = (el: Element) => {
            const s = getComputedStyle(el);
            return { borderWidth: s.borderTopWidth, borderStyle: s.borderTopStyle };
          };
          return {
            input: control(input),
            button: control(button),
            linkDecoration: getComputedStyle(link).textDecorationLine,
            formPadding: getComputedStyle(document.querySelector('form')!).padding,
          };
        });
        observations.push({ route, ...styles });
        const directory = Deno.env.get('ZEV_STYLE_SCREENSHOTS');
        if (directory) {
          await Deno.mkdir(directory, { recursive: true });
          await page.screenshot({ path: `${directory}/${engine.name()}${route}.png`, fullPage: true });
        }
        for (const [name, control] of Object.entries({ input: styles.input, button: styles.button })) {
          assert(parseFloat(control.borderWidth) > 0, `${route} ${name} has a visible border`);
          assert(control.borderStyle !== 'none', `${route} ${name} border is enabled`);
        }
        assert(styles.linkDecoration.includes('underline'), `${route} ordinary link is recognizable`);
        if (route === '/register') assertEquals(styles.formPadding, '44px');
        await page.setViewportSize({ width: 390, height: 844 });
        assert(
          await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
          `${route} has no sideways scrolling at 390px`,
        );
        if (directory) {
          await page.screenshot({
            path: `${directory}/${engine.name()}${route}-mobile.png`,
            fullPage: true,
          });
        }
        assertEquals(
          await page.locator('input:not([type="hidden"])').first().evaluate((el) => {
            el.classList.add('border-0');
            return getComputedStyle(el).borderTopWidth;
          }),
          '0px',
          'utilities override the default control border',
        );
        assertEquals(
          await page.locator('main p a').first().evaluate((el) => {
            el.classList.add('no-underline');
            return getComputedStyle(el).textDecorationLine;
          }),
          'none',
          'utilities override the default link decoration',
        );
      }
      console.log(JSON.stringify({ engine: engine.name(), observations }));
    } finally {
      await browser.close();
    }
  });
}
