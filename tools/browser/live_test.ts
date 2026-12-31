import { assertEquals, assertRejects, assertThrows } from '@std/assert';
import { cohort, connect, renderRegion } from './live.ts';

Deno.test('Live splices use code points, including emoji and combining marks', () => {
  const before = '<p>🌊e\u0301古</p>';
  const view = { base: 4, prefix: 6, insert: '時', suffix: 4 };
  assertEquals(renderRegion(before, view, 4), '<p>🌊e\u0301時</p>');
  assertEquals(renderRegion(before, {}, 4), before);
  assertThrows(() => renderRegion(before, view, 5));
  assertThrows(() => renderRegion(before, { ...view, suffix: 6 }, 4));
});

Deno.test('Live splice boundaries include whole surrogate pairs and reject overlapping spans', () => {
  for (const html of ['', 'a', '東京', '🌊🌊', '🌊a🌍b🌊', 'e\u0301👨‍👧🌍🪴🪴']) {
    const points = Array.from(html);
    for (let prefix = 0; prefix <= html.length + 1; prefix++) {
      for (let suffix = 0; suffix <= html.length + 1; suffix++) {
        const insert = '新🌊';
        const edit = () => renderRegion(html, { base: 2, prefix, suffix, insert }, 2);
        if (prefix + suffix > points.length) assertThrows(edit);
        else {
          const expected = points.slice(0, prefix).join('') + insert +
            points.slice(points.length - suffix).join('');
          assertEquals(edit(), expected);
        }
      }
    }
  }
});

Deno.test('Live row copies can reorder whole spans and reject broken references', () => {
  const before = 'A🌊bc';
  const read = (parts: (string | [number, number])[], units = 5) =>
    renderRegion(before, { base: 8, parts, units }, 8);
  assertEquals(read([[3, 2], '!', [1, 2]]), 'bc!🌊');
  assertThrows(() => read([[1, 1]], 1));
  assertThrows(() => read([[2, 1]], 1));
  assertThrows(() => read([[3, 3]], 3));
  assertThrows(() => read([[0, 3], [1, 2]]));
  assertThrows(() => read([[0, 1]]));
});

Deno.test('a failed mount closes its stream and all successfully mounted peers', async () => {
  const original = globalThis.fetch;
  let cancelled = 0, requests = 0;
  globalThis.fetch = (url, init) => {
    if (!init?.body) return Promise.resolve(new Response('<meta data-zev-csrf="token">'));
    const body = JSON.parse(String(init.body));
    assertEquals(body.regions, ['sidebar']);
    requests++;
    const view = String(url).endsWith('/1') ? { failed: true } : { html: '' };
    const frame = { connection: 'test', version: 0, regions: { sidebar: { instance: 1, ack: 0, ...view } } };
    return Promise.resolve(
      new Response(
        new ReadableStream({
          start(c) {
            c.enqueue(new TextEncoder().encode('event: zev-render\ndata: ' + JSON.stringify(frame) + '\n\n'));
          },
          cancel() {
            cancelled++;
          },
        }),
      ),
    );
  };
  try {
    await assertRejects(
      () =>
        cohort(
          4,
          (i) => connect('http://localhost/' + i, { region: 'sidebar' }),
          () => Promise.reject(Error('unexpected run')),
        ),
      Error,
      '/1 failed',
    );
    assertEquals(requests, 4);
    assertEquals(cancelled, 4);
  } finally {
    globalThis.fetch = original;
  }
});
