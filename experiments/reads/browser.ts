// Real Live forms on the same stream. Keep the stopwatch in the browser so
// Playwright's locator polling never contributes to input-to-result latency.
import { assert, assertEquals } from '@std/assert';
import type { Page } from 'playwright';
import { engines, launch, pageErrors, sleep } from '../../tools/browser/harness.ts';
import { start } from './lab.ts';

const regions = ['search', 'report'] as const;
type Region = typeof regions[number];

async function open(page: Page, url: string) {
  await page.goto(url);
  for (const id of regions) {
    await page.locator(`[data-zev-state=connected] #${id}[data-status=idle]`)
      .waitFor();
  }
}

async function observe(page: Page) {
  await page.evaluate((ids) => {
    for (const id of ids) {
      const view = () => document.getElementById(id)!;
      const root = view().closest('[data-zev-live]')!;
      root.addEventListener(id === 'search' ? 'input' : 'submit', () => {
        const input = document.querySelector<HTMLInputElement>(`#${id}-q`)!;
        performance.mark(`${id}:start:${input.value}`);
      }, true);
      root.addEventListener('zev:updated', () => {
        const { status, query } = view().dataset;
        performance.mark(`${id}:${status}:${query}`);
        // First animation frame with a visible current answer, before paint.
        if (status !== 'ready') return;
        requestAnimationFrame(() => {
          const result = document.getElementById(`${id}-result`);
          if (
            view().dataset.status === 'ready' &&
            view().dataset.query === query &&
            result?.getClientRects().length && result.innerText.startsWith(query + ' ')
          ) {
            performance.mark(`${id}:frame:${query}`);
          }
        });
      });
    }
  }, regions);
}

async function run(page: Page, id: Region, query: string) {
  await page.locator(`#${id}-q`).fill(query);
  if (id === 'report') {
    await page.locator('[aria-busy=false] #report-run').click();
  }
}

async function state(page: Page, id: Region, status: string, query?: string) {
  const filter = query === undefined ? '' : `[data-query="${query}"]`;
  await page.locator(`#${id}[data-status="${status}"]${filter}`).waitFor();
  if (status === 'ready') {
    const result = page.locator(`#${id}-result`);
    assert(await result.isVisible() && (await result.innerText()).startsWith(query + ' '));
  }
}

async function draft(page: Page, text: string) {
  assertEquals(
    await page.locator('#search-q').evaluate((
      el: HTMLInputElement,
    ) => [el.value, document.activeElement === el]),
    [text, true],
  );
}

async function trial(page: Page, asyncReads: boolean, report: string) {
  await page.evaluate(() => performance.clearMarks());
  await run(page, 'search', 'old');
  await run(page, 'report', report);
  await run(page, 'search', 'new');
  await draft(page, 'new');
  // Allow both 350 ms reads to finish, even if superseded. Also wait for
  // fresh frame marks so a previous trial's ready state can never suffice.
  await sleep(450);
  await page.waitForFunction(
    (q) =>
      performance.getEntriesByName('search:frame:new').length &&
      performance.getEntriesByName('report:frame:' + q).length,
    report,
  );
  await state(page, 'search', 'ready', 'new');
  await state(page, 'report', 'ready', report);
  await draft(page, 'new');
  const times = await page.evaluate(() =>
    Object.fromEntries(
      performance.getEntriesByType('mark').reverse().map((
        m,
      ) => [m.name, m.startTime]),
    )
  );
  const old = times['search:start:old'],
    search = times['search:start:new'],
    submit = times['report:start:' + report];
  const reportFrame = times['report:frame:' + report];
  assert(old <= submit && submit <= search);
  const stale = times['search:ready:old'] >= search;
  if (asyncReads) {
    assert(!stale);
    assert(times['search:loading:old'] >= old);
    assert(times['search:loading:new'] >= search);
    assert(times['report:loading:' + report] >= submit);
  }
  return {
    edit_gap_ms: search - old,
    search_ms: times['search:frame:new'] - search,
    report_ms: reportFrame - submit,
    search_loading_ms: asyncReads ? times['search:loading:new'] - search : null,
    report_loading_ms: asyncReads ? times['report:loading:' + report] - submit : null,
    old_render_after_edit: stale,
    search_first: times['search:frame:new'] < reportFrame,
  };
}

