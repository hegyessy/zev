// Repeat a fixed parse in a new page per arm. Only the access between parses differs.
import { engines, launch } from '../../tools/browser/harness.ts';
import { assertEquals } from '@std/assert';

for (const engine of engines(['chromium', 'webkit'])) {
  const browser = await launch(engine);
  try {
    const page = await browser.newPage();
    for (const arm of ['none', 'nodeType', 'native', 'childNodes', 'elements', 'getAttribute', 'formId']) {
      await page.goto('data:text/html,<!doctype html><title>' + arm + '</title>');
      const times = await page.evaluate((arm) => {
        const markup = Array.from(
          { length: 120 },
          (_, i) =>
            '<article><form id="f' + i + '"><label>Ticket</label><input name="draft"></form></article>',
        ).join('');
        const result = [];
        const get = Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType')!.get!;
        for (let round = 0; round < 44; round++) {
          const fragment = document.createElement('template');
          const start = performance.now();
          fragment.innerHTML = markup;
          const elapsed = performance.now() - start;
          if (round >= 4) result.push(+elapsed.toFixed(3));
          for (const form of fragment.content.querySelectorAll('form')) {
            if (arm === 'nodeType') void form.nodeType;
            if (arm === 'native') get.call(form);
            if (arm === 'elements') void form.elements;
            if (arm === 'getAttribute') form.getAttribute('id');
            if (arm === 'formId') void form.id;
          }
          if (arm === 'childNodes') {
            for (const el of fragment.content.querySelectorAll('article,label,input')) void el.childNodes;
          }
        }
        return result;
      }, arm);
      assertEquals(times.length, 40);
      console.log(JSON.stringify({ engine: engine.name(), arm, times }));
    }
  } finally {
    await browser.close();
  }
}
