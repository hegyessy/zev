import { assert, assertEquals, assertNotEquals } from '@std/assert';
import { engines, env, join, launch, navigations, sleep } from './harness.ts';

const root = env('ZEV_TEST_APP');
const base = env('ZEV_TEST_BASE');
const source = join(root, 'assets/card.css');
const output = join(root, 'priv/static/built/cards.css');
const selector = '.reading-card';
const text = (result: Deno.CommandOutput) =>
  new TextDecoder().decode(result.stdout) + new TextDecoder().decode(result.stderr);
const build = () =>
  new Deno.Command(Deno.execPath(), {
    args: ['task', '--frozen', 'assets'],
    cwd: root,
    stdout: 'piped',
    stderr: 'piped',
  }).output();

for (const engine of engines(['chromium'])) {
  Deno.test(`asset processing ${engine.name()}`, async () => {
    const original = await Deno.readTextFile(source);
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const navigation = navigations(page);
      await page.goto(base);
      const color = () => page.locator(selector).evaluate((el) => getComputedStyle(el).borderLeftColor);
      const waitForColor = (rgb: string) =>
        page.waitForFunction(
          ({ selector, rgb }) => getComputedStyle(document.querySelector(selector)!).borderLeftColor === rgb,
          { selector, rgb },
        );
      assertEquals(await color(), 'rgb(57, 115, 98)');
      const image = await page.locator(selector).evaluate((el) => getComputedStyle(el).backgroundImage);
      assert(image.includes('/static/images/notebook.svg'));
      assertEquals((await page.request.get(image.slice(5, -2))).status(), 200);
      const beforeSource = navigation.count;
      await Deno.writeTextFile(source, original.replace('#397362', '#6b3e75'));
      await sleep(1200);
      assertEquals(navigation.count, beforeSource, 'Private CSS input refreshed the browser');
      assertEquals(await color(), 'rgb(57, 115, 98)');
      const good = await build();
      assertEquals(good.code, 0, text(good));
      await waitForColor('rgb(107, 62, 117)');
      await page.waitForLoadState('load');
      const lastGood = await Deno.readTextFile(output);
      const beforeFailure = navigation.count;
      await Deno.writeTextFile(source, '@import "./missing.css";');
      const failed = await build();
      assertNotEquals(failed.code, 0);
      assert(text(failed).includes('Asset build failed:'));
      await sleep(1200);
      assertEquals(await Deno.readTextFile(output), lastGood);
      assertEquals(navigation.count, beforeFailure, 'Failed processor refreshed the browser');
      assertEquals(await color(), 'rgb(107, 62, 117)');
      await Deno.writeTextFile(source, original);
      const recovered = await build();
      assertEquals(recovered.code, 0, text(recovered));
      await waitForColor('rgb(57, 115, 98)');
      await page.waitForLoadState('load');
      console.log(
        'PASS: CSS recipe in browser, relative image, successful refresh, failure stability, and recovery.',
      );
    } finally {
      try {
        await Deno.writeTextFile(source, original);
      } finally {
        await browser.close();
      }
    }
  });
}
