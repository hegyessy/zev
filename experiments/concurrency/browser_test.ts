import { assert, assertEquals } from '@std/assert';
import type { Page, Route } from 'playwright';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';

const base = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4472');
const ready = (p: Page) => p.locator('[data-zev-state="connected"]').waitFor();
const saved = (p: Page, text: string) => p.locator('article').filter({ hasText: text }).waitFor();
const tally = (p: Page, id: string, n: number) =>
  p.locator('#' + id).filter({ hasText: new RegExp('^' + n + '$') }).waitFor();

async function capture(p: Page, name: string) {
  const dir = Deno.env.get('ZEV_STATION_VISUALS');
  for (const width of [1120, 375]) {
    await p.setViewportSize({ width, height: 850 });
    assert(
      await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
    );
    if (dir && p.context().browser()?.browserType().name() === 'chromium') {
      await p.screenshot({
        path: dir + '/' + name + '-' + width + '.png',
        fullPage: true,
      });
    }
  }
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(engine.name() + ' · two sessions and a second tab', async () => {
    const browser = await launch(engine);
    try {
      const a = await (await browser.newContext()).newPage();
      const b = await browser.newPage();
      const tab = await a.context().newPage();
      const errors = [a, b, tab].map(pageErrors);
      for (const p of [a, b, tab]) p.setDefaultTimeout(8000);
      await Promise.all([a.goto(base), b.goto(base)]);
      await tab.goto(base + '/log');
      await Promise.all([a, b, tab].map(ready));
      await capture(a, 'notes');
      const other = await tab.inputValue('#draft');
      const first = '# Dawn survey\n\nMeet at the east gate at 06:15.\n\n## Field kit\n- Binoculars\n- Water';
      await a.fill('#draft', first);
      await saved(b, 'east gate');
      const synced = async (p: Page, text: string) => {
        await p.locator('#sync').filter({ hasText: 'Synced' }).waitFor();
        assertEquals(await p.inputValue('#draft'), text);
      };
      await synced(a, first);
      await synced(b, first);
      // Force an edit from an obsolete revision. Type more while that POST
      // is outstanding and make the other user edit the very same line.
      const replies: number[] = [];
      let intercept: ((route: Route) => Promise<void>) | undefined;
      await a.route(base + '/', async (route) => {
        if (!intercept || route.request().headers()['x-zev-live']) return route.continue();
        const action = intercept;
        intercept = undefined;
        await action(route);
      });
      const hold = async (action: () => Promise<void>) => {
        const held = Promise.withResolvers<void>();
        const release = Promise.withResolvers<void>();
        intercept = async (route) => {
          held.resolve();
          await release.promise;
          await route.continue();
        };
        await action();
        await Promise.race([
          held.promise,
          a.waitForTimeout(3000).then(() => {
            throw Error('no edit');
          }),
        ]);
        return release.resolve;
      };
      a.on('response', (r) => {
        if (r.url() === base + '/' && !r.request().headers()['x-zev-live']) {
          replies.push(r.status());
        }
      });
      const select = (p: Page, start: number, end = start) =>
        p.locator('#draft').evaluate((el: HTMLTextAreaElement, range) => {
          el.focus();
          el.setSelectionRange(range[0], range[1]);
        }, [start, end]);
      // Both insert before the same character. Edit the sent run again
      // while its request is held. The unseen prefix must survive the ACK.
      await b.fill('#draft', 'ab');
      await saved(a, 'ab');
      await synced(a, 'ab');
      await select(a, 1);
      const insert = await hold(() => a.keyboard.insertText('X🌲'));
      await a.keyboard.press('Backspace');
      await a.keyboard.insertText('y');
      await select(b, 1);
      await b.keyboard.insertText('B');
      await saved(a, 'aBb');
      insert();
      await saved(b, 'aBXyb');
      await synced(a, 'aBXyb');
      await synced(b, 'aBXyb');
      assertEquals(replies.splice(0), [200, 200]);

      // A missing right anchor still requires a merge and retry.
      await select(a, 4);
      const missing = await hold(() => a.keyboard.insertText('!'));
      await select(b, 4, 5);
      await b.keyboard.press('Backspace');
      await a.locator('article').getByText('aBXy', { exact: true }).waitFor();
      missing();
      await saved(b, 'aBXy!');
      await synced(a, 'aBXy!');
      await synced(b, 'aBXy!');
      assertEquals(replies.splice(0), [409, 200]);
      await b.fill('#draft', first);
      await saved(a, 'east gate');
      await synced(a, first);
      await synced(b, first);
      const gate = first.indexOf('east');
      await select(a, gate, gate + 4);
      const release = await hold(() => a.keyboard.insertText('west'));
      await a.keyboard.insertText(' 🌲');
      await select(b, first.indexOf('Meet'));
      await b.keyboard.insertText('Team · ');
      await saved(a, 'Team · Meet');
      release();
      const merged = first.replace('Meet', 'Team · Meet').replace(
        'east',
        'west 🌲',
      );
      await saved(b, 'west 🌲');
      await synced(a, merged);
      await synced(b, merged);
      assertEquals(replies, [200, 200]);
      assertEquals(
        await a.locator('#draft').evaluate((el: HTMLTextAreaElement) => el.selectionStart),
        merged.indexOf(' gate'),
      );
      const water = merged.indexOf('Water');
      await select(a, water, water + 5);
      await b.locator('#marks i').waitFor();
      await b.locator('#marks b').waitFor();
      assertEquals(await tab.locator('#marks b').count(), 0);
      await capture(b, 'merged');
      const old = await b.locator('#marks b').innerText();
      await a.evaluate(() => {
        dispatchEvent(new Event('pagehide'));
        dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
      });
      await ready(a);
      await b.waitForFunction(
        (name) => {
          const mark = document.querySelector('#marks b');
          return mark && mark.textContent !== name && document.querySelector('#marks i') !== null;
        },
        old,
        { timeout: 4000 },
      );
      await select(a, water, water + 5);

      // Both replace Water. The server accepts Coffee first, then Tea.
      const later = await hold(() => a.keyboard.insertText('Tea'));
      await select(b, water, water + 5);
      await b.keyboard.insertText('Coffee');
      await saved(a, 'Coffee');
      later();
      const tea = merged.replace('Water', 'Tea');
      await b.locator('li').filter({ hasText: /^Tea$/ }).waitFor();
      await synced(a, tea);
      await synced(b, tea);

      // A deletes only the last letter, B replaces the entire word.
      await select(a, water + 3);
      const backspace = await hold(() => a.keyboard.press('Backspace'));
      await select(b, water, water + 3);
      await b.keyboard.insertText('Juice');
      await saved(a, 'Juice');
      backspace();
      const final = tea.slice(0, -1);
      await a.waitForResponse((r) =>
        r.url() === base + '/' && !r.request().headers()['x-zev-live'] && r.status() === 200
      );
      await synced(a, final);
      await b.waitForFunction(
        (text) => document.querySelector<HTMLTextAreaElement>('#draft')!.value === text,
        final,
      );
      await synced(b, final);
      assertEquals(await tab.inputValue('#draft'), other);
      // Lose an acknowledgement after commit. The browser keeps the text
      // visible, never silently duplicating an unconfirmed insertion.
      intercept = async (route) => {
        const response = await route.fetch();
        assertEquals(response.status(), 200);
        await route.abort();
      };
      await select(a, final.length);
      await a.keyboard.insertText('\n<script>bad()</script>');
      await saved(b, '<script>bad()</script>');
      await a.getByRole('alert').waitFor();
      assertEquals(
        await a.inputValue('#draft'),
        final + '\n<script>bad()</script>',
      );
      assertEquals(await b.locator('article script').count(), 0);
      await capture(a, 'unconfirmed');
      a.once('dialog', (dialog) => dialog.accept());
      await a.goto(base + '/poll');
      await b.locator('#marks b').waitFor({ state: 'detached' });
      await Promise.all([b, tab].map((p) => p.goto(base + '/poll')));
      await Promise.all([a, b, tab].map(ready));
      const initial = Number.parseInt(await b.innerText('#total'));
      const ridge = Number(await b.innerText('#ridge'));
      await Promise.all([a.click('[value=ridge]'), b.click('[value=lake]')]);
      await tally(tab, 'ridge', ridge + 1);
      await tab.click('[value=lake]');
      for (const p of [a, b, tab]) {
        await tally(p, 'ridge', ridge);
        await tally(p, 'lake', initial + 2 - ridge);
        assertEquals(await p.innerText('#total'), (initial + 2) + ' votes');
      }
      await capture(tab, 'poll');
      assertEquals(errors.flat(), []);
    } finally {
      await browser.close();
    }
  });
}

