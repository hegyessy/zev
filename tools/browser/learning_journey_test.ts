import { assert, assertEquals, assertMatch, assertNotMatch } from '@std/assert';
import { cspViolations, engines, env, launch, navigations, pageErrors, until } from './harness.ts';

const base = env('ZEV_TEST_BASE');
const visuals = Deno.env.get('ZEV_LEARNING_VISUALS');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`cumulative Fieldnotes: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await context.newPage();
    const errors = pageErrors(page);
    const violations = await cspViolations(page);
    try {
      if (visuals && Deno.env.get('ZEV_LEARNING_NATIVE') === '1') {
        await Deno.mkdir(visuals, { recursive: true });
        await page.goto(base + '/teams/gardeners');
        for (const [layout, width] of [['desktop', 1280], ['narrow', 390]] as const) {
          await page.setViewportSize({ width, height: 800 });
          if (engine.name() === 'chromium') {
            await page.screenshot({ path: `${visuals}/native-team-${layout}.png`, fullPage: true });
          }
        }
        assertEquals(errors, []);
        assertEquals(violations, []);
        return;
      }
      await page.goto(base + '/hello/Ada');
      assertMatch(await page.locator('main').innerText(), /Hello, Ada\./);
      await page.goto(base + '/teams/gardeners');
      assertMatch(await page.locator('main').innerText(), /Neighborhood gardeners/);
      assertEquals(await page.locator('.member-card').count(), 2);
      assertEquals(await page.locator('main').count(), 1);
      const header = await page.locator('header').innerHTML();
      const footer = await page.locator('footer').innerHTML();

      await page.goto(base + '/greeting');
      await page.waitForFunction(() =>
        document.querySelector('[data-zev-live]')?.getAttribute('data-zev-state') === 'connected'
      );
      assertEquals(await page.locator('header').innerHTML(), header);
      assertEquals(await page.locator('footer').innerHTML(), footer);
      assertEquals(await page.locator('script[src*="zev-live.js"]').count(), 1);
      const navigation = navigations(page);
      const before = navigation.count;
      await page.getByLabel('Your name').fill('Zoë & friends');
      await until(
        async () => await page.locator('form [role=status]').textContent() === 'Hello, Zoë & friends.',
        'live name',
      );
      assertEquals(navigation.count, before);
      await page.getByLabel('Your name').fill('<img src=x onerror=alert(1)>');
      await until(
        async () => (await page.locator('form [role=status]').textContent())?.includes('<img') || false,
        'escaped live name',
      );
      assertEquals(await page.locator('form [role=status] img').count(), 0);

      await page.goto(base + '/preferences');
      await page.getByLabel('Name', { exact: true }).fill('');
      const invalidPreference = page.waitForResponse((r) => r.request().method() === 'POST');
      await page.getByRole('button', { name: 'Save name', exact: true }).click();
      assertEquals((await invalidPreference).status(), 422);
      assertMatch(await page.locator('main').innerText(), /Enter a name/);
      await page.getByLabel('Name', { exact: true }).fill('Browser gardener');
      await page.getByRole('button', { name: 'Save name', exact: true }).click();
      await page.reload();
      assertEquals(await page.getByLabel('Name', { exact: true }).inputValue(), 'Browser gardener');
      // Execute the exact displayed client code, including session bootstrap.
      const displayed = await Deno.readTextFile(
        new URL('../../docs/site/priv/docs/snippets/sessions_fetch.txt', import.meta.url),
      );
      await page.evaluate((source) => (new Function('return (async () => {' + source + '})()'))(), displayed);
      await page.reload();
      assertEquals(await page.getByLabel('Name', { exact: true }).inputValue(), 'Ada');
      const tab = await context.newPage();
      await tab.goto(base + '/preferences');
      assertEquals(await tab.getByLabel('Name', { exact: true }).inputValue(), 'Ada');
      const privateContext = await browser.newContext();
      try {
        const privatePage = await privateContext.newPage();
        await privatePage.goto(base + '/preferences');
        assertEquals(await privatePage.getByLabel('Name', { exact: true }).inputValue(), '');
        await privatePage.getByLabel('Name', { exact: true }).fill('Sam');
        await privatePage.getByRole('button', { name: 'Save name', exact: true }).click();
        await privatePage.reload();
        assertEquals(await privatePage.getByLabel('Name', { exact: true }).inputValue(), 'Sam');
        await page.reload();
        assertEquals(await page.getByLabel('Name', { exact: true }).inputValue(), 'Ada');
      } finally {
        await privateContext.close();
      }
      const api = await page.evaluate(async () => {
        const { csrf } = await (await fetch('/api/session')).json();
        const missing = await fetch('/api/preferences', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ name: 'Forbidden' }),
        });
        const reset = await fetch('/api/reset', {
          method: 'POST',
          headers: { 'X-CSRF-Token': csrf },
          body: '{}',
        });
        const stale = await fetch('/api/preferences', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': csrf },
          body: JSON.stringify({ name: 'Stale' }),
        });
        return { missing: missing.status, reset: reset.status, stale: stale.status };
      });
      assertEquals(api, { missing: 403, reset: 200, stale: 403 });
      await tab.reload();
      assertEquals(await tab.getByLabel('Name', { exact: true }).inputValue(), '');

      await page.goto(base + '/members/new');
      const forged = await context.request.post(base + '/members', {
        headers: { origin: base },
        form: { name: 'Forged', active: 'true' },
      });
      assertEquals(forged.status(), 403);
      await page.locator('input[name="name"]').fill('Retained invalid member');
      await page.locator('select[name="active"]').evaluate((select) => {
        select.appendChild(new Option('Invalid state', 'invalid'));
      });
      await page.locator('select[name="active"]').selectOption('invalid');
      const invalidMember = page.waitForResponse((r) => r.request().method() === 'POST');
      await page.getByRole('button', { name: 'Create', exact: true }).click();
      assertEquals((await invalidMember).status(), 422);
      assertEquals(await page.locator('input[name="name"]').inputValue(), 'Retained invalid member');
      const memberName = `Browser ${engine.name()} <gardener>`;
      await page.locator('input[name="name"]').fill(memberName);
      await page.locator('select[name="active"]').selectOption('true');
      await page.getByRole('button', { name: 'Create', exact: true }).click();
      await page.waitForURL(/\/members\/[1-9][0-9]*$/);
      const member = page.url();
      assertMatch(await page.locator('main').innerText(), /<gardener>/);
      assertEquals(await page.locator('main gardener').count(), 0);
      await page.getByRole('link', { name: 'Edit', exact: true }).click();
      await tab.goto(member + '/edit');
      const revision = await tab.locator('input[name="revision"]').inputValue();
      await page.locator('input[name="name"]').fill('Saved ' + engine.name());
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.waitForURL(member);
      await tab.locator('input[name="name"]').fill('Unsaved competing name');
      const conflict = tab.waitForResponse((r) => r.request().method() === 'POST');
      await tab.getByRole('button', { name: 'Save', exact: true }).click();
      assertEquals((await conflict).status(), 409);
      assertEquals(await tab.locator('input[name="name"]').inputValue(), 'Unsaved competing name');
      assertEquals(await tab.locator('input[name="revision"]').inputValue(), revision);
      await tab.getByRole('link', { name: 'Open the latest record', exact: true }).click();
      assertMatch(await tab.locator('main').innerText(), new RegExp('Saved ' + engine.name()));
      await page.goto(base + '/members?q=NobodyMatchesThis');
      assertMatch(await page.locator('main').innerText(), /No records yet/);
      await page.goto(base + '/members?q=Saved');
      assertMatch(await page.locator('main').innerText(), /Saved/);

      // A real second generated contribution shares the app's browser and store.
      await page.goto(base + '/books/new');
      await page.locator('input[name="title"]').fill('Garden notebook ' + engine.name());
      await page.getByRole('button', { name: 'Create', exact: true }).click();
      await page.waitForURL(/\/books\/[1-9][0-9]*$/);
      assertMatch(await page.locator('main').innerText(), /Garden notebook/);
      await page.getByRole('link', { name: 'Edit', exact: true }).click();
      await page.locator('input[name="title"]').fill('Second edition ' + engine.name());
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.waitForURL(/\/books\/[1-9][0-9]*$/);
      assertMatch(await page.locator('main').innerText(), /Second edition/);
      await page.goto(member);
      assertMatch(await page.locator('main').innerText(), /Saved/);
      await page.goto(base + '/members/new');
      await page.locator('input[name="name"]').fill('Disposable member');
      await page.getByRole('button', { name: 'Create', exact: true }).click();
      await page.waitForURL(/\/members\/[1-9][0-9]*$/);
      const deleted = page.url();
      await page.getByRole('button', { name: 'Delete this record', exact: true }).click();
      await page.waitForURL(base + '/members');
      assertEquals((await context.request.get(deleted)).status(), 404);
      await page.goto(member);
      assertMatch(await page.locator('main').innerText(), /Saved/);

      await page.goto(base);
      await page.getByRole('button', { name: 'Say hello', exact: true }).click();
      assertEquals(await page.locator('#browser-message').textContent(), 'Hello from your browser!');
      assertEquals(
        await page.locator('.asset-card').evaluate((element) => getComputedStyle(element).borderTopWidth),
        '2px',
      );
      await page.goto(base + '/interactive/' + encodeURIComponent('Ada "><img src=x> & <tag>'));
      await page.getByRole('button', { name: 'Try the page script' }).click();
      await page.getByRole('status').filter({ hasText: 'Ready, Ada' }).waitFor();
      assertEquals(await page.getByRole('status').textContent(), 'Ready, Ada "><img src=x> & <tag>.');
      assertEquals(
        await page.getByRole('status').evaluate((element) => getComputedStyle(element).color),
        'rgb(10, 80, 30)',
      );
      assertEquals(await page.locator('[data-zev-page] img').count(), 0);
      assertEquals(await page.locator('script[type="module"]').count(), 1);
      await page.goto(base + '/hello/Ada');
      assertEquals(await page.locator('script[type="module"]').count(), 0);
      assertEquals(await page.locator('link[href$="/interactive/show.css"]').count(), 0);
      assertNotMatch(await page.locator('main').innerText(), /Ready, Ada/);
      if (visuals && engine.name() === 'chromium') {
        await Deno.mkdir(visuals, { recursive: true });
        for (
          const [name, path] of [['team', '/teams/gardeners'], ['preferences', '/preferences'], [
            'members',
            '/members',
          ]] as const
        ) {
          await page.goto(base + path);
          if (name === 'preferences') {
            await page.getByLabel('Name', { exact: true }).fill('');
            const rejected = page.waitForResponse((r) => r.request().method() === 'POST');
            await page.getByRole('button', { name: 'Save name', exact: true }).click();
            assertEquals((await rejected).status(), 422);
          }
          for (const [layout, width] of [['desktop', 1280], ['narrow', 390]] as const) {
            await page.setViewportSize({ width, height: 800 });
            assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
            await page.screenshot({ path: `${visuals}/branded-${name}-${layout}.png`, fullPage: true });
          }
        }
      }
      assertEquals(errors, []);
      assertEquals(violations, []);
      console.log(
        'PASS: cumulative pages, live region, complete forms, two resources, browser preferences and page assets.',
      );
    } finally {
      await context.close();
      await browser.close();
    }
  });
}