async function lifecycle(page: Page, url: string) {
  await run(page, 'search', 'é'.repeat(80));
  await state(page, 'search', 'ready', 'é'.repeat(80));
  const input = page.locator('#report-q');
  const checkDraft = async () => {
    assertEquals(await input.evaluate((e: HTMLInputElement) => [e.value, e === document.activeElement]), [
      'draft',
      true,
    ]);
  };
  await run(page, 'report', 'slow');
  await state(page, 'report', 'loading', 'slow');
  await input.fill('draft');
  await state(page, 'report', 'ready', 'slow');
  await checkDraft();
  await run(page, 'report', 'timeout');
  await state(page, 'report', 'loading', 'timeout');
  await input.fill('draft');
  await server.command('kill');
  await state(page, 'report', 'idle');
  await checkDraft();
  await run(page, 'report', 'slow');
  await state(page, 'report', 'loading', 'slow');
  await input.fill('draft');
  await server.command('deny');
  for (const id of regions) await state(page, id, 'denied');
  await checkDraft();
  await server.command('allow');
  await sleep(400);
  await state(page, 'report', 'denied');
  await checkDraft();

  await run(page, 'report', 'timeout');
  await state(page, 'report', 'loading', 'timeout');
  await input.fill('draft');
  assertEquals((await server.command('drop')).dropped, 1);
  await state(page, 'report', 'idle');
  await checkDraft();
  // Zev revalidates search changes on reconnect. Report submissions stay idle.
  await state(page, 'search', 'ready', 'é'.repeat(80));
  await state(page, 'report', 'idle');
  await checkDraft();

  await page.evaluate(() => performance.clearMarks());
  await run(page, 'report', 'old');
  await state(page, 'report', 'loading', 'old');
  await run(page, 'report', 'new');
  await state(page, 'report', 'ready', 'new');
  await sleep(450);
  await state(page, 'report', 'ready', 'new');

  assertEquals(await page.evaluate(() => performance.getEntriesByName('report:ready:old').length), 0);
  for (const id of regions) {
    await run(page, id, 'fail');
    await state(page, id, 'failed');
    await run(page, id, 'retry');
    await state(page, id, 'ready', 'retry');
    await run(page, id, 'timeout');
    await state(page, id, 'loading', 'timeout');
    if (id === 'report') {
      const search = page.locator('#search-q');
      await search.fill('');
      await search.pressSequentially('focus');
      await draft(page, 'focus');
      await state(page, 'search', 'ready', 'focus');
      await draft(page, 'focus');
      assertEquals(
        await page.locator('#report').getAttribute('data-status'),
        'loading',
      );
    }
    await state(page, id, 'timeout');
    await run(page, id, 'recovered');
    await state(page, id, 'ready', 'recovered');
    await run(page, id, 'slow');
    await state(page, id, 'loading', 'slow');
    await page.locator(`[aria-busy=false] #${id}-cancel`).click();
    await state(page, id, 'cancelled');
    await sleep(450);
    await state(page, id, 'cancelled');
  }
  for (const id of regions) {
    await run(page, id, 'timeout');
    await state(page, id, 'loading', 'timeout');
  }
  await page.goto('about:blank');
  await open(page, url);
  for (const id of regions) {
    await run(page, id, 'fresh');
    await state(page, id, 'ready', 'fresh');
  }
}

const server = await start();
try {
  for (const engine of engines(['chromium', 'webkit'])) {
    const browser = await launch(engine);
    try {
      for (const mode of ['sync', 'otp', 'helper', 'replace', 'drain']) {
        const url = server.origin + '/' + mode;
        const page = await browser.newPage();
        page.setDefaultTimeout(8000);
        const errors = pageErrors(page);
        await open(page, url);
        await observe(page);
        const metrics = [];
        for (let i = 0; i < 7; i++) {
          // Alternate equally costly filters to force a render in sync mode too.
          metrics.push(
            await trial(page, mode !== 'sync', i % 2 ? 'old' : 'slow'),
          );
        }
        if (mode !== 'sync') await lifecycle(page, url);
        await page.close();
        assertEquals(errors, []);
        console.log(
          JSON.stringify({ engine: engine.name(), mode, metrics, errors }),
        );
      }
    } finally {
      await browser.close();
    }
  }
} finally {
  await server.stop();
}
