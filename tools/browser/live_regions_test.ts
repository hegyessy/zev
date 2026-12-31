import { assert, assertEquals } from '@std/assert';
import { Buffer } from 'node:buffer';
import { cspViolations, engines, launch, pageErrors, until } from './harness.ts';

// Exercise the shipped client against a protocol peer; the Erlang integration
// journey separately checks routing, authorization and callback contracts.
const assets = new URL('../../apps/zev_live/priv/', import.meta.url);
const client = await Deno.readTextFile(new URL('zev-morph.js', assets)) + '\n' +
  await Deno.readTextFile(new URL('zev-live.js', assets));
const encoder = new TextEncoder();
const limits = {
  request_bytes: 1048576,
  max_fields: 256,
  field_bytes: 65536,
  upload_bytes: 524288,
  frame_bytes: 1638400,
  transport_timeout_ms: 15000,
};
type Fields = Record<string, string | string[]>;
type Received = {
  op: 'event';
  instance: number;
  connection: string;
  seq: number;
  region: string;
  event: string;
  fields: Fields;
  files: { field: string; name: string; type: string; bytes: number[] }[];
  multipart: boolean;
};
type Connection = {
  id: string;
  document: string;
  version: number;
  views: Record<string, { instance: number; ack: number }>;
  html: Record<string, string>;
  controller: ReadableStreamDefaultController<Uint8Array>;
  open: boolean;
};
type Update = { html: string } | { pending: true } | {
  base: number;
  parts: (string | [number, number])[];
  units: number;
} | {
  base: number;
  prefix: number;
  suffix: number;
  insert: string;
};
const editor = (message = 'Editor ready 🐺', name = 'Alice') =>
  `<p id="editor-message">${message}</p><form id="edit-form" data-zev-change="validate" data-zev-submit="save">
<label>Name<input id="name" name="name" value="${name}"></label>
<label><input id="red" type="checkbox" name="teams" value="red" checked>Red</label>
<label><input id="blue" type="checkbox" name="teams" value="blue" checked>Blue</label>
<label><input id="green" type="checkbox" name="teams" value="green">Green</label>
<label><input id="choice-first" type="radio" name="choice" value="first" checked>First</label>
<label><input id="choice-second" type="radio" name="choice" value="second">Second</label>
<select id="skills" name="skills" multiple><option value="erlang" selected>Erlang</option>
<option value="elixir" selected>Elixir</option><option value="gleam">Gleam</option></select>
<fieldset><input id="fallback" type="hidden" name="published" value="no">
<label><input id="published" type="checkbox" name="published" value="yes" checked>Published</label></fieldset>
<input id="secret" type="hidden" name="hidden" value="hidden-value">
<input id="password" type="password" name="password" value="secret">
<input id="file" type="file" name="attachment"><button name="action" value="save">Save</button></form>
<label>Associated field<input id="associated" name="associated" form="edit-form" value="initial associated"></label>`;
const summary = (message = 'Saved 🐺 Alice 🌍') =>
  `<p id="saved">${message}</p><form id="note-form" data-zev-change="note"><input id="note" name="note" value="initial note"></form>`;

function delta(previous: string, next: string, base: number): Update {
  const old = Array.from(previous), current = Array.from(next);
  let prefix = 0, suffix = 0;
  while (prefix < old.length && prefix < current.length && old[prefix] === current[prefix]) prefix++;
  while (
    suffix < old.length - prefix && suffix < current.length - prefix &&
    old[old.length - suffix - 1] === current[current.length - suffix - 1]
  ) suffix++;
  return { base, prefix, suffix, insert: current.slice(prefix, current.length - suffix).join('') };
}

