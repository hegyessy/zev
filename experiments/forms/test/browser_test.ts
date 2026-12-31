import { assert, assertEquals, assertNotEquals, assertStringIncludes } from '@std/assert';
import type { Browser, Page } from 'playwright';
import { engines, env, launch, pageErrors, signal, until } from '../../../tools/browser/harness.ts';

const base = env('ZEV_TEST_BASE');
const book = base + '/books/1';
const historian = 'Mira Chen · Historian';
const poet = 'Mira Chen · Poet';
const translator = 'Zoë O’Neill · Translator';
const selected = (p: Page) => p.locator('#author option:checked').textContent();
const step = (n: number) => n === 4 ? book : book + '?step=' + n;
const submit = (p: Page) =>
  p.locator(':is(#book,#preferences) button[type=submit]:not([formaction])').click();
const revision = (p: Page) => p.inputValue('[name=revision]');
const title = (p: Page) => p.inputValue('#title');
const notice = (p: Page, text: string) => p.locator('#notice').filter({ hasText: text }).waitFor();
const latest = (p: Page, text: string) => p.locator('#latest').filter({ hasText: text }).waitFor();
const page = async (browser: Browser, javaScriptEnabled = true) => {
  const p = await browser.newPage({ javaScriptEnabled, viewport: { width: 1100, height: 830 } });
  p.setDefaultTimeout(8000);
  return p;
};

async function native(p: Page, status: number) {
  const [response] = await Promise.all([
    p.waitForResponse((r) => r.request().isNavigationRequest() && r.request().method() === 'POST'),
    submit(p),
  ]);
  assertEquals(response.status(), status);
  await p.waitForLoadState('domcontentloaded');
  if (status === 303) {
    const redirected = await response.request().redirectedTo()?.response();
    assertEquals(redirected?.status(), 200, 'GET after saving the form');
  }
}

async function write(p: Page, text: string) {
  await p.goto(book);
  await p.fill('#title', text);
  await p.selectOption('#author', '');
  await p.fill('#published', '2024-02-29');
  await native(p, 303);
  assertEquals(await title(p), text);
}

