// Manual raw EventSource evidence, separate from the live component
// browser suites. The caller owns the temporary HTTPS proxy and HTTP/1 backend.
import { assert, assertEquals } from '@std/assert';
import { type Browser, type BrowserContext, chromium, type Page, webkit } from 'playwright';
import { launch, sleep } from './harness.ts';

const tabs = 8;
const draft = 'Keep this unrelated draft across streamed updates';

interface Probe {
  source: EventSource;
  opened: boolean;
  version: number | null;
  firstStateMs: number | null;
  armedAt: number | null;
  updateMs: number | null;
  errors: number;
  malformed: number;
}
type ProbeWindow = Window & typeof globalThis & { __sseProxyProbe?: Probe };

interface OrdinaryResult {
  method: string;
  elapsed_ms: number;
  status: number | null;
  outcome: 'response' | 'timeout' | 'error';
  error?: string;
}

interface DirectComparison {
  observation_window_ms: number;
  navigation_protocols: string[];
  ready_tabs: number;
  opened_tabs: number;
  ordinary_get: OrdinaryResult;
  ordinary_get_after_streams_close: OrdinaryResult;
}

interface EngineReport {
  engine: string;
  browser_version: string;
  tabs: number;
  navigation_protocols: string[];
  ready_tabs: number;
  initial_state_ms: number[];
  ordinary_get: OrdinaryResult;
  ordinary_post: OrdinaryResult;
  update_version: number;
  update_observed_ms: number[];
  update_all_tabs_ms: number;
  retained_drafts: number;
  stream_errors: number;
  http1_comparison: DirectComparison;
}

async function closeSources(pages: Page[]): Promise<void> {
  await Promise.allSettled(
    pages.map((page) => page.evaluate(() => (window as ProbeWindow).__sseProxyProbe?.source.close())),
  );
}

async function withPages<T>(
  browser: Browser,
  base: string,
  inspect: (pages: Page[]) => Promise<T>,
): Promise<T> {
  let context: BrowserContext | undefined;
  const pages: Page[] = [];
  try {
    // The self-signed certificate exception is confined to this disposable context.
    context = await browser.newContext({ ignoreHTTPSErrors: true });
    // Navigate every shell before opening streams. Otherwise HTTP/1 stream slots
    // could block navigation and prevent observing the intended comparison.
    for (let index = 0; index < tabs; index++) {
      const page = await context.newPage();
      pages.push(page);
      const response = await page.goto(`${base}/browser`, { waitUntil: 'load', timeout: 15000 });
      assertEquals(response?.status(), 200, 'browser shell');
      await page.evaluate((value) => {
        const textarea = document.createElement('textarea');
        textarea.id = 'sse-proxy-unrelated-draft';
        textarea.value = value;
        document.body.append(textarea);
      }, draft);
    }
    for (const [index, page] of pages.entries()) {
      await page.evaluate((streamIndex) => {
        const started = performance.now();
        const source = new EventSource(`/events/${streamIndex}`);
        const probe: Probe = {
          source,
          opened: false,
          version: null,
          firstStateMs: null,
          armedAt: null,
          updateMs: null,
          errors: 0,
          malformed: 0,
        };
        (window as ProbeWindow).__sseProxyProbe = probe;
        source.addEventListener('open', () => probe.opened = true);
        source.addEventListener('error', () => probe.errors++);
        source.addEventListener('state', (event) => {
          try {
            const state = JSON.parse(event.data);
            if (!Number.isSafeInteger(state.version)) throw new Error('invalid version');
            probe.version = state.version;
            probe.firstStateMs ??= performance.now() - started;
            if (probe.armedAt !== null) probe.updateMs = performance.now() - probe.armedAt;
          } catch {
            probe.malformed++;
          }
        });
      }, index);
    }
    return await inspect(pages);
  } finally {
    // Close streams before pages/contexts, including partial setup and failures.
    await closeSources(pages);
    await Promise.allSettled(pages.map((page) => page.close()));
    await context?.close();
  }
}

async function protocol(page: Page): Promise<string> {
  return await page.evaluate(() =>
    (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming)?.nextHopProtocol ?? ''
  );
}

async function state(page: Page) {
  return await page.evaluate(() => {
    const probe = (window as ProbeWindow).__sseProxyProbe;
    if (!probe) throw new Error('missing EventSource probe');
    return {
      opened: probe.opened,
      version: probe.version,
      first_state_ms: probe.firstStateMs,
      update_ms: probe.updateMs,
      errors: probe.errors,
      malformed: probe.malformed,
      draft: (document.querySelector('#sse-proxy-unrelated-draft') as HTMLTextAreaElement)?.value,
    };
  });
}