function fixture(options: {
  ssrTimeout?: number;
  transportTimeout?: number;
  initialDelay?: number;
  pending?: boolean;
  saveDelay?: number;
} = {}) {
  const advertisedLimits = {
    ...limits,
    transport_timeout_ms: options.transportTimeout ?? limits.transport_timeout_ms,
  };
  const timers = new Map<ReturnType<typeof setTimeout>, () => void>();
  const delay = (milliseconds: number) =>
    new Promise<void>((resolve) => {
      const timer = setTimeout(() => {
        timers.delete(timer);
        resolve();
      }, milliseconds);
      timers.set(timer, resolve);
    });
  const connections: Connection[] = [];
  const events: Received[] = [];
  const failures: string[] = [];
  let hold = false;
  let connectStatus = 200;
  let connectAttempts = 0;
  function send(connection: Connection, text: string) {
    assert(connection.open);
    connection.controller.enqueue(encoder.encode(text));
  }
  function frame(connection: Connection, updates: Record<string, Update | null>, first = false) {
    const value = {
      connection: connection.id,
      version: ++connection.version,
      regions: Object.fromEntries(
        Object.entries(updates).map(([id, update]) => [id, { ...connection.views[id], ...update }]),
      ),
      ...(first ? { limits: advertisedLimits } : {}),
    };
    return `event: zev-render\ndata: ${JSON.stringify(value)}\n\n`;
  }
  function render(connection: Connection, region: string, html: string, useDelta = true) {
    const update = useDelta ? delta(connection.html[region], html, connection.version) : { html };
    connection.html[region] = html;
    send(connection, frame(connection, { [region]: update }));
  }
  function drop() {
    for (const connection of connections.filter((item) => item.open)) {
      connection.open = false;
      connection.controller.close();
    }
  }
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, async (request) => {
    try {
      if (new URL(request.url).pathname === '/client.js') {
        return new Response(client, { headers: { 'content-type': 'text/javascript; charset=utf-8' } });
      }
      if (request.method === 'GET') {
        return new Response(
          '<!doctype html><script defer src="/client.js"></script>' +
            Object.entries({ editor: editor(), summary: summary() }).map(([id, html]) =>
              `<section data-zev-live data-zev-region="${id}" data-zev-csrf="csrf" data-zev-frame-bytes="${limits.frame_bytes}" data-zev-timeout-ms="${
                options.ssrTimeout ?? advertisedLimits.transport_timeout_ms
              }">
<div data-zev-content>${html}</div><p data-zev-status role="status"></p></section>`
            ).join(''),
          {
            headers: {
              'content-type': 'text/html; charset=utf-8',
              'content-security-policy': "default-src 'none'; script-src 'self'; connect-src 'self'; " +
                "form-action 'self'; base-uri 'none'",
            },
          },
        );
      }
      assertEquals(request.headers.get('x-csrf-token'), 'csrf');
      assertEquals(request.headers.get('x-zev-live'), 'components');
      const multipart = request.headers.get('content-type')?.startsWith('multipart/form-data') ?? false;
      const input = multipart ? JSON.parse(request.headers.get('x-zev-event')!) : await request.json();
      if (input.op === 'connect') {
        connectAttempts++;
        assertEquals(input.regions, ['editor', 'summary']);
        assert(input.document);
        if (connectStatus !== 200) return new Response(null, { status: connectStatus });
        const connection: Connection = {
          id: crypto.randomUUID(),
          document: input.document,
          version: -1,
          views: { editor: { instance: 1, ack: 0 }, summary: { instance: 1, ack: 0 } },
          html: { editor: editor(), summary: summary() },
          controller: undefined!,
          open: true,
        };
        connections.push(connection);
        return new Response(
          new ReadableStream<Uint8Array>({
            async start(controller) {
              connection.controller = controller;
              if (options.initialDelay) await delay(options.initialDelay);
              if (!connection.open) return;
              send(
                connection,
                frame(connection, {
                  editor: options.pending && connections.length === 1
                    ? { pending: true }
                    : { html: connection.html.editor },
                  summary: { html: connection.html.summary },
                }, true),
              );
            },
            cancel() {
              connection.open = false;
            },
          }),
          { headers: { 'content-type': 'text/event-stream' } },
        );
      }
      const connection = connections.find((item) => item.id === input.connection && item.open);
      if (!connection) return new Response(null, { status: 410 });
      const view = connection.views[input.region];
      assertEquals(input.instance, view.instance);
      if (input.op === 'remount') {
        view.instance++;
        view.ack = 0;
        render(connection, input.region, connection.html[input.region], false);
        return new Response(null, { status: 204 });
      }
      assertEquals(input.seq, view.ack + 1, 'event replay or sequence gap');
      const received: Received = { ...input, fields: input.fields ?? {}, files: [], multipart };
      if (multipart) {
        assertEquals(Object.keys(input).sort(), ['connection', 'event', 'instance', 'op', 'region', 'seq']);
        for (const [field, value] of await request.formData()) {
          if (value instanceof File) {
            received.files.push({
              field,
              name: value.name,
              type: value.type,
              bytes: [...new Uint8Array(await value.arrayBuffer())],
            });
          } else if (Object.hasOwn(received.fields, field)) {
            const old = received.fields[field];
            received.fields[field] = [...(Array.isArray(old) ? old : [old]), value];
          } else received.fields[field] = value;
        }
      }
      events.push(received);
      view.ack = received.seq;
      if (received.event === 'save' && options.saveDelay) await delay(options.saveDelay);
      if (connection.open && (!hold || received.event !== 'save')) {
        send(connection, frame(connection, { [received.region]: null }));
      }
      return new Response(null, { status: 204 });
    } catch (error) {
      failures.push(String(error));
      return new Response(null, { status: 500 });
    }
  });
  return {
    base: `http://127.0.0.1:${(server.addr as Deno.NetAddr).port}/`,
    connections,
    events,
    failures,
    render,
    send,
    frame,
    drop,
    attempts() {
      return connectAttempts;
    },
    connectStatus(status: number) {
      connectStatus = status;
    },
    active() {
      return connections.filter((item) => item.open).at(-1)!;
    },
    hold(value: boolean) {
      hold = value;
    },
    async close() {
      drop();
      for (const [timer, resolve] of timers) {
        clearTimeout(timer);
        resolve();
      }
      timers.clear();
      await server.shutdown();
    },
  };
}