// Eight distinct sessions type continuously into the same gap. Interleaving
// depends on arrival order, but every character must survive exactly once.
Deno.test('Chromium · eight concurrent writers', async () => {
  const [engine] = engines(['chromium']);
  const browser = await launch(engine);
  try {
    const keys = Array.from('ABCDEFGH');
    const pages = await Promise.all(keys.map(() => browser.newPage()));
    const errors = pages.map(pageErrors);
    let accepted = 0, conflicts = 0;
    await Promise.all(pages.map(async (p) => {
      await p.goto(base + '/log');
      await ready(p);
      p.on('response', (r) => {
        if (r.request().method() !== 'POST' || r.request().headers()['x-zev-live']) return;
        if (r.status() === 200) accepted++;
        if (r.status() === 409) conflicts++;
      });
    }));
    await pages[0].fill('#draft', '·');
    const wait = (p: Page, n: number) =>
      p.waitForFunction(
        (length) => {
          const input = document.querySelector<HTMLTextAreaElement>('#draft')!;
          return input.value.length === length &&
            document.querySelector('#sync')!.textContent!.includes('Synced');
        },
        n,
        { timeout: 12000 },
      );
    await Promise.all(pages.map((p) => wait(p, 1)));
    await Promise.all(pages.map((p) => p.focus('#draft')));
    const start = performance.now();
    const count = 80;
    await Promise.all(pages.map(async (p, i) => {
      for (let j = 0; j < count; j++) {
        await p.keyboard.insertText(keys[i]);
        await p.waitForTimeout(45);
      }
    }));
    const typed = performance.now();
    await Promise.all(pages.map((p) => wait(p, 1 + keys.length * count)));
    const settled = performance.now();
    assertEquals(conflicts, 0);
    const values = await Promise.all(pages.map((p) => p.inputValue('#draft')));
    assertEquals(new Set(values).size, 1);
    assertEquals(Array.from(values[0]).sort(), Array.from('·' + keys.join('').repeat(count)).sort());
    await Promise.all(pages.map(async (page) => {
      await page.reload();
      await ready(page);
      assertEquals(await page.inputValue('#draft'), values[0]);
    }));
    assertEquals(errors.flat(), []);
    console.log({
      accepted,
      conflicts,
      typingMs: Math.round(typed - start),
      catchupMs: Math.round(settled - typed),
    });
  } finally {
    await browser.close();
  }
});

