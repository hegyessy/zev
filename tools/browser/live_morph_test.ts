import { assertEquals } from '@std/assert';
import { Buffer } from 'node:buffer';
import { engines, launch, pageErrors } from './harness.ts';

const morph = await Deno.readTextFile(new URL('../../apps/zev_live/priv/zev-morph.js', import.meta.url));
const live = await Deno.readTextFile(new URL('../../apps/zev_live/priv/zev-live.js', import.meta.url));
type MorphGlobal = typeof globalThis & {
  ZevMorph: { patch(content: Element, fragment: DocumentFragment): void };
  scriptRuns?: number;
};

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`live DOM reconciliation: ${engine.name()}`, async (test) => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.setContent('<div id="outside"></div><main></main>');
      await page.addScriptTag({ content: morph });

      await test.step('text, comments, attributes, listeners, insertion and removal', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML = '<button class="old" title="remove">old<!--old--></button><aside>gone</aside>';
          const button = root.firstChild!;
          const text = button.firstChild;
          const comment = button.lastChild;
          let clicks = 0;
          button.addEventListener('click', () => clicks++);
          const target = document.createElement('template');
          target.innerHTML = '<p>inserted</p><button class="new" disabled>new<!--new--></button>tail';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          button.dispatchEvent(new Event('click'));
          return {
            markup: root.innerHTML,
            expected: target.innerHTML,
            button: root.querySelector('button') === button,
            text: button.firstChild === text,
            comment: button.lastChild === comment,
            clicks,
          };
        });
        assertEquals(result, {
          ...result,
          markup: result.expected,
          button: true,
          text: true,
          comment: true,
          clicks: 1,
        });
      });

      await test.step('keys survive reorder, replaced ancestors, reparenting and ancestor inversion', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML = '<section id="a"><div id="b"><button id="leaf">old</button></div></section>' +
            '<div><input id="field" name="name"></div><p id="last">last</p>';
          const retained = [...root.querySelectorAll('[id]')];
          const target = document.createElement('template');
          target.innerHTML = '<article><input id="field" name="name" value="new"></article>' +
            '<p id="last">first</p><div id="b"><section id="a"></section><button id="leaf">new</button></div>';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          const first = retained.every((node) => root.querySelector(`#${node.id}`) === node);
          // Visit the obsolete wrapper first: its detached keyed descendant
          // must remain available when the new wrapper is reached later.
          target.innerHTML =
            '<header>new</header><footer><input id="field" name="name" value="again"></footer>';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            first,
            second: root.querySelector('#field') === retained.find((node) => node.id === 'field'),
            markup: root.innerHTML,
            expected: target.innerHTML,
          };
        });
        assertEquals(result, { ...result, first: true, second: true, markup: result.expected });
      });

      await test.step('a departing row leaves its adjacent siblings in place', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          const first = '<p id="first">First</p>';
          const rest = '<p id="second">Second</p><p id="third">Third</p>';
          const lanes = (left: string, right: string) =>
            `<section id="left">${left}</section><section id="right">${right}</section>`;
          const target = document.createElement('template');
          return ['', first].map((destination) => {
            root.innerHTML = lanes(first + rest, '');
            const row = root.querySelector('#first');
            target.innerHTML = lanes(rest, destination);
            const changes = new MutationObserver(() => {});
            changes.observe(root, { childList: true, subtree: true });
            (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
            const inserted = changes.takeRecords().flatMap((r) => [...r.addedNodes]);
            changes.disconnect();
            return {
              order: root.innerHTML === target.innerHTML,
              inserted: inserted.map((node) => node === row),
            };
          });
        });
        assertEquals(result, [{ order: true, inserted: [] }, { order: true, inserted: [true] }]);
      });

      await test.step('duplicate and incompatible IDs never transfer identity', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML = '<p id="dup"><b id="child">keep</b></p><p id="dup">other</p>' +
            '<button id="kind">old</button><input id="type" name="x"><input id="name" name="old">' +
            '<i id="target-dup">old</i><b id="outside">inside</b><a id="namespace">html</a>' +
            '<p id="deep">old</p>';
          const old = [...root.querySelectorAll('[id]')];
          const outside = document.querySelector('#outside');
          const target = document.createElement('template');
          target.innerHTML = '<p id="dup"><b id="child">kept</b></p>' +
            '<a id="kind">new</a><input id="type" name="x" type="number"><input id="name" name="new">' +
            '<i id="target-dup">one</i><i id="target-dup">two</i><b id="outside">updated</b>' +
            '<svg><a id="namespace">svg</a></svg><p id="deep">new</p>' +
            '<template><template><p id="deep">duplicate</p></template></template>';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            replaced: old.filter((node) => !['child', 'outside'].includes(node.id)).every((node) =>
              !root.contains(node)
            ),
            retained: old.filter((node) => ['child', 'outside'].includes(node.id)).every((node) =>
              root.contains(node)
            ),
            outside: document.querySelector('#outside') === outside,
            markup: root.innerHTML,
            expected: target.innerHTML,
          };
        });
        assertEquals(result, {
          ...result,
          replaced: true,
          retained: true,
          outside: true,
          markup: result.expected,
        });
      });

      await test.step('SVG namespaced attributes and nested template content', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML =
            '<svg><use id="icon" xlink:href="#old" xmlns:xlink="http://www.w3.org/1999/xlink"/>' +
            '</svg><template id="template"><p id="inside">old</p><template><b>old</b></template></template>';
          const icon = root.querySelector('#icon')!;
          icon.setAttributeNS('urn:remove', 'r:gone', 'old');
          const template = root.querySelector('template')!;
          const inside = template.content.firstChild;
          const target = document.createElement('template');
          target.innerHTML = '<svg><use id="icon" href="#new"/></svg>' +
            '<template id="template"><article><p id="inside">new</p></article>' +
            '<template><em>new</em></template></template>';
          target.content.querySelector('#icon')!.setAttributeNS('urn:keep', 'k:value', 'namespaced');
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            icon: root.querySelector('#icon') === icon,
            template: root.querySelector('template') === template,
            inside: template.content.querySelector('#inside') === inside,
            namespace: icon.getAttributeNS('urn:keep', 'value'),
            removed: icon.hasAttributeNS('urn:remove', 'gone'),
            markup: root.innerHTML,
            expected: target.innerHTML,
          };
        });
        assertEquals(result, {
          ...result,
          icon: true,
          template: true,
          inside: true,
          namespace: 'namespaced',
          removed: false,
          markup: result.expected,
        });
      });

      await test.step('dirty form properties follow target after options and radio groups move', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML = '<form><input id="text" name="text" value="old">' +
            '<input id="check" type="checkbox" checked><input id="r1" type="radio" name="r" checked>' +
            '<input id="r2" type="radio" name="r"><textarea id="area">old</textarea>' +
            '<select id="single"><option id="o1">a</option><option id="o2" selected>b</option></select>' +
            '<select id="multi" multiple><option>a</option><option selected>b</option></select></form>';
          const input = root.querySelector<HTMLInputElement>('#text')!;
          input.value = 'local';
          root.querySelector<HTMLInputElement>('#check')!.checked = false;
          root.querySelector<HTMLTextAreaElement>('#area')!.value = 'local';
          root.querySelector<HTMLSelectElement>('#single')!.selectedIndex = 0;
          const option = root.querySelector('#o2');
          const target = document.createElement('template');
          target.innerHTML = '<form><input id="text" name="text" value="server" disabled>' +
            '<input id="check" type="checkbox" checked disabled>' +
            '<input id="r2" type="radio" name="r" checked><div><input id="r1" type="radio" name="r"></div>' +
            '<textarea id="area" disabled>server</textarea>' +
            '<select id="single"><option id="o2">b</option><optgroup label="next">' +
            '<option id="o3">c</option></optgroup></select>' +
            '<select id="multi" multiple disabled><option>a</option><option>b</option><option>c</option></select>' +
            '</form>';
          target.content.querySelector<HTMLInputElement>('#text')!.value = 'merged draft';
          target.content.querySelector<HTMLTextAreaElement>('#area')!.value = 'merged textarea';
          target.content.querySelector<HTMLSelectElement>('#single')!.selectedIndex = -1;
          const multiple = target.content.querySelector<HTMLSelectElement>('#multi')!;
          multiple.options[0].selected = true;
          multiple.options[2].selected = true;
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            input: input === root.querySelector('#text'),
            value: input.value,
            defaultValue: input.defaultValue,
            disabled: input.disabled,
            checkbox: root.querySelector<HTMLInputElement>('#check')!.checked,
            radios: ['r1', 'r2'].map((id) => root.querySelector<HTMLInputElement>(`#${id}`)!.checked),
            textarea: root.querySelector<HTMLTextAreaElement>('#area')!.value,
            option: root.querySelector('#o2') === option,
            single: root.querySelector<HTMLSelectElement>('#single')!.selectedIndex,
            multiple: [...root.querySelector<HTMLSelectElement>('#multi')!.selectedOptions].map((o) =>
              o.value
            ),
          };
        });
        assertEquals(result, {
          input: true,
          value: 'merged draft',
          defaultValue: 'server',
          disabled: true,
          checkbox: true,
          radios: [false, true],
          textarea: 'merged textarea',
          option: true,
          single: -1,
          multiple: ['a', 'c'],
        });
      });

      await test.step('file selections survive stable IDs and are cleared by changed identity', async () => {
        await page.evaluate(() => {
          document.querySelector('main')!.innerHTML =
            '<form id="files"><div><input id="upload" type="file" name="upload"></div>' +
            '<input type="hidden" name="id" value="1"></form>';
        });
        await page.locator('#upload').setInputFiles({
          name: 'draft.txt',
          mimeType: 'text/plain',
          buffer: Buffer.from('selected file'),
        });
        const result = await page.evaluate(async () => {
          const root = document.querySelector('main')!;
          const input = root.querySelector<HTMLInputElement>('#upload')!;
          const file = input.files![0];
          const target = document.createElement('template');
          target.innerHTML =
            '<form id="files"><section><input id="upload" type="file" name="upload" disabled></section>' +
            '<input type="hidden" name="id" value="1"></form>';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          const retained = root.querySelector('#upload') === input && input.files![0] === file;
          const text = await input.files![0].text();
          target.content.querySelector('input')!.name = 'new-upload';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            retained,
            text,
            replaced: root.querySelector('#upload') !== input,
            files: root.querySelector<HTMLInputElement>('#upload')!.files!.length,
          };
        });
        assertEquals(result, { retained: true, text: 'selected file', replaced: true, files: 0 });
      });

      await test.step('a moved textarea submits with its new form', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          const note = '<textarea id="note" name="note">Keep</textarea>';
          root.innerHTML = `<form id="a">${note}</form><form id="b"></form>`;
          const field = root.querySelector('textarea')!;
          const [a, b] = root.querySelectorAll('form');
          const target = document.createElement('template');
          target.innerHTML = `<form id="a"></form><form id="b">${note}</form>`;
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            retained: root.querySelector('textarea') === field,
            owner: field.form?.id,
            old: new FormData(a).get('note'),
            current: new FormData(b).get('note'),
          };
        });
        assertEquals(result, { retained: true, owner: 'b', old: null, current: 'Keep' });
      });

      await test.step('file selections cannot cross form ownership', async () => {
        const input = '<input id="upload" type="file" name="upload">';
        const cases = [
          {
            name: 'same named form with changed wrappers',
            before: `<form id="a"><div>${input}</div></form><form id="b"></form>`,
            after: `<form id="a"><section>${input}</section></form><form id="b"></form>`,
            retained: true,
            owner: 'a',
          },
          {
            name: 'nested control moved to another form',
            before: `<form id="a"><div>${input}</div></form><form id="b"></form>`,
            after: `<form id="a"></form><form id="b"><section>${input}</section></form>`,
            retained: false,
            owner: 'b',
          },
          {
            name: 'same explicit form association',
            before: '<form id="a"></form><form id="b"></form>' + input.replace('>', ' form="a">'),
            after: '<form id="b"></form><form id="a"></form>' + input.replace('>', ' form="a">'),
            retained: true,
            owner: 'a',
          },
          {
            name: 'explicit form reassignment',
            before: '<form id="a"></form><form id="b"></form>' + input.replace('>', ' form="a">'),
            after: '<form id="a"></form><form id="b"></form>' + input.replace('>', ' form="b">'),
            retained: false,
            owner: 'b',
          },
          {
            name: 'an explicit owner overrides the enclosing form',
            before: `<form id="a">${input}</form><form id="b"></form>`,
            after: `<form id="a">${input.replace('>', ' form="b">')}</form><form id="b"></form>`,
            retained: false,
            owner: 'b',
          },
          {
            name: 'form without stable identity',
            before: `<form>${input}</form>`,
            after: `<form><section>${input}</section></form>`,
            retained: false,
            owner: '',
          },
          {
            name: 'previously unresolved explicit owner becomes available',
            before: input.replace('>', ' form="a">'),
            after: '<form id="a"></form>' + input.replace('>', ' form="a">'),
            retained: false,
            owner: 'a',
          },
        ];
        for (const scenario of cases) {
          await page.evaluate((before) => {
            document.querySelector('main')!.innerHTML = before;
          }, scenario.before);
          await page.locator('#upload').setInputFiles({
            name: 'private.txt',
            mimeType: 'text/plain',
            buffer: Buffer.from('selected for the original form'),
          });
          const result = await page.evaluate((after) => {
            const root = document.querySelector('main')!;
            const previous = root.querySelector<HTMLInputElement>('#upload')!;
            const target = document.createElement('template');
            target.innerHTML = after;
            (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
            const current = root.querySelector<HTMLInputElement>('#upload')!;
            return {
              retained: current === previous,
              files: [...current.files!].map((file) => file.name),
              owner: current.form?.id,
              submitted: [...new FormData(current.form!).values()]
                .filter((value): value is File => value instanceof File && !!value.name)
                .map((file) => file.name),
            };
          }, scenario.after);
          assertEquals(result, {
            retained: scenario.retained,
            files: scenario.retained ? ['private.txt'] : [],
            owner: scenario.owner,
            submitted: scenario.retained ? ['private.txt'] : [],
          }, scenario.name);
        }
      });

      await test.step('new, changed, moved, template and external scripts stay inert; JSON remains readable', async () => {
        let requests = 0;
        await page.route('https://script.invalid/**', (route) => {
          requests++;
          return route.fulfill({ contentType: 'text/javascript', body: 'globalThis.scriptRuns++;' });
        });
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          root.innerHTML =
            '<script id="empty"></script><script id="json" type="application/json">{}</script>';
          (globalThis as MorphGlobal).scriptRuns = 0;
          const target = document.createElement('template');
          const code = 'globalThis.scriptRuns++;';
          target.innerHTML = `<section><script id="empty">${code}</script>` +
            `<script id="new">${code}</script><script src="https://script.invalid/script.js"></script>` +
            `<svg><script>${code}</script><script href="https://script.invalid/svg.js"></script></svg>` +
            '<script id="json" type="application/json">{"value":42}</script>' +
            `<template><script>${code}</script></template></section>`;
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          const sameMarkup = root.innerHTML === target.innerHTML;
          target.innerHTML = `<article><script id="new">${code}${code}</script></article>` +
            '<script id="json" type="application/json">{"value":43}</script>';
          (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
          return {
            sameMarkup,
            json: JSON.parse(root.querySelector('#json')!.textContent!),
            runs: (globalThis as MorphGlobal).scriptRuns,
          };
        });
        assertEquals(result, { sameMarkup: true, json: { value: 43 }, runs: 0 });
        // Drain a browser turn so unintended external fetches reach routing.
        await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(resolve)));
        assertEquals(requests, 0);
        assertEquals(await page.evaluate(() => (globalThis as MorphGlobal).scriptRuns), 0);
      });

      await test.step('the focus fallback leaves embedded frames and custom siblings attached', async () => {
        const result = await page.evaluate(() => {
          let disconnected = 0;
          customElements.define(
            'draft-preview',
            class extends HTMLElement {
              disconnectedCallback() {
                disconnected++;
              }
            },
          );
          const root = document.querySelector('main')!;
          Object.defineProperty(root, 'moveBefore', { value: undefined });
          const row = '<div id="row"><input id="draft"></div>';
          const move = (sibling: string) => {
            root.innerHTML = sibling + row;
            const frame = root.querySelector('iframe')?.contentDocument;
            root.querySelector('input')!.focus();
            const target = document.createElement('template');
            target.innerHTML = row + sibling;
            (globalThis as MorphGlobal).ZevMorph.patch(root, target.content);
            return root.innerHTML === target.innerHTML &&
              frame === root.querySelector('iframe')?.contentDocument;
          };
          const frame = move('<div id="frame"><iframe></iframe></div>');
          const preview = move('<div id="preview"><draft-preview></draft-preview></div>');
          return { disconnected, frame, preview };
        });
        assertEquals(result, { disconnected: 0, frame: true, preview: true });
      });

      const openPatch = async (url: string, before: string, html: string) => {
        const frame = { connection: 'edit', version: 1, regions: { main: { instance: 1, ack: 0, html } } };
        await page.route(url, (route) =>
          route.request().method() === 'GET'
            ? route.fulfill({
              contentType: 'text/html',
              body: `<main data-zev-live data-zev-region="main" data-zev-csrf="token">
              <div data-zev-content>${before}</div><p data-zev-status></p></main>`,
            })
            : route.fulfill({
              contentType: 'text/event-stream',
              body: `event: zev-render\ndata: ${JSON.stringify(frame)}\n\n`,
            }));
        await page.goto(url);
      };

      await test.step('a focused row stays connected without moveBefore, even after two frames', async () => {
        const url = 'https://live.test/rows';
        const rows = Array.from({ length: 40 }, (_, i) =>
          `<li id="row-${i}" style="height:50px">` +
          (i === 20
            ? '<input id="draft" value="Hello world">'
            : i === 10
            ? '<div style="overflow:auto;height:20px;width:20px"><div style="width:150px;height:150px"></div></div>'
            : i) +
          '</li>');
        const list = () => `<ol id="inbox" style="height:200px;overflow:auto">${rows.join('')}</ol>`;
        const before = list();
        rows.splice(3, 0, ...rows.splice(20, 1));
        const html = list();
        await openPatch(url, before, html);
        const top = await page.evaluate(async () => {
          const box = document.querySelector('#inbox')!;
          Object.defineProperty(box, 'moveBefore', { value: undefined });
          const input = document.querySelector('input')!;
          input.focus();
          input.setSelectionRange(2, 5, 'backward');
          input.scrollIntoView({ block: 'center' });
          await new Promise(requestAnimationFrame);
          await new Promise(requestAnimationFrame);
          const inner = box.querySelector('#row-10 div')!;
          inner.scrollTop = 42;
          inner.scrollLeft = 21;
          input.addEventListener('blur', () => document.body.dataset.blurred = 'yes');
          document.querySelector('main')!.addEventListener('zev:updated', () => {
            document.body.dataset.updated = 'yes';
          });
          return box.scrollTop;
        });
        assertEquals(top > 500, true);
        await page.addScriptTag({ content: morph + '\n' + live });
        await page.locator('body[data-updated]').waitFor();
        const result = await page.evaluate(async () => {
          await new Promise(requestAnimationFrame);
          await new Promise(requestAnimationFrame);
          const box = document.querySelector('#inbox')!;
          const input = document.querySelector('input')!;
          return {
            top: box.scrollTop,
            active: input === document.activeElement,
            inner: [
              box.querySelector('#row-10 div')!.scrollTop,
              box.querySelector('#row-10 div')!.scrollLeft,
            ],
            blurred: !!document.body.dataset.blurred,
            selection: [input.selectionStart, input.selectionEnd, input.selectionDirection],
            markup: box.outerHTML,
          };
        });
        assertEquals(result, {
          top,
          active: true,
          inner: [42, 21],
          blurred: false,
          selection: [2, 5, 'backward'],
          markup: html,
        });
      });

      await test.step('reordered overlays and selected text survive or recover after a Live patch', async () => {
        const url = 'https://live.test/edit';
        const input = '<input id="amount" value="12345">';
        const popover = '<aside id="help" popover="manual">Help</aside>';
        // Reopening the dialog focuses Close. Only Live can restore the field and its selection.
        const close = '<button>Close</button>';
        const before =
          `<p>Balance</p><dialog id="edit">${close}<div><label>${input}</label></div></dialog>${popover}`;
        const html = `<dialog id="edit" open="">${close}<div></div>${input}</dialog>${popover}<p>Balance</p>`;
        await openPatch(url, before, html);
        const atomic = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          const dialog = root.querySelector('dialog')!;
          const help = root.querySelector('aside')!;
          const field = root.querySelector('input')!;
          dialog.showModal();
          help.showPopover();
          field.focus();
          field.setSelectionRange(1, 4, 'backward');
          const state = () => ({
            modal: dialog.matches(':modal'),
            popover: help.matches(':popover-open'),
            focused: document.activeElement === field,
            selection: [field.selectionStart, field.selectionEnd, field.selectionDirection],
          });
          root.addEventListener('zev:patched', () => {
            root.dataset.moved = JSON.stringify(state());
            // The page owns its overlays. Live itself restores focus and selection.
            if (!dialog.matches(':modal')) {
              dialog.close();
              dialog.showModal();
            }
            if (!help.matches(':popover-open')) help.showPopover();
          });
          root.addEventListener('zev:updated', () => root.dataset.updated = JSON.stringify(state()));
          return typeof root.moveBefore === 'function';
        });
        await page.addScriptTag({ content: morph + '\n' + live });
        const root = page.locator('main[data-updated]');
        const expected = { modal: true, popover: true, focused: true, selection: [1, 4, 'backward'] };
        const moved = JSON.parse((await root.getAttribute('data-moved'))!);
        if (atomic) assertEquals(moved, expected);
        else assertEquals([moved.modal, moved.popover, moved.focused], [false, false, false]);
        assertEquals(JSON.parse((await root.getAttribute('data-updated'))!), expected);
        assertEquals(await root.locator('[data-zev-content]').innerHTML(), html);
      });
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });
}