// Real elapsed time catches accidental hard-coded 15-second deadlines in both
// the initial handshake and an event awaiting its HTTP result and stream ack.
for (const engine of engines(['chromium']).filter((engine) => engine.name() === 'chromium')) {
  Deno.test('live advertised transport deadlines: chromium', async () => {
    const peer = fixture({
      ssrTimeout: 20000,
      transportTimeout: 23000,
      initialDelay: 16000,
      saveDelay: 16000,
    });
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const mountedAt = Date.now();
      await page.goto(peer.base);
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'advertised initial timeout did not allow the slow mount',
        25000,
      );
      assert(Date.now() - mountedAt >= 16000, 'initial frame was not actually delayed');
      assertEquals(peer.attempts(), 1, 'slow mount caused an unnecessary reconnect');
      assertEquals(peer.events, []);

      const savedAt = Date.now();
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await until(() => peer.events.some((event) => event.event === 'save'), 'slow Save was not sent');
      assertEquals(await page.locator('[data-zev-region="editor"]').getAttribute('aria-busy'), 'true');
      await until(
        async () => await page.locator('[data-zev-region="editor"]').getAttribute('aria-busy') === 'false',
        'advertised event timeout did not allow the slow Save',
        25000,
      );
      assert(Date.now() - savedAt >= 16000, 'Save acknowledgement was not actually delayed');
      assertEquals(peer.attempts(), 1, 'slow Save caused an unnecessary reconnect');
      assertEquals(peer.connections.length, 1);
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 1, 'slow Save was replayed');
      assertEquals(
        await page.locator('[data-zev-region="editor"] [data-zev-status]').innerText(),
        'Connected.',
      );
      assertEquals(peer.failures, []);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });
}

type Probe = typeof globalThis & {
  ZevMorph: { patch(content: Element, fragment: DocumentFragment): void };
  patches: string[];
  keptName: Element;
  keptSummary: Element;
};