Deno.test('Chromium · checkpoint rollover, a late reader and removal', async () => {
  const browser = await launch(engines(['chromium'])[0]);
  try {
    const writer = await browser.newPage();
    const peer = await browser.newPage();
    const errors = [writer, peer].map(pageErrors);
    const observe = (p: Page, text: string) =>
      p.waitForFunction((value) =>
        document.querySelector<HTMLTextAreaElement>('#draft')!.value === value &&
        document.querySelector('#sync')!.textContent!.startsWith('Synced'), text);
    await writer.goto(base + '/log');
    await ready(writer);
    const start = '# Map 🌲\n\n- trail\n- river';
    await writer.fill('#draft', start);
    await observe(writer, start);
    // Rotate the checkpoint, then append enough entries for a late reader
    // to have a different HTTP snapshot from its first connected render.
    const big = '\n' + 'v'.repeat(3200);
    const more = '\n## Meadow\n- <em>🌲</em> & "sky"';
    const initial = start + big + more;
    await writer.keyboard.insertText(big);
    await observe(writer, start + big);
    await writer.keyboard.insertText(more);
    await observe(writer, initial);
    await peer.goto(base + '/log');
    await ready(peer);
    await observe(peer, initial);
    await peer.locator('[data-inserts]').waitFor({ state: 'attached' });
    assertEquals(await peer.textContent('article h2'), 'Map 🌲');
    assertEquals(await peer.textContent('article h3'), 'Meadow');
    assertEquals(await peer.locator('article li').allTextContents(), [
      'trail',
      'river',
      '<em>🌲</em> & "sky"',
    ]);
    assertEquals(await peer.locator('article em').count(), 0);
    await peer.locator('#draft').evaluate((el: HTMLTextAreaElement) => {
      el.focus();
      const at = el.value.indexOf('Meadow');
      el.setSelectionRange(at, at + 6);
    });
    await peer.keyboard.insertText('Ridge');
    await observe(writer, initial.replace('Meadow', 'Ridge'));
    await writer.locator('article h3').getByText('Ridge').waitFor();
    assert(!(await writer.locator('[data-zev-live]').innerHTML()).includes('Meadow'));
    assertEquals(errors.flat(), []);
  } finally {
    await browser.close();
  }
});

