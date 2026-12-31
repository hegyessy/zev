// Harness behaviour that needs no browser: engine selection and the stdin lifeline.
import { assertEquals, assertThrows } from '@std/assert';
import { engines } from './harness.ts';

function withBrowsers(value: string | undefined, check: () => void) {
  const previous = Deno.env.get('ZEV_TEST_BROWSERS');
  if (value === undefined) Deno.env.delete('ZEV_TEST_BROWSERS');
  else Deno.env.set('ZEV_TEST_BROWSERS', value);
  try {
    check();
  } finally {
    if (previous === undefined) Deno.env.delete('ZEV_TEST_BROWSERS');
    else Deno.env.set('ZEV_TEST_BROWSERS', previous);
  }
}
const names = (defaults: string[]) => engines(defaults).map((engine) => engine.name());

Deno.test('engines uses the defaults when ZEV_TEST_BROWSERS is unset or blank', () => {
  for (const value of [undefined, '', '  ']) {
    withBrowsers(value, () => assertEquals(names(['chromium', 'webkit']), ['chromium', 'webkit']));
  }
});

Deno.test('engines reads trimmed names from ZEV_TEST_BROWSERS', () => {
  withBrowsers(' webkit , chromium ', () => assertEquals(names(['firefox']), ['webkit', 'chromium']));
});

Deno.test('engines rejects settings that would register no or unknown tests', () => {
  for (const value of [',,,', 'chromium,', 'safari', 'constructor', 'toString']) {
    withBrowsers(value, () => assertThrows(() => names(['chromium'])));
  }
  withBrowsers(undefined, () => assertThrows(() => names([])));
});

// The holder runs from an unrelated directory, so it also proves that the
// explicit config resolves the pinned imports, as the Erlang harness relies on.
function holder(lifeline: boolean, stdin: 'piped' | 'null', holdMs: number) {
  return new Deno.Command(Deno.execPath(), {
    args: [
      'run',
      '--frozen',
      '--config',
      `${import.meta.dirname}/deno.json`,
      '-A',
      `${import.meta.dirname}/fixtures/lifeline.ts`,
    ],
    cwd: '/',
    env: { ZEV_TEST_LIFELINE: lifeline ? '1' : '', ZEV_TEST_HOLD_MS: String(holdMs) },
    stdin,
    stdout: 'piped',
    stderr: 'inherit',
  }).spawn();
}

async function untilPrinted(stream: ReadableStream<Uint8Array>, text: string) {
  const decoder = new TextDecoder();
  let seen = '';
  for await (const chunk of stream) {
    seen += decoder.decode(chunk, { stream: true });
    if (seen.includes(text)) return;
  }
  throw new Error(`exited before printing ${text}: ${seen}`);
}

Deno.test('the lifeline exits when the harness closes stdin', async () => {
  const child = holder(true, 'piped', 30000);
  await untilPrinted(child.stdout, 'READY');
  await child.stdin.close();
  assertEquals((await child.status).code, 70);
});

Deno.test('without ZEV_TEST_LIFELINE a closed stdin does not end the run', async () => {
  const child = holder(false, 'null', 300);
  await untilPrinted(child.stdout, 'READY');
  assertEquals((await child.status).code, 0);
});