async function capture(p: Page, file: string) {
  const out = Deno.env.get('ZEV_FORM_VISUALS');
  if (!out || p.context().browser()?.browserType().name() !== 'chromium') return;
  await Deno.mkdir(out, { recursive: true });
  const before = p.viewportSize()!;
  for (const [name, width, height] of [['desktop', 1100, 830], ['mobile', 375, 780]] as const) {
    await p.setViewportSize({ width, height });
    assert(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await p.screenshot({ path: out + '/' + file + '-' + name + '.png', fullPage: true });
  }
  await p.setViewportSize(before);
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(engine.name() + ' · one editor from native POST to an independent saved title', async () => {
    const browser = await launch(engine);
    const a = await page(browser);
    const b = await page(browser, false);
    const errors = pageErrors(a);
    const posts: string[] = [];
    let streams = 0;
    a.on('request', (req) => {
      if (req.method() === 'POST') posts.push(req.headers()['zev-form'] || 'native');
      if (req.url() === book + '/title') streams++;
    });
    try {
      for (const n of [1, 2, 3, 4]) {
        await b.goto(step(n));
        const r = await revision(b);
        await b.fill('#title', 'No script ' + n);
        await b.fill('#published', '2025-02-29');
        await native(b, 422);
        assertEquals(await b.inputValue('#published'), '2025-02-29');
        assertEquals(await revision(b), r);
        await b.fill('#published', '2024-02-29');
        await native(b, 303);
        assertEquals(await title(b), 'No script ' + n);
        assertNotEquals(await revision(b), r);
      }

      await b.fill('#title', 'A draft to discard');
      await b.getByRole('button', { name: 'Compare with saved copy' }).click();
      await b.locator('dd').filter({ hasText: 'No script 4' }).waitFor();
      assertEquals(await title(b), 'A draft to discard');
      await b.getByRole('link', { name: 'Discard my draft' }).click();
      assertEquals(await title(b), 'No script 4');

      await write(b, 'The Orchard at Night');
      await a.goto(step(1));
      assertEquals(await a.locator('script').count(), 0);
      await capture(a, '01-form');

      await a.goto(step(2));
      const original = await revision(a);
      await a.fill('#title', 'Orchards after Dark');
      await a.fill('#published', '2025-02-29');
      await a.locator('#published-error').filter({ hasText: 'real date' }).waitFor();
      assertEquals(await a.inputValue('#published'), '2025-02-29');
      assertEquals(await revision(a), original);
      await capture(a, '02-check');
      await b.reload();
      assertEquals(await title(b), 'The Orchard at Night');
      await a.fill('#published', '');
      await notice(a, 'look valid');
      await native(a, 303);
      assertEquals(await title(a), 'Orchards after Dark');
      assertEquals(await a.inputValue('#published'), '');
      assertEquals(posts.filter((x) => x !== 'check'), ['native']);

      await a.goto(step(3));
      const before = await revision(a);
      await a.fill('#title', '  ');
      await submit(a);
      await notice(a, 'Check the fields');
      assertEquals(await revision(a), before);
      await a.fill('#title', 'The Winter Orchard');
      await a.fill('#published', '2024-02-29');
      await submit(a);
      await notice(a, 'Saved.');
      const first = await revision(a);
      assertNotEquals(first, before);
      await capture(a, '03-inline');
      await a.fill('#title', 'Under the Orchard Moon');
      await notice(a, 'look valid');
      await submit(a);
      await notice(a, 'Saved.');
      assertNotEquals(await revision(a), first);
      assertEquals(a.url(), step(3));
      assertEquals(streams, 0);

      await a.goto(step(4));
      await latest(a, 'Under the Orchard Moon');
      const r = await revision(a);
      await a.fill('#title', 'The Orchard in Autumn');
      await notice(a, 'look valid');
      await write(b, 'After the First Frost');
      await latest(a, 'After the First Frost');
      assertEquals(await revision(a), r);
      assertEquals(await title(a), 'The Orchard in Autumn');
      const count = streams;
      await a.evaluate(() =>
        globalThis.dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }))
      );
      await write(b, 'The Last Orchard');
      await a.evaluate(() =>
        globalThis.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }))
      );
      await latest(a, 'The Last Orchard');
      assert(streams > count);
      assertEquals(await revision(a), r);
      await submit(a);
      await notice(a, 'This book changed');
      assertEquals(await title(a), 'The Orchard in Autumn');
      await capture(a, '04-conflict');
      await a.fill('#title', 'Another correction');
      await a.fill('#published', '2023-02-29');
      await a.locator('#published-error').filter({ hasText: 'real date' }).waitFor();
      await notice(a, 'This book changed');
      await b.reload();
      assertEquals(await title(b), 'The Last Orchard');

      // Comparing versions uses a native button with a different action.
      // Reading the new revision grants no protection against a third writer.
      await a.fill('#title', 'The Orchard in Autumn');
      await a.fill('#published', '2023-02-28');
      await a.getByRole('button', { name: 'Compare with saved copy' }).click();
      await a.locator('dd').filter({ hasText: 'The Last Orchard' }).waitFor();
      assertEquals(await a.locator('script').count(), 0);
      assertEquals(await title(a), 'The Orchard in Autumn');
      assertEquals(await revision(a), await revision(b));
      await capture(a, '05-review');
      await write(b, 'An even later edit');
      await native(a, 409);
      await notice(a, 'This book changed');
      await a.getByRole('button', { name: 'Compare with saved copy' }).click();
      await a.locator('dd').filter({ hasText: 'An even later edit' }).waitFor();
      await native(a, 303);
      await b.reload();
      assertEquals(await title(b), 'The Orchard in Autumn');
      assertEquals(await b.inputValue('#published'), '2023-02-28');
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · a live worker dies during a real book save', async () => {
    const browser = await launch(engine);
    const a = await page(browser), b = await page(browser), other = await page(browser);
    const nativeOnly = await page(browser, false);
    const errors = [a, b, other, nativeOnly].map(pageErrors);
    const url = step(5);
    const events: Record<string, unknown>[] = [];
    const tabs = (p: Page, text: string) =>
      p.locator('[data-zev-region=tabs] [data-zev-content]').filter({ hasText: text }).waitFor();
    const volunteer = (p: Page) => p.locator('#date-check[data-zev-submit=start] button').click();
    const date = (p: Page, text: string) => p.locator('#date-check span').filter({ hasText: text }).waitFor();
    const release = Promise.withResolvers<void>();
    try {
      await nativeOnly.goto(url);
      await nativeOnly.fill('#title', 'The Orchard at Night');
      await nativeOnly.fill('#published', '2025-02-29');
      await native(nativeOnly, 422);
      await nativeOnly.fill('#published', '2024-02-29');
      await native(nativeOnly, 303);
      assertEquals(nativeOnly.url(), url);

      await a.addInitScript(() => {
        document.addEventListener('zev:connected', (e) => {
          const root = e.target as HTMLElement;
          root.dataset.mounts = String(Number(root.dataset.mounts || 0) + 1);
        }, true);
      });
      a.on('request', (req) => {
        if (req.headers()['x-zev-live'] === 'components') events.push(req.postDataJSON());
      });
      await a.goto(url);
      await tabs(a, 'Just this tab');
      const before = await revision(a);
      assertEquals(await a.locator('[data-zev-live] #book, #book [data-zev-live]').count(), 0);
      await a.fill('#title', 'The Winter Orchard');
      await volunteer(a);
      await date(a, 'You’re checking');
      await a.locator('#latest .watching').waitFor();
      await b.goto(url);
      await other.goto(base + '/books/2?step=5');
      await tabs(a, '2 tabs here');
      await date(b, 'Another editor');
      await date(other, 'No one');
      await tabs(other, 'Just this tab');
      await b.fill('#title', 'Orchards after Dark');
      await notice(b, 'look valid');
      await capture(b, '05-team');

      // Hold the response after SQLite commits. While typing newer changes,
      // remove the volunteer process. Only that component may mount again.
      let held = false;
      await a.route(url, async (route) => {
        if (route.request().headers()['zev-form'] !== 'save') return route.continue();
        const response = await route.fetch();
        held = true;
        await release.promise;
        await route.fulfill({ response });
      });
      await submit(a);
      await until(() => held, 'no save response');
      await latest(b, 'The Winter Orchard');
      await a.fill('#title', 'Still typing');
      await a.locator('#title').evaluate((el: HTMLInputElement) => el.setSelectionRange(2, 7));
      await signal(env('ZEV_TEST_SIGNAL'), 'volunteer');
      await date(a, 'No one');
      await date(b, 'No one');
      assertEquals(await a.getAttribute('[data-zev-region=date]', 'data-mounts'), '2');
      assertEquals(await a.getAttribute('[data-zev-region=tabs]', 'data-mounts'), '1');
      assertEquals(await a.getAttribute('[data-zev-region=copy]', 'data-mounts'), '1');
      await a.locator('#latest .watching').waitFor({ state: 'detached' });
      assertEquals(
        await a.locator('#title').evaluate((
          el: HTMLInputElement,
        ) => [el === document.activeElement, el.selectionStart, el.selectionEnd]),
        [true, 2, 7],
      );
      assertEquals(await revision(a), before);
      assertEquals(await title(a), 'Still typing');
      assertEquals(await title(b), 'Orchards after Dark');
      await capture(a, '06-recovery');
      release.resolve();
      await a.locator('#book:not([aria-busy])').waitFor();
      assertNotEquals(await revision(a), before);
      assertEquals(await title(a), 'Still typing');
      await volunteer(a);
      await date(b, 'Another editor');
      await a.locator('#date-check[data-zev-submit=done] button').click();
      await date(b, 'No one');
      await volunteer(a);
      await date(b, 'Another editor');
      assertEquals(events.filter((e) => e.op === 'connect').length, 1);
      assertEquals(
        events.filter((e) => e.op === 'event').map((e) => [e.region, e.instance, e.seq, e.event, e.fields]),
        [
          ['date', 1, 1, 'start', {}],
          ['date', 2, 1, 'start', {}],
          ['date', 2, 2, 'done', {}],
          ['date', 2, 3, 'start', {}],
        ],
      );
      await a.close();
      await date(b, 'No one');
      await tabs(b, 'Just this tab');
      await submit(b);
      await notice(b, 'This book changed');
      assertEquals(await title(b), 'Orchards after Dark');
      await nativeOnly.reload();
      assertEquals(await title(nativeOnly), 'The Winter Orchard');
      assertEquals(errors.flat(), []);
    } finally {
      release.resolve();
      await browser.close();
    }
  });

  Deno.test(
    engine.name() + ' · a catalogue card shares one component, a reconnect preserves a stale draft',
    async () => {
      const browser = await launch(engine);
      const a = await page(browser), card = await page(browser), writer = await page(browser, false);
      const errors = [a, card, writer].map(pageErrors);
      let connections = 0, saves = 0;
      a.on('request', (r) => {
        if (r.headers()['x-zev-live'] && r.postDataJSON().op === 'connect') connections++;
        if (r.headers()['zev-form'] === 'save') saves++;
      });
      try {
        await write(writer, 'Ferry at Dusk');
        await a.goto(step(5));
        await latest(a, 'Ferry at Dusk');
        const old = await revision(a);
        await a.fill('#title', 'An editor’s private draft');
        await notice(a, 'look valid');
        const link = await a.getByRole('link', { name: 'View catalogue card' }).getAttribute('href');
        assertEquals(link, '/books/1/card');
        await card.goto(base + link);
        await card.locator('#date-check button').waitFor();
        assertEquals(await card.locator('[data-zev-live]').count(), 1);
        assertEquals(await card.locator('#book,script[src$="zev-forms.js"]').count(), 0);
        await card.locator('dd').filter({ hasText: 'Ferry at Dusk' }).waitFor();
        await card.locator('#date-check button').click();
        await a.locator('#date-check span').filter({ hasText: 'Another editor' }).waitFor();
        await a.locator('[data-zev-region=tabs]').filter({ hasText: 'Just this tab' }).waitFor();
        await card.locator('#date-check span').filter({ hasText: 'You’re checking' }).waitFor();
        await capture(card, '07-card');
        await a.getByRole('button', { name: 'I’ll check too' }).click();
        for (const p of [a, card]) {
          await p.locator('#date-check span').filter({ hasText: 'You and others' }).waitFor();
        }
        await a.getByRole('button', { name: 'I’m done checking' }).click();
        await card.locator('#date-check span').filter({ hasText: 'You’re checking' }).waitFor();
        await a.locator('#date-check span').filter({ hasText: 'Another editor' }).waitFor();
        await card.close();
        await a.locator('#date-check span').filter({ hasText: 'No one' }).waitFor();
        await a.locator('#date-check button').click();
        await a.locator('#date-check span').filter({ hasText: 'You’re checking' }).waitFor();
        await signal(env('ZEV_TEST_SIGNAL'), 'connection');
        await a.locator('[data-zev-region=date][data-zev-state=connecting]').waitFor();
        await write(writer, 'Another editor’s save');
        await latest(a, 'Another editor’s save');
        await until(() => connections === 2, 'the live stream did not reconnect');
        await a.locator('#date-check span').filter({ hasText: 'No one' }).waitFor();
        await a.locator('[data-zev-region=tabs][data-zev-state=connected]').waitFor();
        assertEquals(await title(a), 'An editor’s private draft');
        assertEquals(await revision(a), old);
        assertEquals(saves, 0);
        await submit(a);
        await notice(a, 'This book changed');
        assertEquals(saves, 1);
        assertEquals(await revision(a), old);
        assertEquals(await title(a), 'An editor’s private draft');
        await writer.reload();
        assertEquals(await title(writer), 'Another editor’s save');
        await a.getByRole('button', { name: 'Compare with saved copy' }).click();
        await a.locator('dd').filter({ hasText: 'Another editor’s save' }).waitFor();
        assertEquals(await a.locator('[data-zev-live]').count(), 0);
        assertEquals(await title(a), 'An editor’s private draft');
        assertNotEquals(await revision(a), old);
        assertEquals(errors.flat(), []);
      } finally {
        await browser.close();
      }
    },
  );

  Deno.test(engine.name() + ' · only the volunteer compares dates, even after a panel restart', async () => {
    const browser = await launch(engine);
    const writer = await page(browser, false);
    const context = await browser.newContext({ viewport: { width: 1100, height: 830 } });
    context.setDefaultTimeout(8000);
    const first = await context.newPage(), second = await context.newPage();
    const errors = [first, second, writer].map(pageErrors);
    const check = (p: Page) => p.locator('#date-check button').click();
    const comparison = (p: Page) => p.locator('#latest .date-change');
    const watching = (p: Page, date: string) =>
      p.locator('#latest .watching').filter({ hasText: date }).waitFor();
    const draft = 'Orchards after Dark';
    let connection = '', streams = 0, saves = 0;
    first.on('request', (r) => {
      if (r.headers()['zev-form'] === 'save') saves++;
      if (!r.headers()['x-zev-live']) return;
      const data = r.postDataJSON();
      if (data.op === 'connect') streams++;
      if (data.op === 'event') connection = data.connection;
    });
    try {
      await write(writer, 'The Orchard at Night');
      for (const p of [first, second]) {
        await p.goto(step(5));
        await latest(p, 'The Orchard at Night');
      }
      const before = await revision(first);
      await first.fill('#published', '2024-03-02');
      await check(first);
      await watching(first, '2024-02-29');
      await second.getByText('Another editor is checking the date.').waitFor();
      assertEquals(await second.locator('#latest .watching').count(), 0);
      await first.fill('#title', draft);
      await notice(first, 'look valid');
      await capture(first, '08-checking');

      await writer.fill('#title', 'The Winter Orchard');
      await native(writer, 303);
      await latest(first, 'The Winter Orchard');
      await watching(first, '2024-02-29');
      assertEquals(await comparison(first).count(), 0);

      await first.locator('#title').evaluate((el: HTMLInputElement) => el.setSelectionRange(2, 7));
      await writer.fill('#published', '2024-03-01');
      await native(writer, 303);
      await comparison(first).waitFor();
      assertEquals(await comparison(first).locator('dd').allTextContents(), ['2024-02-29', '2024-03-01']);
      assertEquals(await comparison(second).count(), 0);
      assertEquals(
        await first.locator('#title').evaluate((
          e: HTMLInputElement,
        ) => [e === document.activeElement, e.selectionStart, e.selectionEnd]),
        [true, 2, 7],
      );
      await capture(first, '09-date-changed');

      // Use the same remount request as client recovery. Wait for a new
      // instance before examining the comparison so old HTML cannot pass.
      assert(connection);
      const status = await first.evaluate(async (connection) => {
        const copy = document.querySelector<HTMLElement>('[data-zev-region=copy]')!;
        copy.addEventListener('zev:connected', () => copy.dataset.replaced = 'true', { once: true });
        const response = await fetch(location.href, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'x-zev-live': 'components',
            'x-csrf-token': copy.dataset.zevCsrf!,
          },
          body: JSON.stringify({ op: 'remount', region: 'copy', instance: 1, connection }),
        });
        return response.status;
      }, connection);
      assertEquals(status, 204);
      await first.locator('[data-replaced=true] .date-change').waitFor();
      assertEquals(await comparison(first).locator('dd').allTextContents(), ['2024-02-29', '2024-03-01']);
      await check(second);
      await watching(second, '2024-03-01');
      await first.getByText('You and others are checking the date.').waitFor();
      assertEquals(await comparison(first).count(), 1);
      await check(first);
      await comparison(first).waitFor({ state: 'detached' });
      await watching(second, '2024-03-01');
      await writer.fill('#published', '');
      await native(writer, 303);
      await comparison(second).waitFor();
      assertEquals(await comparison(second).locator('dd').allTextContents(), ['2024-03-01', 'No date']);
      await check(first);
      await watching(first, 'No date');
      await writer.fill('#published', '2024-03-01');
      await native(writer, 303);
      await watching(second, '2024-03-01');
      await comparison(first).waitFor();
      assertEquals(await comparison(first).locator('dd').allTextContents(), ['No date', '2024-03-01']);
      assertEquals(await first.getByRole('button', { name: 'Use this date in my draft' }).count(), 0);
      assertEquals(await revision(first), before);
      assertEquals(await title(first), draft);
      assertEquals(await first.inputValue('#published'), '2024-03-02');
      assertEquals([streams, saves], [1, 0]);
      await submit(first);
      await notice(first, 'This book changed');
      assertEquals(saves, 1);
      assertEquals(await revision(first), before);
      assertEquals(await title(first), draft);
      assertEquals(errors.flat(), []);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · static choices work on a plain form with only zev-forms', async () => {
    const browser = await launch(engine);
    const p = await page(browser);
    const errors = pageErrors(p);
    const posts: string[] = [];
    p.on('request', (r) => {
      if (r.method() === 'POST') posts.push(r.url());
    });
    try {
      await p.route(base + '/plain', (route) =>
        route.fulfill({
          contentType: 'text/html',
          body: `
        <script defer src="/static/zev-forms.js"></script>
        <form method="post">
          <input name="closest">
          <input id="date" name="published" value="2024-03-02">
          <select id="empty" name="edition"></select>
          <select id="person" name="author_id">
            <option value="1" selected>Robin</option>
            <optgroup disabled label="Archived"><option value="2">Pat</option></optgroup>
          </select>
          <button type="reset">Reset</button>
        </form>
        <div data-zev-choices-for="date">
          <button type="button" data-zev-choice="">Clear</button>
          <div data-zev-choices-for="person">
            <button type="button" data-zev-choice="2">Pat</button>
            <button type="button" data-zev-choice="3"><span>Lee &amp; Kim</span></button>
          </div>
        </div>
        <div data-zev-choices-for="empty">
          <button type="button" data-zev-choice="">No edition</button>
          <button type="button" data-zev-choice="1">First edition</button>
        </div>`,
        }));
      await p.goto(base + '/plain');
      await p.getByRole('button', { name: 'Pat' }).click();
      assertEquals(await p.inputValue('#person'), '1');
      await p.locator('span').click();
      assertEquals(await p.inputValue('#date'), '2024-03-02');
      assertEquals(await p.inputValue('#person'), '3');
      assertEquals(await p.locator('option:checked').textContent(), 'Lee & Kim');
      await p.getByText('Clear').press('Enter');
      assertEquals(await p.inputValue('#date'), '');
      // An empty select omits its field. Selecting a blank value clears it.
      const edition = () => p.evaluate(() => new FormData(document.querySelector('form')!).get('edition'));
      assertEquals(await edition(), null);
      await p.locator('#empty').evaluate((field) => {
        let edits = 0;
        field.addEventListener('input', () => field.setAttribute('data-edits', String(++edits)));
      });
      await p.getByRole('button', { name: 'No edition' }).click();
      await p.getByRole('button', { name: 'No edition' }).click();
      assertEquals(await edition(), '');
      assertEquals(await p.getAttribute('#empty', 'data-edits'), '1');
      await p.getByText('Reset').click();
      assertEquals(await p.inputValue('#date'), '2024-03-02');
      assertEquals(await p.inputValue('#person'), '1');
      assertEquals(await edition(), null);
      await p.getByRole('button', { name: 'First edition' }).click();
      assertEquals(await edition(), '1');
      await p.getByText('Reset').click();
      assertEquals(await edition(), null);
      await p.getByRole('button', { name: 'No edition' }).click();
      assertEquals(await edition(), '');
      assertEquals(await p.getAttribute('#empty', 'data-edits'), '3');
      assertEquals(posts, []);
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · choices respect field ownership and editability', async () => {
    const browser = await launch(engine);
    const p = await page(browser);
    const errors = pageErrors(p);
    try {
      const group = (id: string) =>
        `<div data-zev-choices-for="${id}"><button type="button" data-zev-choice="x">${id}</button></div>`;
      await p.route(base + '/boundaries', (route) =>
        route.fulfill({
          contentType: 'text/html',
          body: `
        <script defer src="/static/zev-forms.js"></script>
        <input id="secret" type="password"><input id="token" type="hidden">
        <select id="many" multiple><option value="x">X</option></select>
        <fieldset disabled><input id="disabled"></fieldset>
        <input id="locked" readonly><input id="ordinary"><input id="external" form="owned">
        <div data-zev-live data-zev-state="connected">
          <form id="owned"><input id="live"></form>${group('ordinary')}
        </div>
        <div data-zev-choices-for="ordinary">
          <div data-zev-live data-zev-state="connecting">
            <button type="button" data-zev-choice="x">Reconnecting</button>
          </div>
        </div>
        ${
            ['secret', 'token', 'many', 'disabled', 'locked', 'live', 'external', 'missing'].map(group).join(
              '',
            )
          }`,
        }));
      await p.goto(base + '/boundaries');
      for (const button of await p.getByRole('button').all()) await button.click();
      for (const field of await p.locator('input,select').all()) assertEquals(await field.inputValue(), '');
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · choosing a saved date makes one local edit', async () => {
    const browser = await launch(engine);
    const a = await page(browser), b = await page(browser, false);
    const errors = pageErrors(a);
    const requests: string[] = [];
    a.on('request', (r) => {
      if (r.method() === 'POST') requests.push(r.headers()['zev-form'] || 'other');
    });
    try {
      await write(b, 'The Orchard at Night');
      await a.goto(step(6));
      const original = await revision(a);
      await a.locator('#date-check button').click();
      await a.locator('#latest .watching').waitFor();
      await a.fill('#title', 'Orchards after Dark');
      await a.selectOption('#author', { label: historian });
      await a.fill('#published', '2025-02-29');
      await a.locator('#published-error').filter({ hasText: 'real date' }).waitFor();
      await b.fill('#title', 'The Winter Orchard');
      await b.fill('#published', '2024-03-01');
      await native(b, 303);
      const use = a.getByRole('button', { name: 'Use this date in my draft' });
      await use.waitFor();
      assertEquals(await a.inputValue('#published'), '2025-02-29');
      await capture(a, '10-offered');
      requests.length = 0;
      await use.press('Enter');
      await notice(a, 'look valid');
      assertEquals(requests, ['check']);
      assertEquals(await a.locator('#published-error').textContent(), '');
      assertEquals(await a.inputValue('#published'), '2024-03-01');
      assertEquals(await selected(a), historian);
      assert(await a.locator('#published').evaluate((el) => el === document.activeElement));
      assertEquals(await title(a), 'Orchards after Dark');
      assertEquals(await revision(a), original);
      await capture(a, '11-accepted');

      await a.fill('#published', '2024-03-02');
      await use.focus();
      await b.fill('#published', '');
      await native(b, 303);
      const clear = a.getByRole('button', { name: 'Clear my draft date' });
      await clear.waitFor();
      // The saved date changed under a keyboard user. The new action
      // must be chosen explicitly, even in the same position.
      await a.keyboard.press('Enter');
      assertEquals(await a.inputValue('#published'), '2024-03-02');
      await clear.click();
      assertEquals(await a.inputValue('#published'), '');
      await submit(a);
      await notice(a, 'This book changed');
      assertEquals(await revision(a), original);
      assertEquals(await title(a), 'Orchards after Dark');
      assertEquals(await selected(a), historian);
      await a.getByRole('button', { name: 'Compare with saved copy' }).click();
      await a.getByRole('heading', { name: 'Compare your draft' }).waitFor();
      assertEquals(await selected(a), historian);
      assertEquals(await revision(a), await revision(b));
      await b.reload();
      assertEquals(await title(b), 'The Winter Orchard');
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });

  Deno.test(
    engine.name() + ' · keyboard selection adds one author by ID and leaves the rest of the draft alone',
    async () => {
      const browser = await launch(engine);
      const a = await page(browser), reader = await page(browser, false);
      const errors = pageErrors(a);
      const events: unknown[] = [], saves: string[] = [];
      a.on('request', (r) => {
        if (r.headers()['zev-form'] === 'save') saves.push(r.postData()!);
        if (r.headers()['x-zev-live'] && r.postDataJSON().op === 'event') {
          events.push(r.postDataJSON().fields);
        }
      });
      try {
        await write(reader, 'The Orchard at Night');
        await a.goto(step(6));
        const original = await revision(a);
        const choice = a.getByRole('button', { name: poet });
        await choice.waitFor();
        assertEquals(
          await a.locator('script').evaluateAll((tags) => tags.map((s) => s.getAttribute('src'))),
          [
            '/static/zev-forms.js',
            '/static/zev-live.js',
          ],
        );
        assertEquals(await a.locator('#author option').allTextContents(), [
          'No author',
          'Ada Ruiz · Essayist',
          'Mira Bell · Novelist',
          historian,
        ]);
        await a.fill('#title', 'A private draft');
        await a.selectOption('#author', { label: historian });
        await a.fill('#author-query', 'cHeN');
        await a.locator('#authors button').filter({ hasText: 'Bell' }).waitFor({ state: 'detached' });
        assertEquals(await a.locator('#authors button').allTextContents(), [historian, poet]);
        assertEquals(await selected(a), historian);
        await capture(a, '12-namesakes');

        await a.locator('#author').evaluate((control) => {
          let edits = 0;
          control.addEventListener('input', () => control.setAttribute('data-edits', String(++edits)));
        });
        await choice.press('Enter');
        assertEquals(await selected(a), poet);
        assert(await a.locator('#author').evaluate((el) => el === document.activeElement));
        await choice.click();
        assertEquals(await a.locator('#author').getAttribute('data-edits'), '1');
        assertEquals(await a.inputValue('#author'), '3');
        assertEquals(await title(a), 'A private draft');
        assertEquals(await revision(a), original);
        assertEquals(events, [{ query: 'cHeN' }]);
        assertEquals(saves, []);
        await notice(a, 'look valid');
        await capture(a, '13-chosen');
        await a.fill('#author-query', 'ZOË'.normalize('NFD'));
        await a.getByRole('button', { name: translator }).waitFor();
        assertEquals(await selected(a), poet);
        await a.fill('#author-query', 'no such person');
        await a.getByText('No matches.', { exact: false }).waitFor();
        assertEquals(await selected(a), poet);
        await a.selectOption('#author', { label: historian });
        await a.fill('#author-query', 'Poet');
        await choice.click();
        assertEquals(await a.locator('#author option').count(), 5);
        await submit(a);
        await notice(a, 'Saved.');
        assertEquals(saves.length, 1);
        const fields = new URLSearchParams(saves[0]);
        assertEquals(fields.getAll('author_id'), ['3']);
        assert(!fields.has('query') && !fields.has('author'));
        await reader.goto(step(6));
        assertEquals(await selected(reader), poet);
        await reader.goto(book + '/card');
        await reader.locator('.saved dd').filter({ hasText: poet }).waitFor();
        await a.selectOption('#author', '');
        await submit(a);
        await notice(a, 'Saved.');
        assertEquals(new URLSearchParams(saves[1]).getAll('author_id'), ['']);
        await reader.reload();
        await reader.locator('.saved dd').filter({ hasText: 'No author' }).waitFor();
        assertEquals(errors, []);
      } finally {
        await browser.close();
      }
    },
  );

  Deno.test(
    engine.name() + ' · native search returns an unsaved draft with its original revision',
    async () => {
      const browser = await launch(engine);
      const a = await page(browser, false), b = await page(browser, false);
      try {
        await write(b, 'An ordinary book');
        await a.goto(step(1));
        const original = await revision(a);
        await a.fill('#title', 'Notes & <letters>');
        await a.selectOption('#author', { label: historian });
        await a.fill('#published', '2025-02-29');
        await a.getByRole('button', { name: 'Find another author' }).click();
        await a.fill('#author-query', 'chen');
        await a.press('#author-query', 'Enter');
        await a.getByRole('button', { name: poet }).waitFor();
        assertEquals(await a.locator('script').count(), 0);
        await capture(a, '14-native-search');
        await a.getByRole('button', { name: 'Back to my draft' }).click();
        assertEquals(await selected(a), historian);
        await a.getByRole('button', { name: 'Find another author' }).click();
        await b.fill('#title', 'The other draft');
        await b.getByRole('button', { name: 'Find another author' }).click();
        await b.fill('#author-query', 'Zoë');
        await b.press('#author-query', 'Enter');
        await b.getByRole('button', { name: translator }).click();
        await native(b, 303);
        await a.getByRole('button', { name: poet }).click();
        assertEquals(await selected(a), poet);
        assertEquals(await title(a), 'Notes & <letters>');
        assertEquals(await a.inputValue('#published'), '2025-02-29');
        assertEquals(await revision(a), original);
        await native(a, 422);
        assertEquals(await selected(a), poet);
        await a.fill('#published', '2024-03-01');
        await native(a, 409);
        assertEquals(await revision(a), original);
        await a.getByRole('button', { name: 'Compare with saved copy' }).click();
        await a.locator('.saved dd').filter({ hasText: translator }).waitFor();
        assertEquals(await selected(a), poet);
        assertEquals(await revision(a), await revision(b));
        await capture(a, '15-compare-authors');
        // Both authors are outside the first three suggestions.
        assertEquals(await a.locator('#author option').filter({ hasText: translator }).count(), 1);
        await a.selectOption('#author', { label: translator });
        await native(a, 303);
        assertEquals(await selected(a), translator);
        assertEquals(await title(a), 'Notes & <letters>');
      } finally {
        await browser.close();
      }
    },
  );

  Deno.test(
    engine.name() + ' · a mobile choice resets to the saved author, even after searching again',
    async () => {
      const browser = await launch(engine);
      const a = await browser.newPage({
        viewport: { width: 375, height: 730 },
        isMobile: true,
        hasTouch: true,
      });
      const reader = await page(browser, false);
      a.setDefaultTimeout(8000);
      try {
        await reader.goto(step(1));
        await reader.selectOption('#author', { label: historian });
        await native(reader, 303);
        await a.goto(step(6));
        await a.getByRole('link', { name: 'Find an author' }).tap();
        await a.locator('#author-query:focus').waitFor();
        await a.fill('#author-query', 'Poet');
        await a.getByRole('button', { name: poet }).tap();
        await a.locator('#author:focus').waitFor();
        assertEquals(await selected(a), poet);
        await a.fill('#author-query', 'Mori');
        await a.getByRole('button', { name: 'Yuki Mori · Novelist' }).waitFor();
        assertEquals(await selected(a), poet);
        await a.locator('form#book').evaluate((el) => (el as HTMLFormElement).reset());
        assertEquals(await selected(a), historian);
        await reader.reload();
        assertEquals(await selected(reader), historian);
      } finally {
        await browser.close();
      }
    },
  );

  for (const missing of ['zev-forms', 'zev-live']) {
    Deno.test(engine.name() + ' · lookup and Save still work without ' + missing, async () => {
      const browser = await launch(engine);
      const a = await page(browser);
      try {
        await a.route('**/static/' + missing + '.js', (r) => r.abort());
        await a.goto(step(6));
        if (missing === 'zev-forms') await a.locator('#date-check button').waitFor();
        const original = await revision(a);
        assert(!await a.locator('#authors').isVisible());
        const draft = 'A draft without ' + missing;
        await a.fill('#title', draft);
        await a.getByRole('button', { name: 'Find another author' }).click();
        await a.fill('#author-query', 'Zoë');
        await a.getByRole('button', { name: 'Search', exact: true }).click();
        await a.getByRole('button', { name: translator }).click();
        assertEquals(await selected(a), translator);
        assertEquals(await revision(a), original);
        if (missing === 'zev-forms') {
          await native(a, 303);
        } else {
          await submit(a);
          await notice(a, 'Saved.');
        }
        const fresh = await a.goto(step(1));
        assertEquals(fresh?.status(), 200);
        assertEquals(await selected(a), translator);
        assertEquals(await title(a), draft);
      } finally {
        await browser.close();
      }
    });
  }

  Deno.test(engine.name() + ' · an author disappears between choosing and saving', async () => {
    const browser = await launch(engine);
    const a = await page(browser), reader = await page(browser, false);
    const name = 'Mira & Sol "S." <Bell> · Editors';
    try {
      await write(reader, 'The Orchard at Night');
      await a.goto(step(6));
      const original = await revision(a);
      await a.fill('#title', 'My unsaved title');
      await a.fill('#author-query', 'Mira');
      await a.locator('#authors').getByText('Ada Ruiz', { exact: false }).waitFor({ state: 'detached' });
      await signal(env('ZEV_TEST_SIGNAL'), 'add-author');
      const option = a.getByRole('button', { name, exact: true });
      await option.click();
      assertEquals(await selected(a), name);
      await option.focus();
      await signal(env('ZEV_TEST_SIGNAL'), 'delete-author');
      await option.waitFor({ state: 'detached' });
      await a.keyboard.press('Enter');
      assertEquals(await selected(a), name);
      await submit(a);
      await a.locator('#author-error').filter({ hasText: 'no longer available' }).waitFor();
      assertEquals(await revision(a), original);
      assertEquals(await title(a), 'My unsaved title');
      assertEquals(await selected(a), name);
      await capture(a, '16-removed');
      await reader.reload();
      assertEquals(await selected(reader), 'No author');
      assertEquals(await title(reader), 'The Orchard at Night');
      await a.getByRole('button', { name: historian }).click();
      await submit(a);
      await notice(a, 'Saved.');
      await reader.reload();
      assertEquals(await selected(reader), historian);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · a choice during Save survives the reply and reconnect', async () => {
    const browser = await launch(engine);
    const a = await page(browser), reader = await page(browser, false);
    const resume = Promise.withResolvers<void>();
    let saves = 0;
    try {
      await write(reader, 'Before choosing');
      await a.goto(step(6));
      await a.fill('#author-query', 'Poet');
      const choice = a.getByRole('button', { name: poet });
      await choice.waitFor();
      await a.route(step(6), async (route) => {
        if (route.request().headers()['zev-form'] !== 'save') return route.continue();
        saves++;
        const response = await route.fetch();
        await resume.promise;
        await route.fulfill({ response });
      });
      await a.fill('#title', 'After the first save');
      await submit(a);
      await latest(a, 'After the first save');
      await choice.click();
      assertEquals(await selected(a), poet);
      resume.resolve();
      await a.locator('#book:not([aria-busy])').waitFor();
      await reader.reload();
      assertEquals(await reader.inputValue('#author'), '');
      assertEquals(await revision(a), await revision(reader));
      assertEquals(await selected(a), poet);

      await a.selectOption('#author', { label: historian });
      await signal(env('ZEV_TEST_SIGNAL'), 'connection');
      await a.locator('[data-zev-region=authors][data-zev-state=connecting]').waitFor();
      await choice.waitFor();
      assertEquals(await a.inputValue('#author-query'), 'Poet');
      assertEquals(await selected(a), historian);
      assertEquals(saves, 1);
      await submit(a);
      await notice(a, 'Saved.');
      await reader.reload();
      assertEquals(await selected(reader), historian);
      assertEquals(saves, 2);
    } finally {
      resume.resolve();
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · three Team tabs in one browser profile leave room for Save', async () => {
    const browser = await launch(engine);
    const context = await browser.newContext();
    const editors: Page[] = [];
    let streams = 0;
    context.on('request', (request) => {
      if (request.headers().accept === 'text/event-stream') streams++;
    });
    try {
      const writer = await page(browser, false);
      await write(writer, 'The Glass Orchard');
      await writer.close();
      for (let i = 0; i < 3; i++) {
        const editor = await context.newPage();
        editor.setDefaultTimeout(5000);
        editors.push(editor);
        await editor.goto(step(5));
        await editor.locator('[data-zev-region=date][data-zev-state=connected]').waitFor();
        await editor.locator('#latest').filter({ hasText: 'The Glass Orchard' }).waitFor();
      }
      await editors[0].locator('[data-zev-region=tabs]').filter({ hasText: '3 tabs here' }).waitFor();
      const draft = await title(editors[1]);
      const next = 'Shared copy in ' + engine.name();
      await editors[0].fill('#title', next);
      await submit(editors[0]);
      await notice(editors[0], 'Saved.');
      for (const editor of editors) await latest(editor, next);
      assertEquals(await title(editors[1]), draft);
      assertEquals(streams, 3);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · the book form works while the live application is stopped', async () => {
    const browser = await launch(engine);
    const editor = await page(browser), reader = await page(browser, false);
    const errors = pageErrors(editor);
    const saved = 'Open through the outage · ' + engine.name();
    let saves = 0, offline = false;
    editor.on('request', (r) => {
      if (r.headers()['zev-form'] === 'save') saves++;
    });
    try {
      await editor.goto(step(5));
      await editor.locator('#date-check button').waitFor();
      const before = await revision(editor);
      const retry = editor.waitForResponse((r) => r.request().headers()['x-zev-live'] === 'components');
      await signal(env('ZEV_TEST_SIGNAL'), 'stop-live');
      offline = true;
      assertEquals((await retry).status(), 503);

      await editor.fill('#published', '2025-02-29');
      await editor.locator('#published-error').filter({ hasText: 'real date' }).waitFor();
      await submit(editor);
      await notice(editor, 'Check the fields');
      assertEquals(await revision(editor), before);
      await editor.fill('#published', '2024-02-29');
      await editor.fill('#title', saved);
      await submit(editor);
      await notice(editor, 'Saved.');
      const confirmed = await revision(editor);
      assertNotEquals(confirmed, before);
      await reader.goto(step(5));
      assertEquals(await title(reader), saved);

      await editor.fill('#title', 'Unsaved text');
      await notice(editor, 'look valid');
      await signal(env('ZEV_TEST_SIGNAL'), 'start-live');
      offline = false;
      await latest(editor, saved);
      await editor.locator('[data-zev-region=date][data-zev-state=connected]').waitFor();
      assertEquals(await title(editor), 'Unsaved text');
      assertEquals(await revision(editor), confirmed);
      assertEquals(saves, 2);
      assertEquals(errors, []);
    } finally {
      if (offline) await signal(env('ZEV_TEST_SIGNAL'), 'start-live');
      await browser.close();
    }
  });

  Deno.test(
    engine.name() + ' · form feedback stays outside live regions and sensitive controls',
    async () => {
      const browser = await launch(engine);
      const p = await page(browser);
      const errors = pageErrors(p);
      const requests: string[] = [];
      try {
        await p.route(base + '/scope', (route) =>
          route.fulfill({
            contentType: 'text/html',
            body: `
        <script defer src="/static/zev-forms.js"></script>
        <script defer src="/static/zev-forms.js"></script>
        <form id="plain" method="post" data-zev-check="/preview">
          <input name="elements" id="draft">
          <div data-zev-live><output id="badge" data-zev-stream="/wrong-stream">2 tabs</output></div>
          <output id="hint"></output>
        </form>
        <div data-zev-live><form id="owned" method="post" data-zev-check="/wrong-check">
          <input id="component" name="title"><output id="live-notice">Live</output>
        </form></div>
        <form id="password" method="post" data-zev-check="/wrong-check">
          <input id="sensitive" type="password" name="secret"><output id="protected">Private</output>
        </form>
        <form id="upload" method="post" data-zev-check="/wrong-check">
          <input id="filename" name="name"><output id="files">Upload</output>
        </form>
        <input type="file" name="file" form="upload">
      `,
          }));
        await p.route(base + '/preview', (route) => {
          requests.push(route.request().postData() ?? '');
          return route.fulfill({
            contentType: 'text/html',
            body:
              '<form id="plain"><output id="badge">Wrong</output><output id="hint">Checked</output></form>',
          });
        });
        await p.route(base + '/wrong-*', (route) => {
          requests.push('crossed boundary');
          return route.abort();
        });
        await p.clock.install();
        await p.goto(base + '/scope');
        await p.fill('#sensitive', 'private');
        await p.fill('#filename', 'private');
        await p.fill('#component', 'private');
        await p.fill('#draft', 'first');
        await p.clock.fastForward(600);
        await p.locator('#hint').filter({ hasText: 'Checked' }).waitFor();
        await p.locator('#plain').evaluate((form) =>
          form.insertAdjacentHTML('beforeend', '<input name="secret" type="password">')
        );
        await p.fill('#draft', 'second');
        await p.clock.fastForward(600);
        assertEquals(await p.locator('#badge').textContent(), '2 tabs');
        assertEquals(await p.locator('#live-notice').textContent(), 'Live');
        assertEquals(await p.locator('#protected').textContent(), 'Private');
        assertEquals(await p.locator('#files').textContent(), 'Upload');
        assertEquals(requests, ['elements=first']);
        assertEquals(errors, []);
      } finally {
        await browser.close();
      }
    },
  );

  Deno.test(engine.name() + ' · session settings use the same client with Mustache', async () => {
    const browser = await launch(engine);
    const p = await page(browser);
    try {
      const path = base + '/preferences';
      await p.goto(path);
      await p.fill('#name', 'Zoë & 夏 <draft>');
      await p.fill('#days', '0');
      await p.locator('#days-error').filter({ hasText: '1 to 60' }).waitFor();
      await p.fill('#days', '21');
      await notice(p, 'Zoë & 夏 <draft> · 21 days');
      assertEquals(await p.locator('draft').count(), 0);
      await capture(p, '06-preferences');
      await submit(p);
      await notice(p, 'Saved for this browser.');
      await p.reload();
      assertEquals(await p.inputValue('#name'), 'Zoë & 夏 <draft>');
      assertEquals(await p.inputValue('#days'), '21');
      const other = await page(browser, false);
      await other.goto(path);
      assertEquals(await other.inputValue('#name'), 'Robin');
      await other.fill('#days', '31');
      await native(other, 303);
      assertEquals(await other.inputValue('#days'), '31');
    } finally {
      await browser.close();
    }
  });

  Deno.test(
    engine.name() + ' · late feedback and an intervening writer leave newer input intact',
    async () => {
      const browser = await launch(engine);
      const a = await page(browser);
      const b = await page(browser, false);
      const errors = pageErrors(a);
      try {
        await write(b, 'Before');
        await a.goto(step(3));
        // Hold the first check after the real handler replies. Ignore abort in
        // this one request so the obsolete response actually reaches the client.
        await a.evaluate(() => {
          const original = globalThis.fetch;
          let first = true;
          globalThis.fetch = async (url, opts) => {
            if (!String(url).endsWith('/check') || !first) return original(url, opts);
            first = false;
            const reply = await original(url, { ...opts, signal: undefined });
            await new Promise((resolve) => {
              document.body.dataset.held = 'true';
              document.addEventListener('release', resolve, { once: true });
            });
            document.body.dataset.released = 'true';
            return reply;
          };
        });
        await a.fill('#published', '2025-02-29');
        await a.locator('body[data-held]').waitFor();
        await a.fill('#published', '2024-02-29');
        await notice(a, 'look valid');
        await a.evaluate(() => document.dispatchEvent(new Event('release')));
        await a.locator('body[data-released]').waitFor();
        await a.evaluate(() =>
          new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
        );
        assertEquals(await a.locator('#published-error').textContent(), '');
        assertStringIncludes(await a.locator('#notice').innerText(), 'look valid');

        const next = a.waitForResponse((r) => r.url() === book + '/check');
        await a.fill('#title', 'The first correction');
        await a.locator('#title').evaluate((input: HTMLInputElement) => input.setSelectionRange(4, 9));
        await next;
        await a.evaluate(() =>
          new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
        );
        assertEquals(await a.locator('#published-error').textContent(), '');
        assertEquals(
          await a.locator('#title').evaluate((
            e: HTMLInputElement,
          ) => [document.activeElement === e, e.selectionStart, e.selectionEnd]),
          [true, 4, 9],
        );

        // Hold the acknowledgement of an actual committed write. Type some
        // more, then have another browser make a second commit before delivery.
        const reply = Promise.withResolvers<void>(), release = Promise.withResolvers<void>();
        let count = 0;
        a.on('request', (req) => {
          if (req.method() === 'POST' && req.url() === step(3)) count++;
        });
        await a.route(step(3), async (route) => {
          if (route.request().method() !== 'POST') return route.continue();
          const response = await route.fetch();
          reply.resolve();
          await release.promise;
          await route.fulfill({ response });
        }, { times: 1 });
        await submit(a);
        await Promise.race([
          reply.promise,
          new Promise((_, reject) =>
            AbortSignal.timeout(8000).addEventListener('abort', () => reject(Error('No commit observed')))
          ),
        ]);
        await b.reload();
        const ours = await revision(b);
        assertEquals(await title(b), 'The first correction');
        await a.fill('#title', 'Still typing');
        await a.locator('form').evaluate((el: HTMLFormElement) => el.requestSubmit());
        await write(b, 'Another editor');
        assertNotEquals(await revision(b), ours);
        release.resolve();
        await a.locator('form:not([aria-busy])').waitFor();
        assertEquals(count, 1);
        assertEquals(await title(a), 'Still typing');
        assertEquals(await revision(a), ours);
        await submit(a);
        await notice(a, 'This book changed');
        await b.reload();
        assertEquals(await title(b), 'Another editor');
        assertEquals(errors, []);
      } finally {
        await browser.close();
      }
    },
  );

  Deno.test(engine.name() + ' · composition and a failed check leave Enter available to save', async () => {
    const browser = await launch(engine);
    const a = await page(browser);
    try {
      const posts: string[] = [];
      await a.route(book + '/check', (route) => route.abort('failed'));
      a.on('request', (req) => {
        if (req.method() === 'POST') posts.push(req.headers()['zev-form'] || 'native');
      });
      await a.clock.install();
      await a.goto(step(3));
      const before = await revision(a);
      const field = a.locator('#title');
      await field.focus();
      await field.dispatchEvent('compositionstart');
      await field.fill('夏');
      await a.clock.fastForward(600);
      assertEquals(posts, []);
      await field.fill('夏の庭');
      await field.dispatchEvent('compositionend');
      await a.clock.fastForward(600);
      await notice(a, 'Could not check');
      assertEquals(posts, ['check']);
      assertEquals(await revision(a), before);
      // Leaving a field commits the same edit. It must not repeat the check.
      await a.focus('#published');
      await a.clock.fastForward(600);
      await field.press('Enter');
      await notice(a, 'Saved.');
      assertEquals(posts, ['check', 'save']);
      assertNotEquals(await revision(a), before);
      await a.reload();
      assertEquals(await title(a), '夏の庭');
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · inline Save works independently of checking', async () => {
    const browser = await launch(engine);
    const a = await page(browser);
    const posts: string[] = [];
    try {
      // Keep the actual handler and form. Remove just the opt-in to checks.
      await a.route(step(3), async (route) => {
        const response = await route.fetch();
        const body = (await response.text()).replace(' data-zev-check="/books/1/check"', '');
        await route.fulfill({ response, body });
      }, { times: 1 });
      a.on('request', (r) => {
        if (r.method() === 'POST') posts.push(r.headers()['zev-form'] || 'native');
      });
      await a.clock.install();
      await a.goto(step(3));
      assertEquals(await a.locator('form[data-zev-check]').count(), 0);
      const r = await revision(a);
      await a.fill('#title', 'Save without checking');
      await a.clock.fastForward(500);
      assertEquals(posts, []);
      await submit(a);
      await notice(a, 'Saved.');
      assertNotEquals(await revision(a), r);
      await a.fill('#title', 'Newer draft');
      await a.clock.fastForward(500);
      assertEquals(await a.locator('#notice').textContent(), '');
      assertEquals(posts, ['save']);
      await a.reload();
      assertEquals(await title(a), 'Save without checking');
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · feedback can only update output text', async () => {
    const browser = await launch(engine);
    const a = await page(browser);
    try {
      await a.goto(step(3));
      const before = await revision(a);
      const csrf = await a.inputValue('[name=csrf]');
      const forged = `<form id="book">
        <input name="title" value="Replace the draft">
        <input name="csrf" type="hidden" value="Replace the token">
        <input name="revision" type="hidden" data-zev-revision value="Unrelated revision">
        <output id="title-error"></output><output id="author-error"></output><output id="published-error"></output>
        <output id="notice"><b>Message</b> only</output></form>`;
      await a.route(book + '/check', (route) =>
        route.fulfill({
          status: 200,
          contentType: 'text/html',
          headers: { 'zev-form': 'saved' },
          body: forged,
        }));
      await a.fill('#title', 'My own draft');
      await notice(a, 'Message only');
      assertEquals(await a.locator('#notice b').count(), 0);
      assertEquals(await revision(a), before);
      assertEquals(await title(a), 'My own draft');
      assertEquals(await a.inputValue('[name=csrf]'), csrf);

      // Even a matching 200 HTML form is not an acknowledgement by itself.
      await a.route(
        step(3),
        (route) => route.fulfill({ status: 200, contentType: 'text/html', body: forged }),
      );
      await submit(a);
      await notice(a, 'Save unconfirmed');
      assertEquals(await revision(a), before);
      assertEquals(await title(a), 'My own draft');
      assertEquals(await a.inputValue('[name=csrf]'), csrf);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · a lost acknowledgement never resubmits', async () => {
    const browser = await launch(engine);
    const a = await page(browser);
    const b = await page(browser, false);
    try {
      await write(b, 'Original');
      await a.goto(step(3));
      const before = await revision(a);
      let saves = 0;
      await a.route(step(3), async (route) => {
        if (route.request().method() !== 'POST') return route.continue();
        saves++;
        const reply = await route.fetch();
        assertEquals(reply.status(), 200);
        await route.abort('failed');
      });
      await a.fill('#title', 'Stored once');
      await submit(a);
      await notice(a, 'Save unconfirmed');
      assertEquals(await revision(a), before);
      await b.reload();
      assertEquals(await title(b), 'Stored once');
      assertNotEquals(await revision(b), before);
      await a.fill('#published', 'wrong');
      await a.locator('#published-error').filter({ hasText: 'real date' }).waitFor();
      assertStringIncludes(await a.locator('#notice').innerText(), 'Save unconfirmed');
      assertEquals(saves, 1);
    } finally {
      await browser.close();
    }
  });

  Deno.test(engine.name() + ' · several readers refresh independently after one write', async () => {
    const browser = await launch(engine);
    const b = await page(browser, false);
    const subscriptions: string[] = [];
    try {
      await write(b, 'First edition');
      const readers: Page[] = [];
      for (let n = 1; n <= 6; n++) {
        const p = await page(browser);
        p.on('response', (r) => {
          if (r.url() === book + '/title') subscriptions.push(String(n) + ' ' + r.status());
        });
        await p.goto(book);
        await latest(p, 'First edition');
        readers.push(p);
      }
      for (let n = 1; n <= 3; n++) {
        const newTitle = 'Revised edition ' + n;
        await write(b, newTitle);
        await Promise.all(readers.map((p) => latest(p, newTitle)));
      }
      assertEquals(subscriptions, readers.map((_, i) => (i + 1) + ' 200'));
      for (const p of readers) assertEquals(await title(p), 'First edition');
    } finally {
      await browser.close();
    }
  });
}
