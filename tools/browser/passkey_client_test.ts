import { assertEquals } from '@std/assert';
import { engines, launch } from './harness.ts';

const client = await Deno.readTextFile(new URL('../../apps/zev_passkey/priv/pass-key.js', import.meta.url));

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Passkey forms submit only fresh answers in ${engine.name()}`, async () => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      page.setDefaultTimeout(5000);
      await page.route('https://passkey.test/', (route) =>
        route.fulfill({
          contentType: 'text/html',
          body: `<pass-key mode="get" options='{"challenge":"YQ"}'><form>
          <input name="credential" type="hidden" value="stale">
          <input name="name" value="Ada"><input name="submit"><button>Continue</button>
          <output data-pass-key-status role="status"></output></form></pass-key>`,
        }));
      await page.goto('https://passkey.test/');
      await page.evaluate(() => {
        const form = document.querySelector('form')!;
        const field = form.querySelector<HTMLInputElement>('[name=credential]')!;
        Object.defineProperty(window, 'PublicKeyCredential', { value: {} });
        let calls = 0;
        Object.defineProperty(navigator, 'credentials', {
          value: {
            get() {
              if (++calls === 2) throw new DOMException('cancelled', 'NotAllowedError');
              return Promise.resolve({ toJSON: () => ({ id: 'fresh' }) });
            },
            create({ publicKey }: CredentialCreationOptions) {
              return Promise.resolve({ toJSON: () => ({ id: publicKey!.user.name }) });
            },
          },
        });
        form.addEventListener('submit', (event) => {
          event.preventDefault();
          const line = document.createElement('p');
          line.textContent = event.submitter?.tagName + ' ' + field.value;
          document.body.append(line);
        });
      });
      await page.addScriptTag({ content: client });
      await page.locator('button').click();
      await page.locator('p').waitFor();
      assertEquals(await page.locator('p').allTextContents(), ['BUTTON {"id":"fresh"}']);
      await page.locator('button').click();
      await page.getByText(/Cancelled or timed out/).waitFor();
      assertEquals(await page.locator('[name=credential]').inputValue(), '');
      await page.locator('pass-key').evaluate((el) => {
        el.setAttribute('mode', 'create');
        el.setAttribute('options', JSON.stringify({ challenge: 'YQ', user: { id: 'YQ' } }));
      });
      await page.locator('button').click();
      await page.locator('p').nth(1).waitFor();
      assertEquals(await page.locator('p').allTextContents(), [
        'BUTTON {"id":"fresh"}',
        'BUTTON {"id":"Ada"}',
      ]);
    } finally {
      await browser.close();
    }
  });
}
