// Check the markup contract apart from timing. Use only a fixed harmless paragraph.
import { engines, launch } from '../../tools/browser/harness.ts';
for (const engine of engines(['chromium', 'webkit'])) {
  const browser = await launch(engine);
  try {
    for (const strict of [false, true]) {
      const page = await browser.newPage();
      try {
        await page.route('https://example.test/lab/', (route) =>
          route.fulfill({
            contentType: 'text/html',
            headers: strict ? { 'Content-Security-Policy': "require-trusted-types-for 'script'" } : {},
            body: '<!doctype html><title>Markup policy</title>',
          }));
        await page.goto('https://example.test/lab/');
        const result = await page.evaluate(() => {
          const html = '<p>Preview</p>';
          const parse = (doc: Document) => {
            const template = doc.createElement('template');
            try {
              template.innerHTML = html;
              return template.content.textContent;
            } catch (e) {
              return e instanceof TypeError ? 'rejected' : 'other error';
            }
          };
          return { shared: parse(document), fresh: parse(document.implementation.createHTMLDocument('')) };
        });
        console.log(JSON.stringify({ engine: engine.name(), strict, ...result }));
      } finally {
        await page.close();
      }
    }
  } finally {
    await browser.close();
  }
}
