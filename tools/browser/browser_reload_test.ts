import { assert, assertEquals } from '@std/assert';
import { cspViolations, engines, env, join, launch, navigations, signal, sleep, until } from './harness.ts';
// Invoked by the Erlang reload driver with a disposable generated app.
const root = env('ZEV_TEST_APP');
const base = env('ZEV_TEST_BASE');
for (const engine of engines(['chromium'])) {
  Deno.test(`browser reload: ${engine.name()}`, async () => {
    const template = join(root, 'priv/views/home.mustache');
    const css = join(root, 'priv/static/site.css');
    const source = join(root, 'src/reload_example_home_page.erl');
    const originals = await Promise.all([template, css, source].map((p) => Deno.readTextFile(p)));
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const navigation = navigations(page);
      const violations = await cspViolations(page);
      const requestRestart = (mode: string) => signal(env('ZEV_BROWSER_RESTART'), mode);
      await page.goto(base);
      assertEquals(await page.locator('script[data-version]').count(), 1);
      const versionUrl = await page.locator('script[data-version]').getAttribute('data-version-url');
      const eventsUrl = await page.locator('script[data-version]').getAttribute('data-events-url');
      assert(eventsUrl);
      assert(eventsUrl.endsWith('/events'));
      const frame = await page.evaluate(async (url) => {
        const controller = new AbortController();
        const response = await fetch(url, {
          headers: { 'Last-Event-ID': 'stale' },
          signal: controller.signal,
        });
        const reader = response.body!.getReader();
        let text = '';
        while (!text.includes('event: reload')) {
          const chunk = await reader.read();
          if (chunk.done) throw new Error('stream ended before initial snapshot');
          text += new TextDecoder().decode(chunk.value);
        }
        controller.abort();
        return text;
      }, eventsUrl);
      assert(frame.includes('event: reload'));
      const before = navigation.count;
      await Deno.writeTextFile(
        template,
        originals[0] +
          '\n<p>Automatic template update</p><form><label>Notes<input name="notes"></label></form>',
      );
      await page.getByText('Automatic template update', { exact: true }).waitFor();
      assert(navigation.count > before);
      const cssBefore = navigation.count;
      await Deno.writeTextFile(css, originals[1] + '\n/* automatic CSS */');
      await until(() => navigation.count > cssBefore, 'CSS edit did not refresh browser');
      await page.waitForLoadState();
      const good = navigation.count;
      await Deno.writeTextFile(template, '{{> missing_partial}}');
      await sleep(2600);
      assertEquals(navigation.count, good, 'failed template refreshed browser');
      assert(await page.getByText('Automatic template update', { exact: true }).isVisible());
      await Deno.writeTextFile(
        template,
        originals[0] + '\n<p>Recovered template</p><form><label>Notes<input name="notes"></label></form>',
      );
      await page.getByText('Recovered template', { exact: true }).waitFor();
      await page.getByLabel('Notes').fill('Keep these unsaved notes');
      const dirty = navigation.count;
      await Deno.writeTextFile(css, originals[1] + '\n/* another CSS edit */');
      await page.getByRole('button', { name: 'Reload page', exact: true }).waitFor();
      assertEquals(navigation.count, dirty, 'dirty form was discarded');
      assertEquals(await page.getByLabel('Notes').inputValue(), 'Keep these unsaved notes');
      await page.getByRole('button', { name: 'Reload page', exact: true }).click();
      await until(() => navigation.count > dirty, 'manual update button did not reload');
      await page.waitForLoadState();
      assertEquals(await page.getByLabel('Notes').inputValue(), '');
      // A POST-rendered page waits for permission and uses GET when accepted.
      await page.evaluate(() => {
        const f = document.createElement('form');
        f.method = 'post';
        f.action = '/';
        document.body.append(f);
        f.submit();
      });
      await page.getByRole('heading', { name: 'Post validation' }).waitFor();
      const post = navigation.count;
      await Deno.writeTextFile(css, originals[1] + '\n/* POST stays put */');
      await page.getByRole('button', { name: 'Reload page', exact: true }).waitFor();
      assertEquals(navigation.count, post, 'POST page was reloaded automatically');
      await page.getByRole('button', { name: 'Reload page', exact: true }).click();
      await page.getByLabel('Notes').waitFor();
      await Deno.writeTextFile(
        source,
        originals[2].replaceAll('Welcome to reload_example', 'Automatic code update'),
      );
      await page.getByRole('heading', { name: 'Automatic code update', exact: true }).waitFor();
      assertEquals(await page.locator('script[data-version]').getAttribute('data-version-url'), versionUrl);
      const compiled = navigation.count;
      await Deno.writeTextFile(source, 'invalid erlang source.\n');
      await sleep(2800);
      assertEquals(navigation.count, compiled, 'failed compilation refreshed browser');
      await Deno.writeTextFile(
        source,
        originals[2].replaceAll('Welcome to reload_example', 'Recovered code update'),
      );
      await page.getByRole('heading', { name: 'Recovered code update', exact: true }).waitFor();
      // A full runtime restart rotates the watcher prefix, but keeps unsaved input.
      await page.getByLabel('Notes').fill('Keep through runtime restart');
      const restartBefore = navigation.count;
      await requestRestart('runtime');
      await page.getByRole('button', { name: 'Reload page', exact: true }).waitFor({ timeout: 45000 });
      assertEquals(navigation.count, restartBefore);
      assertEquals(await page.getByLabel('Notes').inputValue(), 'Keep through runtime restart');
      await page.getByRole('button', { name: 'Reload page', exact: true }).click();
      await page.waitForLoadState();
      await until(
        async () =>
          (await page.locator('script[data-version]').getAttribute('data-events-url')) !== eventsUrl,
        'runtime restart did not recover the new watcher endpoint',
      );
      // Retain and exercise the explicit one-release polling fallback.
      await requestRestart('polling');
      await until(
        async () => (await page.request.get(base)).text().then((t) => t.includes('data-transport="polling"')),
        'polling watcher did not start',
      );
      await page.reload();
      const pollingBefore = navigation.count;
      await Deno.writeTextFile(css, originals[1] + '\n/* polling fallback */');
      await until(() => navigation.count > pollingBefore, 'polling fallback did not update');
      assertEquals(violations, []);
      console.log(
        'Browser reload passed: strict CSP, automatic template/CSS/code updates, failed-build stability, dirty form protection, POST protection and recovery.',
      );
    } finally {
      try {
        await Promise.all([template, css, source].map((p, i) => Deno.writeTextFile(p, originals[i])));
      } finally {
        await browser.close();
      }
    }
  });
}