for (const delayed of ['left', 'right', 'ack']) {
  Deno.test('Chromium · adjacent edits with delayed ' + delayed, async () => {
    const browser = await launch(engines(['chromium'])[0]);
    const release = Promise.withResolvers<void>();
    try {
      const [a, b] = await Promise.all([browser.newPage(), browser.newPage()]);
      const errors = [a, b].map(pageErrors);
      const select = (p: Page, start: number, end = start) =>
        p.locator('#draft').evaluate((el: HTMLTextAreaElement, [s, e]) => {
          el.focus();
          el.setSelectionRange(s, e);
        }, [start, end]);
      for (const p of [a, b]) {
        p.setDefaultTimeout(4000);
        await p.goto(base);
        await ready(p);
      }
      await b.fill('#draft', 'westgate');
      await saved(a, 'westgate');
      await b.locator('#sync').filter({ hasText: 'Synced' }).waitFor();
      await select(b, 0);
      await a.locator('#marks b').waitFor();
      const held = Promise.withResolvers<void>();
      await a.route(base + '/', async (route) => {
        if (route.request().headers()['x-zev-live']) return route.continue();
        const response = delayed === 'ack' ? await route.fetch() : undefined;
        held.resolve();
        await release.promise;
        if (response) await route.fulfill({ response });
        else await route.continue();
      });
      if (delayed === 'ack') {
        await select(a, 8);
        // Let the local position settle. Blur before releasing the ACK
        // so sending a new cursor cannot incidentally refresh the marks.
        await a.waitForFunction(() => document.querySelector<HTMLInputElement>('#position')!.value !== '');
        await a.keyboard.insertText('X');
        await a.locator('#draft').blur();
        await saved(b, 'westgateX');
        await select(b, 9);
        await a.locator('#marks b').waitFor({ state: 'detached' });
        await a.evaluate(() =>
          new Promise<void>((done) => requestAnimationFrame(() => requestAnimationFrame(() => done())))
        );
        release.resolve();
        await a.locator('#marks b').waitFor();
      } else {
        const left = delayed === 'left';
        await select(a, left ? 0 : 4, left ? 4 : 8);
        await a.keyboard.insertText(left ? 'north' : 'door');
        await Promise.race([
          held.promise,
          a.waitForTimeout(2500).then(() => {
            throw Error('no edit');
          }),
        ]);
        await select(b, left ? 4 : 0, left ? 8 : 4);
        await b.keyboard.insertText(left ? 'door' : 'north');
        await saved(a, left ? 'westdoor' : 'northgate');
        release.resolve();
        await a.locator('#sync').filter({ hasText: 'Synced' }).waitFor();
        assertEquals(await a.inputValue('#draft'), 'northdoor');
        await saved(b, 'northdoor');
        assertEquals(await b.inputValue('#draft'), 'northdoor');
      }
      assertEquals(errors.flat(), []);
    } finally {
      release.resolve();
      await browser.close();
    }
  });
}
