import { assert, assertEquals, assertStringIncludes } from '@std/assert';
import { cspViolations, engines, env, launch, navigations, pageErrors, until } from './harness.ts';

const base = env('ZEV_TEST_BASE');
const visuals = Deno.env.get('ZEV_LIVE_VISUALS');

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`${engine.name()}: generated greeting retains the ordinary site's layout, assets and browser protection`, async () => {
    const browser = await launch(engine);
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await context.newPage();
    const errors = pageErrors(page), violations = await cspViolations(page);
    const navigation = navigations(page);
    try {
      await page.goto(base);
      assertEquals(await page.locator('header a').textContent(), 'live_greeting');
      assertEquals(await page.locator('footer').textContent(), 'Existing greeting site footer');
      const homeHeader = await page.locator('header').innerHTML();
      const css = await page.locator('link[rel="stylesheet"]').getAttribute('href');
      assert(css?.startsWith('/assets/'), 'the existing static prefix is retained');
      assertEquals((await context.request.get(`${base}${css}`)).status(), 200);

      const response = await page.goto(`${base}/greeting`);
      assertEquals(response?.status(), 200);
      await page.waitForFunction(() =>
        document.querySelector('[data-zev-live]')?.getAttribute('data-zev-state') === 'connected'
      );
      assertEquals(await page.locator('header').innerHTML(), homeHeader);
      assertEquals(await page.locator('footer').textContent(), 'Existing greeting site footer');
      assertEquals(await page.locator('link[rel="stylesheet"]').getAttribute('href'), css);
      const scripts = page.locator('script[src*="zev-live.js"]');
      assertEquals(await scripts.count(), 1);
      assert(await scripts.evaluate((script) => (script as HTMLScriptElement).defer));
      assertStringIncludes(await scripts.getAttribute('src') || '', '/assets/zev-live.js');
      assertEquals(await page.locator('form [role=status]').textContent(), 'Hello, stranger.');

      const token = await page.locator('[data-zev-live]').getAttribute('data-zev-csrf');
      assert(token);
      const rejectedHeaders: Record<string, string>[] = [
        { origin: base, 'content-type': 'application/json' },
        { origin: 'https://evil.example', 'content-type': 'application/json', 'x-csrf-token': token },
      ];
      for (const headers of rejectedHeaders) {
        const rejected = await context.request.post(`${base}/greeting`, {
          headers: { ...headers, 'x-zev-live': 'components' },
          data: JSON.stringify({ op: 'connect', document: crypto.randomUUID(), regions: ['main'] }),
        });
        assertEquals(rejected.status(), 403);
      }
      const beforeTyping = navigation.count;
      await page.getByLabel('Your name').fill('Zoë & friends');
      await until(
        async () => await page.locator('form [role=status]').textContent() === 'Hello, Zoë & friends.',
        'live typing',
      );
      assertEquals(navigation.count, beforeTyping);
      await page.getByLabel('Your name').fill('<img src=x onerror=alert(1)>');
      await until(
        async () => (await page.locator('form [role=status]').textContent())?.includes('<img') || false,
        'escaped greeting',
      );
      assertEquals(await page.locator('form [role=status] img').count(), 0);
      await page.getByLabel('Your name').fill('Maya');
      await until(
        async () => await page.locator('form [role=status]').textContent() === 'Hello, Maya.',
        'entered screenshot state',
      );

      const capture = async (name: string) => {
        if (!visuals || engine.name() !== 'chromium') return;
        await Deno.mkdir(visuals, { recursive: true });
        if (name !== 'native') await page.addStyleTag({ url: `${base}/assets/branded.css` });
        for (const [layout, width] of [['desktop', 1280], ['narrow', 390]] as const) {
          await page.setViewportSize({ width, height: 800 });
          assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
          await page.screenshot({ path: `${visuals}/${name}-${layout}.png`, fullPage: true });
        }
      };
      await capture('native');
      await capture('branded');
      // The same greeting on a normal, parameterized GET page. Its heading,
      // surrounding layout and navigation survive a component event.
      await page.goto(`${base}/hello/Ada`);
      const greeting = page.locator('[data-zev-live][data-zev-state="connected"]');
      await greeting.waitFor();
      assertEquals(await page.locator('h1').textContent(), 'Hello, Ada.');
      assertEquals(await page.locator('header').innerHTML(), homeHeader);
      assertEquals(await scripts.count(), 1);
      const beforeEvent = navigation.count;
      await greeting.getByLabel('Your name').fill('Lin');
      await until(
        async () => await greeting.locator('form [role=status]').textContent() === 'Hello, Lin.',
        'live slot',
      );
      assertEquals(await page.locator('h1').textContent(), 'Hello, Ada.');
      assertEquals(navigation.count, beforeEvent);
      await capture('existing');

      // The same generated module can be placed twice without editing the
      // example or letting the browser associate a label with the other form.
      await page.goto(`${base}/twice`);
      await until(async () => await greeting.count() === 2, 'both greetings connected');
      assertEquals(await scripts.count(), 1);
      const ids = await page.locator('[id]').evaluateAll((nodes) => nodes.map(({ id }) => id));
      assertEquals(new Set(ids).size, ids.length);
      const previews: string[] = [];
      page.on('request', (request) => {
        if (request.headers()['x-zev-live'] !== 'components') return;
        const data = request.postDataJSON();
        if (data.op === 'event') previews.push(data.region);
      });
      const [first, second] = await greeting.all();
      await first.getByLabel('Your name').fill('Eve');
      await first.getByText('Hello, Eve.').waitFor();
      await second.getByLabel('Your name').fill('Ada');
      await second.getByText('Hello, Ada.').waitFor();
      assertEquals(previews, ['first', 'second'], 'changing focus does not repeat the first preview');
      assertEquals(await first.getByLabel('Your name').inputValue(), 'Eve');
      assertEquals(await second.getByLabel('Your name').inputValue(), 'Ada');
      await capture('twice');

      await page.goto(`${base}/search`);
      await greeting.waitFor();
      const query = greeting.getByLabel('Find a note');
      const status = greeting.locator('#titles [role=status]');
      const says = (text: string) => until(async () => await status.textContent() === text, text);
      await says('Enter a title.');
      await query.fill('Lake');
      await says('Looking for Lake…');
      await query.fill('Hill');
      await says('Looking for Hill…');
      await says('Hill walk');
      assertEquals(await query.inputValue(), 'Hill');
      assert(await query.evaluate((el) => el === document.activeElement));
      await query.fill('fail');
      await says('Search failed. Try again.');
      await query.fill('timeout');
      await says('Search timed out. Try again.');
      await query.fill('Lake');
      await says('Lake walk, Lake birds');
      await query.clear();
      await says('Enter a title.');
      assertEquals(errors, []);
      assertEquals(violations, []);
    } finally {
      await browser.close();
    }
  });
}
