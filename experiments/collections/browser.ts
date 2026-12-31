// Browser correctness and synchronous client cost. The timer in the lab's
// Live client excludes network waits, Playwright work and subsequent paint.
import { assert, assertEquals } from '@std/assert';
import type { Page } from 'playwright';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';
import { isolated, key, origin, start } from '../commons/lab.ts';
import { cohort, connect } from '../commons/live.ts';

declare global {
  var keyTimes: number[];
  var stages: number[][] | undefined;
}

type Server = Awaited<ReturnType<typeof start>>;
const mode = Deno.env.get('COLLECTIONS');
const connected = (page: Page) => page.locator('[data-zev-state=connected]').waitFor();
const at = (page: Page, id: string, version: number) =>
  page.locator(`#${id}[data-version="${version}"]`).waitFor({ state: 'attached' });

// Compare the visible row order, content, revisions, form identity and hidden
// write targets with a fresh authenticated HTTP render, excluding local drafts.
async function fresh(page: Page, id: string) {
  const [current, expected] = await page.evaluate(async (id) => {
    const res = await fetch(location.href, { cache: 'no-store' });
    if (res.status !== 200) throw Error('fresh read ' + res.status);
    const html = new DOMParser().parseFromString(await res.text(), 'text/html');
    return [document, html].map((doc) => {
      const list = doc.getElementById(id)!;
      return {
        role: list.dataset.role,
        version: list.dataset.version,
        rows: Array.from(list.querySelectorAll('article'), (row) => [
          row.id,
          row.parentElement!.id,
          row.dataset.rev,
          row.textContent,
          ...Array.from(row.querySelectorAll('form,input,button'), (el) => [
            el.id,
            el.getAttribute('name'),
            el.matches('input:not([type=hidden])') ? null : el.getAttribute('value'),
          ]),
        ]),
      };
    });
  }, id);
  assert(expected.rows.length > 0);
  assertEquals(current, expected);
}

async function edit(page: Page, field: string, row: string) {
  let draft = 'Draft café 🌊';
  await page.fill(field, draft);
  const saved = await page.evaluateHandle(({ field, row }) => {
    const input = document.querySelector<HTMLInputElement>(field)!;
    const box = document.getElementById('inbox');
    input.setSelectionRange(1, 5, 'backward');
    if (box) input.scrollIntoView({ block: 'center' });
    else scrollTo(0, 80);
    return { input, field, item: document.querySelector(row)!, row, top: box?.scrollTop ?? scrollY };
  }, { field, row });
  const retained = async () => {
    const state = await saved.evaluate(({ input, field, item, row, top }) => ({
      same: document.querySelector(field) === input && document.querySelector(row) === item &&
        document.activeElement === input,
      selection: [input.selectionStart, input.selectionEnd, input.selectionDirection],
      value: input.value,
      scroll: top > 0 && (document.getElementById('inbox')?.scrollTop ?? scrollY) === top,
    }));
    assertEquals(state, { same: true, selection: [1, 5, 'backward'], value: draft, scroll: true });
  };
  const compose = async () => {
    draft = await saved.evaluate(({ input }) => {
      input.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
      input.value += '東京';
      input.setSelectionRange(1, 5, 'backward');
      input.dispatchEvent(new InputEvent('input', { bubbles: true, isComposing: true, data: '東京' }));
      return input.value;
    });
  };
  const removed = async () => {
    assert(await saved.evaluate(({ input }) => !input.isConnected && document.activeElement !== input));
    assert(
      !await page.evaluate(
        (text) => [...document.querySelectorAll('input')].some((el) => el.value === text),
        draft,
      ),
    );
    await saved.dispose();
  };
  return { retained, removed, compose };
}

async function measure(page: Page, rounds: number, step: (i: number) => Promise<void>) {
  for (let i = 0; i < 4; i++) await step(i);
  await page.evaluate(() => globalThis.keyTimes.length = 0);
  for (let i = 0; i < rounds; i++) await step(i);
  const times = await page.evaluate(() => [...globalThis.keyTimes]);
  assertEquals(times.length, rounds);
  assert(times.every((n) => Number.isFinite(n) && n >= 0));
  const sorted = times.toSorted((a, b) => a - b);
  const p = (n: number) => +sorted[Math.ceil(n * rounds) - 1].toFixed(3);
  const stages = await page.evaluate(
    (n) => globalThis.stages?.slice(-n).map((row) => row.slice(1).map((end, i) => +(end - row[i]).toFixed(3))),
    rounds,
  );
  if (stages) assert(stages.length === rounds && stages.every((s) => s.length === 9));
  return {
    stages,
    times: rounds > 40 ? times.map((n) => +n.toFixed(3)) : undefined,
    updates: rounds,
    total_ms: +times.reduce((a, b) => a + b).toFixed(3),
    p50_ms: p(.50),
    p95_ms: p(.95),
  };
}