async function ordinary(page: Page, method: 'GET' | 'POST', version = 0): Promise<OrdinaryResult> {
  return await page.evaluate(async ({ method, version }) => {
    const started = performance.now();
    try {
      const response = await fetch(method === 'GET' ? '/ping' : '/mutate', {
        method,
        signal: AbortSignal.timeout(2500),
        ...(method === 'POST'
          ? { headers: { 'content-type': 'application/json' }, body: JSON.stringify({ version, topics: 1 }) }
          : {}),
      });
      await response.text();
      return {
        method,
        elapsed_ms: performance.now() - started,
        status: response.status,
        outcome: 'response' as const,
      };
    } catch (error) {
      return {
        method,
        elapsed_ms: performance.now() - started,
        status: null,
        outcome: error instanceof DOMException && ['TimeoutError', 'AbortError'].includes(error.name)
          ? 'timeout' as const
          : 'error' as const,
        error: String(error),
      };
    }
  }, { method, version });
}

async function h2Checks(
  browser: Browser,
  base: string,
  mutate: (version: number) => Promise<void>,
  version: number,
) {
  return await withPages(browser, base, async (pages) => {
    const protocols = await Promise.all(pages.map(protocol));
    assert(protocols.every((value) => value === 'h2'), `expected HTTP/2 navigation: ${protocols}`);
    await Promise.all(pages.map((page) =>
      page.waitForFunction(
        () => typeof (window as ProbeWindow).__sseProxyProbe?.version === 'number',
        null,
        { timeout: 15000, polling: 50 },
      )
    ));
    const before = await Promise.all(pages.map(state));
    assert(
      before.every((value) => value.version === before[0].version),
      'all tabs see the same initial state',
    );
    assert(before[0].version !== version, 'update target must differ from the fixture version');
    const get = await ordinary(pages[0], 'GET');
    assertEquals(get.status, 200, 'ordinary GET while eight HTTP/2 streams are open');
    // A same-version mutation proves POST usability without satisfying the later
    // new-version update assertion. The callback then changes the durable state.
    const post = await ordinary(pages[0], 'POST', before[0].version!);
    assertEquals(post.status, 200, 'ordinary POST while eight HTTP/2 streams are open');
    await Promise.all(pages.map((page) =>
      page.evaluate(() => {
        const probe = (window as ProbeWindow).__sseProxyProbe!;
        probe.armedAt = performance.now();
        probe.updateMs = null;
      })
    ));
    const started = performance.now();
    await mutate(version);
    await Promise.all(pages.map((page) =>
      page.waitForFunction(
        (expected) => (window as ProbeWindow).__sseProxyProbe?.version === expected,
        version,
        { timeout: 15000, polling: 50 },
      )
    ));
    const elapsed = performance.now() - started;
    const after = await Promise.all(pages.map(state));
    assert(after.every((value) => value.draft === draft), 'unrelated drafts survive every streamed update');
    assert(after.every((value) => value.malformed === 0), 'every state frame contains a numeric version');
    return {
      navigation_protocols: protocols,
      ready_tabs: after.filter((value) => value.version === version).length,
      initial_state_ms: before.map((value) => value.first_state_ms!),
      ordinary_get: get,
      ordinary_post: post,
      update_version: version,
      update_observed_ms: after.map((value) => value.update_ms!),
      update_all_tabs_ms: elapsed,
      retained_drafts: after.filter((value) => value.draft === draft).length,
      stream_errors: after.reduce((sum, value) => sum + value.errors, 0),
    };
  });
}

async function h1Comparison(browser: Browser, base: string): Promise<DirectComparison> {
  return await withPages(browser, base, async (pages) => {
    const protocols = await Promise.all(pages.map(protocol));
    const windowMs = 3000;
    const started = performance.now();
    await sleep(windowMs);
    const observed = await Promise.all(pages.map(state));
    const elapsed = performance.now() - started;
    const get = await ordinary(pages[0], 'GET');
    await closeSources(pages);
    const recovered = await ordinary(pages[0], 'GET');
    assertEquals(recovered.status, 200, 'direct HTTP/1 ordinary GET recovers after streams close');
    // Browser connection pools vary. Report readiness and the bounded request
    // outcome, rather than baking a particular six-connection limit into a test.
    return {
      observation_window_ms: elapsed,
      navigation_protocols: protocols,
      ready_tabs: observed.filter((value) => value.version !== null).length,
      opened_tabs: observed.filter((value) => value.opened).length,
      ordinary_get: get,
      ordinary_get_after_streams_close: recovered,
    };
  });
}

/** Eight same-origin tabs in each real engine; both engines update fixture state. */
export async function runBrowserChecks(
  proxyBase: string,
  backendBase: string,
  mutate: (version: number) => Promise<void>,
  version: number,
) {
  const reports: EngineReport[] = [];
  for (const engine of [chromium, webkit]) {
    const browser = await launch(engine);
    try {
      const h2 = await h2Checks(browser, proxyBase, mutate, version);
      const http1 = await h1Comparison(browser, backendBase);
      reports.push({
        engine: engine.name(),
        browser_version: browser.version(),
        tabs,
        ...h2,
        http1_comparison: http1,
      });
      version++;
    } finally {
      await browser.close();
    }
  }
  return {
    probe: 'Synthetic raw EventSource. The live component client has its own tests.',
    version_after: version - 1,
    engines: reports,
  };
}