for (const engine of engines(['chromium', 'webkit'])) {
  for (const loss of ['rejected', 'stalled']) {
    Deno.test(`live drafts survive a lost event and a ${loss} remount: ${engine.name()}`, async () => {
      const peer = fixture();
      const browser = await launch(engine);
      try {
        const page = await browser.newPage();
        const errors = pageErrors(page);
        await page.clock.install();
        const connected = async () => await page.locator('[data-zev-state="connected"]').count() === 2;
        await page.goto(peer.base);
        await until(connected, 'both components connected');
        await page.fill('#name', 'An unsent draft');
        await until(() => peer.events.some((e) => e.fields.name === 'An unsent draft'), 'draft validated');

        // The incoming stream can stay open even when neither POST reaches the server.
        const lost: string[] = [];
        await page.route(peer.base, (route) => {
          const { op, event } = route.request().postDataJSON();
          if (event === 'save' || op === 'remount') {
            lost.push(event ?? op);
            if (op === 'remount' && loss === 'stalled') return;
            return route.abort();
          }
          return route.continue();
        });
        await page.getByRole('button', { name: 'Save' }).click();
        await until(() => lost.length === 2, 'lost event and recovery requests');
        if (loss === 'stalled') {
          await page.clock.fastForward(10000);
          peer.render(peer.active(), 'summary', summary('Still connected'));
          await page.getByText('Still connected').waitFor();
          await page.clock.fastForward(6000);
        }
        await page.clock.fastForward(2000);
        await until(() => peer.connections.length === 2, 'outgoing connection recovered');
        await until(connected, 'revalidated drafts');
        assertEquals(lost, ['save', 'remount']);
        assertEquals(await page.inputValue('#name'), 'An unsent draft');
        assertEquals(peer.connections[0].document, peer.connections[1].document);
        const recovered = peer.events.filter((e) =>
          e.connection === peer.active().id && e.region === 'editor'
        );
        assertEquals(recovered.map((e) => [e.event, e.fields.name]), [['validate', 'An unsent draft']]);
        assertEquals(peer.events.filter((e) => e.event === 'save').length, 0);
        assertEquals(peer.failures, []);
        assertEquals(errors, []);
      } finally {
        await browser.close();
        await peer.close();
      }
    });
  }

  Deno.test(`live drafts survive a stalled stream during mount: ${engine.name()}`, async () => {
    const peer = fixture({ pending: true, ssrTimeout: 25000, transportTimeout: 15000 });
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.clock.install();
      await page.goto(peer.base);
      await page.locator('[data-zev-region="summary"][data-zev-state="connected"]').waitFor();
      await page.fill('#name', 'Typed during mount');
      assertEquals(peer.events, []);
      await page.clock.fastForward(16000);
      await page.clock.fastForward(2000);
      await until(() => peer.attempts() === 2, 'stalled stream reconnected');
      assertEquals(peer.failures, []);
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'draft validated',
      );
      assertEquals(await page.inputValue('#name'), 'Typed during mount');
      assertEquals(
        peer.events.filter((event) => event.region === 'editor').map((
          event,
        ) => [event.event, event.fields.name]),
        [['validate', 'Typed during mount']],
      );
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`live composition finishes on the replacement form: ${engine.name()}`, async () => {
    const peer = fixture();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.goto(peer.base);
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'both connected',
      );
      const input = page.locator('#name');
      await input.focus();
      await input.dispatchEvent('compositionstart');
      await input.fill('日本');
      const connection = peer.active();
      connection.views.editor.instance++;
      peer.render(
        connection,
        'editor',
        '<form id="edit-form" data-zev-change="recheck"><input id="nickname" name="nickname" value="new"></form>',
        false,
      );
      peer.render(connection, 'summary', summary('Sibling updated'));
      await page.getByText('Sibling updated').waitFor();
      assertEquals(await input.inputValue(), '日本');
      assertEquals(peer.events, []);
      await input.dispatchEvent('compositionend');
      await page.locator('#nickname').waitFor();
      await until(() => peer.events.length > 0, 'replacement form revalidated');
      assertEquals(peer.events.map((event) => [event.instance, event.event, event.fields]), [[2, 'recheck', {
        nickname: 'new',
      }]]);
      assertEquals(peer.failures, []);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`live regions, deltas and multipart forms: ${engine.name()}`, async () => {
    const peer = fixture();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const violations = await cspViolations(page);
      await page.goto(peer.base);
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'regions ready',
      );
      assertEquals(peer.connections.length, 1, 'regions opened separate connections');
      await page.evaluate(() => {
        const probe = globalThis as Probe;
        probe.patches = [];
        probe.keptName = document.querySelector('#name')!;
        probe.keptSummary = document.querySelector('#saved')!;
        const patch = probe.ZevMorph.patch;
        probe.ZevMorph.patch = (content, fragment) => {
          probe.patches.push(content.closest<HTMLElement>('[data-zev-region]')!.dataset.zevRegion!);
          patch(content, fragment);
        };
      });

      // Each form sends its own component’s events and retains repeated values.
      await page.locator('#name').fill('Editor draft');
      await until(
        () => peer.events.some((event) => event.fields.name === 'Editor draft'),
        'editor validation',
      );
      const validation = peer.events.find((event) => event.fields.name === 'Editor draft')!;
      assertEquals(validation.region, 'editor');
      assertEquals(validation.fields.teams, ['red', 'blue']);
      assertEquals(validation.fields.skills, ['erlang', 'elixir']);
      assertEquals(validation.files, []);
      await page.locator('#associated').fill('Associated draft');
      await until(
        () => peer.events.some((event) => event.fields.associated === 'Associated draft'),
        'associated form validation',
      );
      await page.locator('#note').fill('Summary draft');
      await until(
        () => peer.events.some((event) => event.fields.note === 'Summary draft'),
        'summary validation',
      );
      assertEquals(peer.events.at(-1)!.region, 'summary');
      // An acknowledgement alone skips DOM reconciliation.
      assertEquals(await page.evaluate(() => (globalThis as Probe).patches), []);

      await page.locator('#blue').uncheck();
      await page.locator('#skills').selectOption(['gleam']);
      await until(() => peer.events.some((event) => event.fields.skills === 'gleam'), 'nonselected controls');
      peer.render(peer.active(), 'editor', editor('Remote editor update 🐺', 'Server value'), false);
      await page.getByText('Remote editor update 🐺', { exact: true }).waitFor();
      assertEquals(await page.locator('#name').inputValue(), 'Editor draft');
      assertEquals(await page.locator('#associated').inputValue(), 'Associated draft');
      assertEquals(await page.locator('#note').inputValue(), 'Summary draft');
      assertEquals(await page.locator('#blue').isChecked(), false);
      assertEquals(await page.locator('#green').isChecked(), false);
      assertEquals(
        await page.locator('#skills').evaluate((select: HTMLSelectElement) =>
          [...select.selectedOptions].map((option) => option.value)
        ),
        ['gleam'],
      );
      assertEquals(
        await page.evaluate(() => ({
          name: (globalThis as Probe).keptName === document.querySelector('#name'),
          summary: (globalThis as Probe).keptSummary === document.querySelector('#saved'),
          patches: (globalThis as Probe).patches,
        })),
        { name: true, summary: true, patches: ['editor'] },
      );

      // Prefix/suffix offsets count Unicode code points, including astral text.
      peer.render(peer.active(), 'summary', summary('Saved 🐺 Zoë 🚀 🌍'));
      await page.getByText('Saved 🐺 Zoë 🚀 🌍', { exact: true }).waitFor();
      assertEquals(await page.locator('#note').inputValue(), 'Summary draft');
      assertEquals(await page.evaluate(() => (globalThis as Probe).patches), ['editor', 'summary']);

      // Interleaved frames advance the stream version. Composition defers only
      // this component's DOM updates, while both components consume deltas.
      await page.locator('#note').focus();
      await page.locator('#note').dispatchEvent('compositionstart');
      const connection = peer.active();
      // Reuse the form after an astral character. The following ordinary
      // splice must use this new baseline while the DOM still shows the old one.
      const old = connection.html.summary;
      const form = old.indexOf('<form');
      const next = summary('composition-intermediate 🧪');
      peer.send(
        connection,
        peer.frame(connection, {
          summary: {
            base: connection.version,
            units: next.length,
            parts: [next.slice(0, next.indexOf('<form')), [form, old.length - form]],
          },
        }),
      );
      connection.html.summary = next;
      peer.render(connection, 'editor', editor('First sibling update'));
      peer.render(connection, 'summary', summary('composition-latest 🚀'));
      peer.render(connection, 'editor', editor('Second sibling update'));
      await page.getByText('Second sibling update', { exact: true }).waitFor();
      assertEquals(await page.locator('#saved').innerText(), 'Saved 🐺 Zoë 🚀 🌍');
      await page.locator('#note').dispatchEvent('compositionend');
      await page.getByText('composition-latest 🚀', { exact: true }).waitFor();
      assertEquals(await page.evaluate(() => (globalThis as Probe).patches), [
        'editor',
        'summary',
        'editor',
        'editor',
        'summary',
      ]);

      // File selection validates text only; an explicit Save sends real bytes
      // and freezes the current text/checkbox/select snapshot at the click.
      const bytes = [0, 1, 2, 127, 128, 255, 10];
      await page.locator('#file').setInputFiles({
        name: 'evidence.bin',
        mimeType: 'application/octet-stream',
        buffer: Buffer.from(bytes),
      });
      await page.locator('#blue').check();
      await page.locator('#skills').selectOption(['erlang', 'gleam']);
      await page.locator('#name').fill('Upload snapshot');
      await until(
        () => peer.events.some((event) => event.fields.name === 'Upload snapshot'),
        'upload text validation',
      );
      assert(peer.events.every((event) => event.files.length === 0 && !event.multipart));
      peer.hold(true);
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.locator('#name').fill('Typed after Save');
      await until(() => {
        if (peer.failures.length) throw new Error(peer.failures.join('\n'));
        return peer.events.some((event) => event.event === 'save');
      }, 'multipart save');
      const saved = peer.events.find((event) => event.event === 'save')!;
      assertEquals(saved.region, 'editor');
      assertEquals(saved.multipart, true);
      assertEquals(saved.fields.name, 'Upload snapshot');
      assertEquals(saved.fields.teams, ['red', 'blue']);
      assertEquals(saved.fields.skills, ['erlang', 'gleam']);
      assertEquals(saved.fields.action, 'save');
      assertEquals(saved.fields.published, ['no', 'yes']);
      assertEquals(saved.files, [{
        field: 'attachment',
        name: 'evidence.bin',
        type: 'application/octet-stream',
        bytes,
      }]);
      assertEquals(await page.locator('[data-zev-region="editor"]').getAttribute('aria-busy'), 'true');
      assertEquals(await page.locator('[data-zev-region="summary"]').getAttribute('aria-busy'), 'false');

      // A bad delta while a save is pending remounts only its owner. The
      // replacement validates the draft without repeating the save or upload.
      const before = peer.events.length;
      peer.send(
        connection,
        peer.frame(connection, {
          editor: { base: connection.version - 1, prefix: 0, suffix: 0, insert: editor('invalid base') },
        }),
      );
      peer.hold(false);
      await until(() => peer.events.length > before, 'bad delta did not recover');
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'component recovery',
      );
      assertEquals(peer.connections.length, 1);
      const recovered = peer.events.slice(before);
      assertEquals(recovered.map(({ region, instance, seq, event }) => [region, instance, seq, event]), [
        ['editor', 2, 1, 'validate'],
      ]);
      assertEquals(recovered[0].fields.name, 'Typed after Save');
      assertEquals(recovered[0].fields.published, 'yes');
      assert(await page.locator('#fallback').isEnabled());
      assertEquals(recovered[0].files, []);
      assert(!recovered[0].multipart);
      for (const key of ['attachment', 'hidden', 'password']) assert(!(key in recovered[0].fields));
      assertEquals(await page.locator('#name').inputValue(), 'Typed after Save');
      assertEquals(await page.locator('#note').inputValue(), 'Summary draft');
      assert(
        (await page.locator('[data-zev-region="editor"] [data-zev-status]').innerText()).includes(
          'was uncertain',
        ),
      );

      // Reusing a control ID for a different choice must not transfer the old
      // selected value or its draft to that new checkbox/radio option.
      await page.locator('#choice-second').check();
      await until(() => peer.events.some((event) => event.fields.choice === 'second'), 'radio choice');
      peer.render(
        peer.active(),
        'editor',
        editor('Choices changed')
          .replace('value="blue" checked', 'value="azure"')
          .replace('value="second"', 'value="replacement"'),
        false,
      );
      await page.getByText('Choices changed', { exact: true }).waitFor();
      assertEquals(await page.locator('#blue').inputValue(), 'azure');
      assertEquals(await page.locator('#blue').isChecked(), false);
      assertEquals(await page.locator('#choice-second').inputValue(), 'replacement');
      assertEquals(await page.locator('#choice-second').isChecked(), false);
      assertEquals(await page.locator('#associated').inputValue(), 'Associated draft');

      peer.connectStatus(429);
      peer.drop();
      await until(
        async () =>
          (await page.locator('[data-zev-region="editor"] [data-zev-status]').innerText()).includes(
            'Connection limit reached. Close another tab. Retrying with your draft kept.',
          ),
        'capacity rejection did not explain how to recover',
      );
      assertEquals(await page.locator('#name').inputValue(), 'Typed after Save');
      assertEquals(await page.locator('#associated').inputValue(), 'Associated draft');
      peer.connectStatus(200);
      await until(
        async () => await page.locator('[data-zev-state="connected"]').count() === 2,
        'capacity recovery',
      );

      assertEquals(peer.active().document, connection.document);
      assertEquals(
        peer.events.filter((event) => event.connection === peer.active().id).map((event) => event.region)
          .sort(),
        ['editor', 'summary'],
      );

      // An incompatible declaration after deployment needs a document reload.
      const attemptsBeforeChange = peer.attempts();
      peer.connectStatus(400);
      peer.drop();
      await until(
        async () => await page.locator('[data-zev-state="ended"]').count() === 2,
        'changed region map did not end',
      );
      assertEquals(await page.getByRole('status').allTextContents(), [
        'This page changed. Reload to continue.',
        'This page changed. Reload to continue.',
      ]);
      assertEquals(await page.locator('input').count(), 0);
      await page.waitForTimeout(1600);
      assertEquals(peer.attempts(), attemptsBeforeChange + 1, 'changed region map kept reconnecting');
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 1);
      assertEquals(peer.failures, []);
      assertEquals(errors, []);
      assertEquals(violations, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });
}
