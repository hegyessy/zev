// Shared setup for the browser tests that tools/integration runs.
import {
  type Browser,
  type BrowserType,
  chromium,
  firefox,
  type LaunchOptions,
  type Page,
  webkit,
} from 'playwright';
import { assert } from '@std/assert';

// The Erlang harness sets ZEV_TEST_LIFELINE=1 and holds stdin open. If it closes
// stdin without stopping this process, exit so Playwright closes its browsers.
if (Deno.env.get('ZEV_TEST_LIFELINE') === '1') {
  (async () => {
    for await (const _ of Deno.stdin.readable) { /* the harness sends nothing */ }
    Deno.exit(70);
  })();
}

const engineTypes = new Map<string, BrowserType>([
  ['chromium', chromium],
  ['firefox', firefox],
  ['webkit', webkit],
]);

/** A setting the Erlang harness supplies, such as ZEV_TEST_BASE. */
export function env(name: string): string {
  const value = Deno.env.get(name);
  assert(value, `${name} is not set; the Erlang harness normally supplies it`);
  return value;
}

/**
 * Engines named in ZEV_TEST_BROWSERS (comma-separated), or the test's defaults
 * when it is unset or blank. Any other value must name only known engines, so a
 * mistaken setting fails the run instead of registering no tests.
 */
export function engines(defaults: string[]): BrowserType[] {
  const setting = Deno.env.get('ZEV_TEST_BROWSERS')?.trim();
  const names = setting ? setting.split(',').map((name) => name.trim()) : defaults;
  assert(names.length > 0, 'no browser engines selected');
  return names.map((name) => {
    const engine = engineTypes.get(name);
    assert(engine, `ZEV_TEST_BROWSERS names an unknown engine: '${name}'`);
    return engine;
  });
}

/** Headless browser; CHROMIUM_EXECUTABLE selects a local Chromium build. */
export function launch(
  engine: BrowserType,
  options: LaunchOptions = {},
): Promise<Browser> {
  const executablePath = engine.name() === 'chromium' ? Deno.env.get('CHROMIUM_EXECUTABLE') : undefined;
  return engine.launch({ headless: true, ...options, ...(executablePath ? { executablePath } : {}) });
}

/** Join the slash-separated paths supplied by the Erlang fixture. */
export function join(...parts: string[]): string {
  return parts.join('/');
}

export function exists(path: string): boolean {
  try {
    Deno.statSync(path);
    return true;
  } catch (error) {
    if (error instanceof Deno.errors.NotFound) return false;
    throw error;
  }
}

export function screenshotsDefault(name: string): string {
  return join(Deno.env.get('TMPDIR') || Deno.env.get('TMP') || '/tmp', name);
}

/** Collect uncaught page errors across navigation. */
export function pageErrors(page: Page): string[] {
  const errors: string[] = [];
  page.on('pageerror', (error) => errors.push(error.message));
  return errors;
}

/** 'blocked' when the browser refuses the response; otherwise its status and body. */
export function attempt(
  page: Page,
  url: string,
  init: { method?: string; headers?: Record<string, string>; body?: string },
) {
  return page.evaluate(async ({ url, init }) => {
    try {
      const response = await fetch(url, {
        ...init,
        credentials: 'include',
        signal: AbortSignal.timeout(10000),
      });
      return { status: response.status, body: await response.text() };
    } catch {
      return 'blocked' as const;
    }
  }, { url, init });
}

/** Install before the first navigation so CSP failures survive reloads. */
export async function cspViolations(page: Page): Promise<string[]> {
  const violations: string[] = [];
  await page.addInitScript(() =>
    document.addEventListener(
      'securitypolicyviolation',
      (event) => console.warn('CSP-VIOLATION:' + event.violatedDirective),
    )
  );
  page.on('console', (message) => {
    if (message.text().startsWith('CSP-VIOLATION:')) violations.push(message.text());
  });
  return violations;
}

export function navigations(page: Page): { count: number } {
  const state = { count: 0 };
  page.on('framenavigated', (frame) => {
    if (frame === page.mainFrame()) state.count++;
  });
  return state;
}

/** Poll an external driver acknowledgement or browser observation. */
export async function until(
  ready: () => boolean | Promise<boolean>,
  message: string,
  timeout = 12000,
): Promise<void> {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await ready()) return;
    await sleep(100);
  }
  throw new Error(message);
}

/** The Erlang driver sees a complete command only after the atomic rename. */
export async function signal(path: string, command: string): Promise<void> {
  await Deno.writeTextFile(`${path}.tmp`, command);
  await Deno.rename(`${path}.tmp`, path);
}

export function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
