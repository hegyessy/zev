import { assert, assertEquals } from '@std/assert';
import { engines, env, exists, join, launch, signal, until } from './harness.ts';
// Browser assertions; the Erlang driver owns and restarts the application VM.

const base = env('ZEV_TEST_BASE');
const control = env('ZEV_BROWSER_RESTART');
const screenshots = Deno.env.get('DURABLE_SCREENSHOTS');
for (const engine of engines(['chromium'])) {
  Deno.test(`Durable sessions: ${engine.name()}`, async () => {
    async function restart() {
      await signal(control, 'SIGKILL');
      await until(
        () => !exists(control),
        'Erlang driver did not acknowledge the server restart',
        15000,
      );
    }

    const browser = await launch(engine);
    try {
      const context = await browser.newContext();
      const page = await context.newPage();
      await page.goto(base);
      await page.locator('#name').fill('Ada');
      await page.getByRole('button', { name: 'Save name' }).click();
      await page.getByText('Welcome back, Ada.').waitFor();
      await restart();
      await page.reload();
      assertEquals(await page.locator('#name').inputValue(), 'Ada');
      await page.getByText('Welcome back, Ada.').waitFor();
      if (screenshots) {
        await Deno.mkdir(screenshots, { recursive: true });
        await page.screenshot({
          path: join(screenshots, `${engine.name()}-desktop.png`),
          fullPage: true,
        });
        await page.setViewportSize({ width: 390, height: 844 });
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
        await page.screenshot({
          path: join(screenshots, `${engine.name()}-mobile.png`),
          fullPage: true,
        });
      }
      await page.getByRole('button', { name: 'Forget me' }).click();
      await page.getByText('Nothing remembered yet.').waitFor();
      await restart();
      await page.reload();
      assertEquals(await page.locator('#name').inputValue(), '');
      await page.getByText('Nothing remembered yet.').waitFor();
      await context.close();
      console.log(`PASS: ${engine.name()} saved name and Forget me across server crashes.`);
    } finally {
      await browser.close();
    }
  });
}