async function board(page: Page) {
  await page.goto(origin + '/board');
  await connected(page);
  await page.fill('#key', key);
  await page.click('#unlock button');
  await page.locator('#board[data-role=editor]').waitFor();
  await connected(page);
  await cohort(64, () => connect('/board', true), async (peers) => {
    await Promise.all(peers.map((p, i) => p.send('create', { title: 'Field task ' + i + ' 🌊' })));
    await at(page, 'board', 70);
  });
  await fresh(page, 'board');
  const held = await edit(page, '#title', '#task-1');
  const peer = await connect('/board', true);
  try {
    let version = 70;
    const cost = await measure(page, 24, async (i) => {
      const to = i % 2 === 0 ? 'doing' : 'todo';
      await peer.send('move', { id: '1', rev: peer.field('task-1', 'rev'), to });
      await at(page, 'board', ++version);
      assertEquals(await page.locator('#' + to + ' #task-1').count(), 1);
      await held.retained();
    });
    await fresh(page, 'board');
    return cost;
  } finally {
    await peer.close();
  }
}

async function inbox(page: Page, server: Server) {
  const send = (op: string) => server.command('inbox ' + op);
  async function change(op: string) {
    const result = await send(op);
    assert(!('error' in result), op);
    await at(page, 'inbox', result.version);
    return result;
  }
  await page.goto(origin + '/inbox');
  await connected(page);
  await fresh(page, 'inbox');
  if (Deno.env.get('TOUCH_FORMS') === '1') {
    await page.evaluate(() => {
      document.querySelector('[data-zev-live]')!.addEventListener('zev:updating', (event) => {
        const fragment: DocumentFragment = (event as CustomEvent).detail.fragment;
        for (const form of fragment.querySelectorAll('form')) void form.id;
      });
    });
  }
  let added = 0;
  const rounds = Deno.env.get('SUSTAIN') === '1' ? 240 : 40;
  const cost = await measure(page, rounds, async (i) => {
    i %= 40;
    switch (i % 4) {
      case 0:
        await change('update ' + (i + 2));
        break;
      case 1:
        await change('move ' + (110 - i));
        break;
      case 2:
        added = (await change('add')).id;
        break;
      case 3:
        await change('delete ' + added);
        break;
    }
  });
  // Outside the timer. Check whether distinct template documents remain
  // reachable once Chromium collects garbage, while this page is still live.
  let memory;
  if (rounds > 40 && page.context().browser()?.browserType().name() === 'chromium') {
    const session = await page.context().newCDPSession(page);
    const before = await session.send('Memory.getDOMCounters');
    await session.send('HeapProfiler.collectGarbage');
    memory = { before, after: await session.send('Memory.getDOMCounters') };
    await session.detach();
  }
  await fresh(page, 'inbox');
  const held = await edit(page, '#draft-51', '#row-51');
  await change('update 51');
  await held.retained();
  await change('move 51');
  assertEquals(await page.locator('#inbox article').first().getAttribute('id'), 'row-51');
  await held.retained();

  // A frame arriving mid-composition may update the baseline, but the DOM
  // waits for compositionend. Deliver two distinct frames before that event.
  const before = await page.locator('#inbox').getAttribute('data-version');
  await held.compose();
  let last = 0;
  for (const op of ['update 51', 'move 80']) {
    const count = await page.evaluate(() => globalThis.keyTimes.length);
    last = (await send(op)).version;
    await page.waitForFunction((n) => globalThis.keyTimes.length > n, count);
    assertEquals(await page.locator('#inbox').getAttribute('data-version'), before);
  }
  await page.locator('#draft-51').dispatchEvent('compositionend');
  await at(page, 'inbox', last);
  await held.retained();
  await fresh(page, 'inbox');

  await page.evaluate(() => globalThis.dispatchEvent(new Event('cut-live')));
  await page.locator('[data-zev-state=connecting]').waitFor();
  const offline = await send('move 51');
  await connected(page);
  await at(page, 'inbox', offline.version);
  await held.retained();
  await fresh(page, 'inbox');
  await change('delete 51');
  await held.removed();
  assertEquals(await page.locator('#row-51').count(), 0);

  const reset = await edit(page, '#draft-53', '#row-53');
  await change('reset');
  await reset.removed();
  await fresh(page, 'inbox');
  const odd = await page.locator('#inbox article').evaluateAll((rows) =>
    rows.map((row) => +row.id.slice(4)).find((id) => id % 2)!
  );
  const privateDraft = await edit(page, '#draft-' + odd, '#row-' + odd);
  await change('downgrade');
  await privateDraft.removed();
  assertEquals(await page.locator('#row-' + odd).count(), 1);
  assertEquals(await page.locator('#inbox input').count(), 0);
  assert(!((await page.locator('#inbox').textContent()) ?? '').includes('Internal'));
  await fresh(page, 'inbox');
  await send('revoke');
  await page.locator('[data-zev-state=ended]').waitFor();
  assertEquals(await page.locator('#inbox').count(), 0);
  assertEquals(await page.evaluate(async () => (await fetch(location.href)).status), 403);
  return { ...cost, memory };
}

for (const engine of engines(['chromium', 'webkit'])) {
  await isolated(async (dir) => {
    const server = await start(dir);
    try {
      const browser = await launch(engine);
      try {
        const page = await browser.newPage();
        page.setDefaultTimeout(10000);
        const errors = pageErrors(page);
        const result = {
          engine: engine.name(),
          mode,
          board: await board(page),
          inbox: await inbox(page, server),
        };
        assertEquals(errors, []);
        console.log(JSON.stringify(result));
      } finally {
        await browser.close();
      }
    } finally {
      await server.stop();
    }
  });
}
