// Run against the same temporary assets as the board and inbox.
import { assert, assertEquals } from '@std/assert';
import { engines, launch, pageErrors } from '../../tools/browser/harness.ts';

const asset = new URL('../../apps/zev_live/priv/zev-morph.js', import.meta.url);
const morph = await Deno.readTextFile(asset);
declare global {
  var ZevMorph: { patch(parent: Element, target: DocumentFragment): void };
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Live collections · ${engine.name()}`, async (t) => {
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.setContent('<!doctype html><base href="https://example.test/lab/"><main></main>');
      await page.addScriptTag({ content: morph });
      await t.step('compare parser contexts', async () => {
        const observations = await page.evaluate(() =>
          [document, document.implementation.createHTMLDocument('')].map((doc) => {
            const template = doc.createElement('template');
            template.innerHTML = '<form id="f"><input name="n"></form><a href="./help">Link</a>' +
              '<svg><use href="#f"/></svg><template><b>nested</b></template>' +
              '<noscript><strong>fallback</strong></noscript>';
            const fragment = template.content;
            return {
              markup: template.innerHTML,
              url: fragment.querySelector('a')!.href,
              owner: fragment.querySelector('input')!.form?.id,
              fallback: fragment.querySelector('noscript')!.firstChild?.nodeType,
            };
          })
        );
        assertEquals(observations[0], observations[1]);
      });
      await t.step('a field named id and the identity of its form', async () => {
        const result = await page.evaluate(() => {
          const root = document.querySelector('main')!;
          const html = (id: string) =>
            '<article id="row"><form id="' + id + '"><input type="hidden" name="id" value="1">' +
            '<input type="hidden" name="rev" value="1"><input id="field" name="text"></form></article>';
          root.innerHTML = html('ticket');
          const inputs = [...root.querySelectorAll('input')];
          const target = document.createElement('template');
          target.innerHTML = html('ticket');
          ZevMorph.patch(root, target.content);
          const kept = inputs.filter((e) => e.isConnected).length;
          const previous = root.querySelector('#field');
          target.innerHTML = html('different');
          ZevMorph.patch(root, target.content);
          return [kept, previous !== root.querySelector('#field')];
        });
        assertEquals(result, [3, true]);
      });
      await t.step(
        'departing children, unkeyed order and cross-lane identity',
        async () => {
          const counts = await page.evaluate(() => {
            const root = document.querySelector('main')!;
            const results = [];
            for (const count of [120, 70]) {
              const rows = Array.from(
                { length: count },
                (_, i) => '<article id="id-' + i + '"></article>',
              );
              const html = (first: string[], last: string) =>
                '<div id="a">' + first.join('') + '</div><div id="b">' + last +
                '</div>';
              root.innerHTML = html(rows, '');
              const before = [...root.querySelectorAll('article')];
              const observer = new MutationObserver(() => {});
              observer.observe(root, { childList: true, subtree: true });
              const target = document.createElement('template');
              target.innerHTML = html(
                rows.slice(1),
                count === 70 ? rows[0] : '',
              );
              ZevMorph.patch(root, target.content);
              const moves = observer.takeRecords().reduce(
                (n, r) => n + r.addedNodes.length,
                0,
              );
              observer.disconnect();
              results.push({
                moves,
                match: root.innerHTML === target.innerHTML &&
                  before.slice(count === 70 ? 0 : 1).every((node) =>
                    node === document.getElementById(node.id)
                  ),
              });
            }
            root.innerHTML = '<p id="a"></p><em>1</em><p id="b"></p><em>2</em><p id="c"></p>';
            const refs = root.querySelectorAll('em');
            const target = document.createElement('template');
            target.innerHTML = '<p id="b"></p><em>X</em><p id="c"></p><em>Y</em>';
            ZevMorph.patch(root, target.content);
            return {
              results,
              unkeyed: root.innerHTML === target.innerHTML &&
                Array.from(root.querySelectorAll('em')).every((node, i) => node === refs[i]),
            };
          });
          assert(
            counts.unkeyed && counts.results.every((r) => r.match),
          );
          assertEquals(
            counts.results.map((r) => r.moves),
            [0, 1],
          );
        },
      );

      await t.step(
        'identical markup, changed properties and nested template duplicates',
        async () => {
          const properties = await page.evaluate(() => {
            const root = document.querySelector('main')!;
            root.innerHTML = '<article id="a"><form id="f"><input id="i" type="checkbox">' +
              '<textarea>A</textarea><select><option>1</option></select></form></article>' +
              '<article id="b"><span id="dup"><b id="unique">same</b></span></article>' +
              '<template><template><span id="dup"></span></template></template>';
            const dup = root.querySelector('#dup');
            const unique = root.querySelector('#unique');
            const box = root.querySelector('input')!;
            root.querySelector('textarea')!.value = 'dirty';
            const target = document.createElement('template');
            target.innerHTML = root.innerHTML;
            const control = target.content.querySelector('input')!;
            control.indeterminate = true;
            control.checked = true;
            target.content.querySelector('textarea')!.value = 'from controller';
            target.content.querySelector('select')!.selectedIndex = -1;
            ZevMorph.patch(root, target.content);
            return [
              box === root.querySelector('input'),
              box.checked,
              box.indeterminate,
              root.querySelector('textarea')!.value,
              root.querySelector('select')!.selectedIndex,
              dup !== root.querySelector('#dup'),
              unique === root.querySelector('#unique'),
            ];
          });
          assertEquals(properties, [
            true,
            true,
            true,
            'from controller',
            -1,
            true,
            true,
          ]);
        },
      );

      await t.step(
        'random edits preserve identity across lanes and sibling permutations',
        async () => {
          const count = await page.evaluate(() => {
            const root = document.querySelector('main')!;
            root.replaceChildren();
            let seed = 343;
            const random = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0);
            for (let turn = 0; turn < 150; turn++) {
              const before = new Map(
                Array.from(
                  root.querySelectorAll('[id]'),
                  (node) => [node.id, node],
                ),
              );
              const lanes = ['', '', ''];
              const keys = Array.from({ length: 20 }, (_, i) => i);
              while (keys.length) {
                const [id] = keys.splice(random() % keys.length, 1);
                if (random() % 7 === 0) continue;
                lanes[random() % 3] += '<article id="r' + id + '"><span>row ' +
                  id + '</span></article>';
              }
              const target = document.createElement('template');
              target.innerHTML = lanes.map((v, i) => '<section id="c' + i + '">' + v + '</section>').join('');
              ZevMorph.patch(root, target.content);
              if (target.innerHTML !== root.innerHTML) return turn;
              for (const node of root.querySelectorAll('[id]')) {
                if (before.has(node.id) && before.get(node.id) !== node) {
                  return turn;
                }
              }
            }
            return 150;
          });
          assertEquals(count, 150);
        },
      );
      assertEquals(errors, []);
    } finally {
      await browser.close();
    }
  });
}
