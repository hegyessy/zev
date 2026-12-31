import { assert, assertEquals } from '@std/assert';
import { Buffer } from 'node:buffer';
import type { Page } from 'playwright';
import { cspViolations, engines, launch, pageErrors, until } from './harness.ts';

// A small protocol peer isolates the shipped browser client from application
// callbacks. The generated-app journey separately verifies the Erlang boundary.
const assets = new URL('../../apps/zev_live/priv/', import.meta.url);
const client = await Deno.readTextFile(new URL('zev-morph.js', assets)) + '\n' +
  await Deno.readTextFile(new URL('zev-live.js', assets));
const encoder = new TextEncoder();
type Member = { name: string; team: string };
type LiveEvent = {
  op: 'event';
  region: string;
  instance: number;
  connection: string;
  seq: number;
  event: string;
  fields: Record<string, string>;
};
type Connection = {
  id: string;
  document: string;
  fields: Member;
  version: number;
  ack: number;
  controller: ReadableStreamDefaultController<Uint8Array>;
  open: boolean;
};

const root = (id: string, html: string) =>
  `<section data-zev-live data-zev-region="${id}" data-zev-csrf="csrf">
<div data-zev-content>${html}</div><p data-zev-status role="status" aria-live="polite"></p></section>`;

function serve(markup: () => string, post: (request: Request) => Promise<Response>) {
  return Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, (request) => {
    const url = new URL(request.url);
    if (url.pathname === '/client.js') {
      return new Response(client, { headers: { 'content-type': 'text/javascript; charset=utf-8' } });
    }
    if (url.pathname === '/site.css') {
      return new Response(
        'body{margin:0}.outside{height:900px}.space{height:500px}#scroller{height:300px;overflow:auto}',
        { headers: { 'content-type': 'text/css' } },
      );
    }
    if (request.method === 'GET') {
      if (url.pathname === '/before' || url.pathname === '/books') {
        return new Response(url.pathname, { headers: { 'content-type': 'text/html' } });
      }
      if (url.pathname === '/stay') return new Response(null, { status: 204 });
      // A site's asset base must never change the component POST destination.
      return new Response(
        `<!doctype html><base href="http://localhost/">
<link rel="stylesheet" href="${url.origin}/site.css"><script defer src="${url.origin}/client.js"></script>
${markup()}`,
        {
          headers: {
            'content-type': 'text/html; charset=utf-8',
            'content-security-policy': "default-src 'none'; script-src 'self'; style-src 'self'; " +
              "connect-src 'self'; form-action 'self'; base-uri http://localhost",
          },
        },
      );
    }
    assertEquals(url.pathname + url.search, '/edit?id=1');
    assertEquals(request.headers.get('x-csrf-token'), 'csrf');
    assertEquals(request.headers.get('x-zev-live'), 'components');
    return post(request);
  });
}

function fixture() {
  const streams = new Map<string, Connection>();
  const connections: Connection[] = [];
  const events: LiveEvent[] = [];
  const rejected: LiveEvent[] = [];
  let saved: Member = { name: 'Alice', team: 'Blue' };
  let hold = false;
  let deny = false;
  let reject = false;
  let replace: string | undefined;
  const escape = (text: string) =>
    text.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;');
  const html = (fields: Member = saved) =>
    `<p id="saved">Saved: ${escape(saved.name)} / ${escape(saved.team)}</p>
<div id="scroller"><div class="space"></div>
${fields.name.length < 3 ? '<p id="error">Name is too short</p>' : ''}
<form id="editor" data-zev-change="validate" data-zev-submit="save">
<label>Name<input id="name" name="name" value="${escape(fields.name)}" aria-invalid="${
      fields.name.length < 3
    }"></label>
<label>Team<input id="team" name="team" value="${escape(fields.team)}"></label>
<input type="hidden" name="hidden" value="secret">
<input type="password" id="password" name="password" value="password">
<input type="file" id="file" name="file"><button>Save</button>
</form><div class="space"></div></div>`;
  function send(connection: Connection, text: string) {
    assert(connection.open, 'attempted to write a closed stream');
    connection.controller.enqueue(encoder.encode(text));
  }
  function render(connection: Connection, ack = connection.ack) {
    send(
      connection,
      `event: zev-render\ndata: ${
        JSON.stringify({
          connection: connection.id,
          version: connection.version++,
          regions: { main: { instance: 1, ack, html: html(connection.fields) } },
          limits: {
            request_bytes: 16384,
            max_fields: 64,
            field_bytes: 8192,
            upload_bytes: 524288,
            frame_bytes: 65536,
            transport_timeout_ms: 15000,
          },
        })
      }\n\n`,
    );
  }
  function drop() {
    for (const connection of streams.values()) {
      connection.open = false;
      connection.controller.close();
    }
    streams.clear();
  }
  const server = serve(
    () => `<div class="outside"></div>${root('main', html())}<div class="outside"></div>`,
    async (request) => {
      const body = await request.json() as LiveEvent | { op: 'connect'; document: string; regions: string[] };
      if (deny) return new Response(null, { status: 403 });
      if (body.op === 'connect') {
        assertEquals(Object.keys(body).sort(), ['document', 'op', 'regions']);
        assertEquals(body.regions, ['main']);
        assert(body.document);
        const connection: Connection = {
          id: crypto.randomUUID(),
          document: body.document,
          fields: { ...saved },
          version: 0,
          ack: 0,
          controller: undefined!,
          open: true,
        };
        connections.push(connection);
        return new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              connection.controller = controller;
              streams.set(connection.id, connection);
              render(connection);
            },
            cancel() {
              connection.open = false;
              streams.delete(connection.id);
            },
          }),
          { headers: { 'content-type': 'text/event-stream' } },
        );
      }
      assertEquals(body.region, 'main');
      assertEquals(body.instance, 1);
      const connection = streams.get(body.connection);
      if (!connection) return new Response(null, { status: 410 });
      if (reject) {
        reject = false;
        rejected.push(body);
        return new Response(null, { status: 400 });
      }
      assertEquals(body.seq, connection.ack + 1, 'event sequence skipped or replayed');
      events.push(body);
      connection.ack = body.seq;
      connection.fields = { ...saved, ...body.fields };
      if (body.event === 'save') saved = { name: body.fields.name, team: body.fields.team };
      if (!hold) render(connection);
      const headers = new Headers();
      if (replace !== undefined) headers.set('x-zev-replace', replace);
      replace = undefined;
      return new Response(null, { status: 204, headers });
    },
  );
  return {
    url: `http://127.0.0.1:${(server.addr as Deno.NetAddr).port}/edit?id=1`,
    events,
    rejected,
    connections,
    hold(value: boolean) {
      hold = value;
    },
    deny() {
      deny = true;
    },
    rejectNext() {
      reject = true;
    },
    replaceNext(path: string) {
      replace = path;
    },
    render,
    send,
    drop,
    active() {
      const active = [...streams.values()];
      assertEquals(active.length, 1);
      return active[0];
    },
    remote(member: Member) {
      saved = member;
      for (const connection of streams.values()) {
        connection.fields = { ...saved };
        render(connection);
      }
    },
    async close() {
      drop();
      await server.shutdown();
    },
  };
}

type HeldCallbacks = typeof globalThis & {
  holdLiveReply?: boolean;
  liveReplyHeld?: boolean;
  releaseLiveReply?: () => void;
  holdLiveChunk?: boolean;
  liveChunkHeld?: boolean;
  releaseLiveChunk?: () => void;
};

// Hold already-received fetch results, deliberately ignoring the abort signal.
// This makes obsolete completions observable even when the native network would
// normally cancel them before they can reach the restored page's callbacks.
async function holdCallbacks(page: Page) {
  await page.addInitScript(() => {
    const control = globalThis as HeldCallbacks;
    const fetch = globalThis.fetch.bind(globalThis);
    globalThis.fetch = async (input, init) => {
      const response = await fetch(input, init);
      const op = typeof init?.body === 'string' ? JSON.parse(init.body).op : undefined;
      if (op === 'event' && control.holdLiveReply) {
        control.holdLiveReply = false;
        control.liveReplyHeld = true;
        return new Promise<Response>((resolve) => {
          control.releaseLiveReply = () => {
            control.liveReplyHeld = false;
            resolve(new Response(null, { status: 403 }));
          };
        });
      }
      if (op === 'connect' && response.body) {
        const getReader = response.body.getReader.bind(response.body);
        Object.defineProperty(response.body, 'getReader', {
          value() {
            const reader = getReader();
            return {
              async read() {
                const chunk = await reader.read();
                if (!chunk.done && control.holdLiveChunk) {
                  control.holdLiveChunk = false;
                  control.liveChunkHeld = true;
                  await new Promise<void>((resolve) => {
                    control.releaseLiveChunk = () => {
                      control.liveChunkHeld = false;
                      resolve();
                    };
                  });
                }
                return chunk;
              },
              releaseLock() {
                reader.releaseLock();
              },
            };
          },
        });
      }
      return response;
    };
  });
}

async function restored(page: Page, peer: ReturnType<typeof fixture>) {
  const count = peer.connections.length;
  await page.evaluate(() => {
    globalThis.dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }));
    globalThis.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
  });
  await until(() => peer.connections.length > count, 'restored page did not reconnect');
  await page.locator('[data-zev-state="connected"]').waitFor();
  assertEquals(
    peer.connections.at(-1)!.document,
    peer.connections[0].document,
    'restoration changed the document ID',
  );
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`Live submit replaces the detail page once: ${engine.name()}`, async () => {
    const peer = fixture();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      const before = new URL('/before', peer.url).href;
      const books = new URL('/books?deleted=1', peer.url).href;
      await page.goto(before);
      await page.goto(peer.url);
      await page.locator('[data-zev-state="connected"]').waitFor();
      const save = page.getByRole('button', { name: 'Save' });

      // A change handler can also run during recovery. It must never navigate.
      peer.replaceNext('/books');
      const preview = page.waitForResponse((r) => r.headers()['x-zev-replace'] === '/books');
      await page.locator('#name').fill('A');
      await preview;
      await page.locator('#error').waitFor();
      assertEquals(page.url(), peer.url);
      for (const bad of ['//other.test', '/\\other.test', 'https://other.test', '/#local']) {
        peer.replaceNext(bad);
        const rejected = page.waitForResponse((r) => r.headers()['x-zev-replace'] === bad);
        await save.click();
        await rejected;
        await page.locator('[aria-busy="false"] #error').waitFor();
        assertEquals(page.url(), peer.url);
      }

      // If the browser stays on the page, the stream must still work.
      peer.replaceNext('/stay');
      const stayed = page.waitForResponse(new URL('/stay', peer.url).href);
      await save.click();
      assertEquals((await stayed).status(), 204);
      assertEquals(page.url(), peer.url);
      await page.locator('#name').fill('Valid');
      await page.locator('#error').waitFor({ state: 'detached' });
      await page.locator('[data-zev-state="connected"]').waitFor();

      // The HTTP response alone is insufficient. A repeated render after
      // acknowledgement must not resubmit the write or add a history entry.
      peer.hold(true);
      peer.replaceNext('/books?deleted=1');
      const reply = page.waitForResponse((r) => r.headers()['x-zev-replace'] === '/books?deleted=1');
      await save.click();
      await reply;
      assertEquals(page.url(), peer.url);
      const count = peer.events.length;
      const live = peer.connections.at(-1)!;
      peer.render(live);
      peer.render(live);
      await page.waitForURL(books);
      await page.goBack();
      assertEquals(page.url(), before);
      assertEquals(peer.events.length, count);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`live client: ${engine.name()}`, async () => {
    const peer = fixture();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      await holdCallbacks(page);
      const violations = await cspViolations(page);
      const errors = pageErrors(page);
      await page.goto(peer.url);
      await page.locator('[data-zev-state="connected"]').waitFor();

      // The browser rejects forms that the Erlang endpoint cannot accept.
      // Multibyte cases distinguish UTF-8 byte limits from character counts.
      for (const kind of ['event', 'value', 'key', 'fields', 'body']) {
        await page.evaluate((kind) => {
          const form = document.querySelector<HTMLFormElement>('#editor')!;
          const name = document.querySelector<HTMLInputElement>('#name')!;
          const team = document.querySelector<HTMLInputElement>('#team')!;
          const extra: HTMLInputElement[] = [];
          const add = (key: string) => {
            const input = document.createElement('input');
            input.name = key;
            input.value = 'x';
            form.append(input);
            extra.push(input);
          };
          if (kind === 'event') form.dataset.zevChange = 'validate\n';
          if (kind === 'value') name.value = 'é'.repeat(4097);
          if (kind === 'key') add('é'.repeat(65));
          if (kind === 'fields') { for (let index = 0; index < 61; index++) add(`extra${index}`); }
          if (kind === 'body') {
            name.value = 'x'.repeat(8192);
            team.value = 'x'.repeat(8192);
          }
          name.dispatchEvent(new Event('input', { bubbles: true }));
          for (const input of extra) input.remove();
          form.dataset.zevChange = 'validate';
          name.value = 'Alice';
          team.value = 'Blue';
        }, kind);
        assertEquals(peer.events.length, 0, `${kind} limit allowed an invalid event`);
        assert((await page.getByRole('status').innerText()).includes('This form cannot be sent.'));
      }

      await page.locator('#team').fill('Red');
      await until(() => peer.events.some((event) => event.fields.team === 'Red'), 'team validation');
      await page.locator('#name').fill('A');
      await page.locator('#error').waitFor();
      assertEquals(await page.locator('#name').getAttribute('aria-invalid'), 'true');
      await page.locator('#name').fill('Draft Name');
      await until(() => peer.events.some((event) => event.fields.name === 'Draft Name'), 'name validation');
      await page.evaluate(() => {
        const input = document.querySelector<HTMLInputElement>('#name')!;
        input.focus();
        input.setSelectionRange(2, 7, 'backward');
        globalThis.scrollTo(0, 820);
        document.querySelector('#scroller')!.scrollTop = 440;
      });
      const before = await page.evaluate(() => ({
        x: scrollX,
        y: scrollY,
        top: document.querySelector('#scroller')!.scrollTop,
      }));
      peer.remote({ name: 'Remote', team: 'Green' });
      await page.getByText('Saved: Remote / Green', { exact: true }).waitFor();
      assertEquals(await page.locator('#name').inputValue(), 'Draft Name');
      assertEquals(await page.locator('#team').inputValue(), 'Red');
      const after = await page.evaluate(() => {
        const input = document.querySelector<HTMLInputElement>('#name')!;
        return {
          id: document.activeElement?.id,
          start: input.selectionStart,
          end: input.selectionEnd,
          direction: input.selectionDirection,
          x: scrollX,
          y: scrollY,
          top: document.querySelector('#scroller')!.scrollTop,
        };
      });
      assertEquals(after, { id: 'name', start: 2, end: 7, direction: 'backward', ...before });

      // An old validation reply cannot replace typing performed after its event.
      peer.hold(true);
      await page.locator('#name').fill('Earlier Draft');
      await until(
        () => peer.events.some((event) => event.fields.name === 'Earlier Draft'),
        'held validation',
      );
      const earlier = peer.events.at(-1)!;
      await page.locator('#name').fill('Newer Draft');
      peer.render(peer.active(), earlier.seq);
      await until(
        () => peer.events.some((event) => event.fields.name === 'Newer Draft'),
        'coalesced validation',
      );
      assertEquals(await page.locator('#name').inputValue(), 'Newer Draft');
      peer.hold(false);
      peer.render(peer.active());

      // Recovery sends validation only, omitting hidden/password/file controls.
      peer.hold(true);
      await page.locator('#name').fill('Recovered Draft');
      await until(() => peer.events.some((event) => event.fields.name === 'Recovered Draft'), 'held draft');
      peer.drop();
      peer.hold(false);
      await until(
        () => peer.events.filter((event) => event.fields.name === 'Recovered Draft').length >= 2,
        'recovery validation',
        15000,
      );
      await page.locator('[data-zev-state="connected"]').waitFor();
      const recovery = peer.events.at(-1)!;
      assertEquals(recovery.event, 'validate');
      for (const excluded of ['hidden', 'password', 'file']) assert(!(excluded in recovery.fields));
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 0);
      assertEquals(peer.connections.at(-1)!.document, peer.connections[0].document);

      await page.locator('#name').fill('Latest Save');
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await until(
        () => peer.events.some((event) => event.event === 'save' && event.fields.name === 'Latest Save'),
        'current form save',
      );
      await page.getByText('Saved: Latest Save / Red', { exact: true }).waitFor();
      await page.locator('[data-zev-live][aria-busy="false"]').waitFor();
      // HTTP 204 alone never acknowledges a save. A committed but unacknowledged
      // save remains uncertain and is never retried during reconnection.
      peer.hold(true);
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await until(() => peer.events.filter((event) => event.event === 'save').length === 2, 'lost-ack save');
      assertEquals(await page.locator('[data-zev-live]').getAttribute('aria-busy'), 'true');
      assertEquals(await page.getByRole('status').innerText(), 'Saving…');
      assertEquals(await page.locator('#name').isEnabled(), true, 'saving disabled draft editing');
      peer.drop();
      peer.hold(false);
      await until(
        async () => (await page.locator('[data-zev-status]').innerText()).includes('was uncertain'),
        'uncertain save notice',
        15000,
      );
      await page.locator('[data-zev-state="connected"]').waitFor();
      assertEquals(await page.locator('[data-zev-live]').getAttribute('aria-busy'), 'false');
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 2);

      // Neither an obsolete terminal frame nor an obsolete HTTP 403 can clear
      // the protected content belonging to a newer page lifetime.
      await page.evaluate(() => {
        (globalThis as HeldCallbacks).holdLiveChunk = true;
      });
      peer.send(peer.active(), 'event: zev-ended\ndata: {}\n\n');
      await until(
        async () => await page.evaluate(() => !!(globalThis as HeldCallbacks).liveChunkHeld),
        'held frame',
      );
      await restored(page, peer);
      await page.evaluate(() => (globalThis as HeldCallbacks).releaseLiveChunk!());
      assertEquals(await page.locator('#name').inputValue(), 'Latest Save');
      assertEquals(await page.locator('[data-zev-state="connected"]').count(), 1);
      await page.evaluate(() => {
        (globalThis as HeldCallbacks).holdLiveReply = true;
      });
      await page.locator('#name').fill('Restored Draft');
      await until(
        async () => await page.evaluate(() => !!(globalThis as HeldCallbacks).liveReplyHeld),
        'held HTTP reply',
      );
      await restored(page, peer);
      await page.evaluate(() => (globalThis as HeldCallbacks).releaseLiveReply!());
      assertEquals(await page.locator('#name').inputValue(), 'Restored Draft');
      assertEquals(await page.locator('[data-zev-state="connected"]').count(), 1);
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 2);

      // Even unnamed/comment frames are bounded; an invalid stream reconnects
      // without replaying a prior save or discarding the draft.
      const beforeOverflow = peer.connections.length;
      peer.send(peer.active(), ':' + 'x'.repeat(65537) + '\n\n');
      await until(() => peer.connections.length > beforeOverflow, 'oversized frame did not reconnect', 15000);
      await page.locator('[data-zev-state="connected"]').waitFor();
      assertEquals(await page.locator('#name').inputValue(), 'Restored Draft');
      assertEquals(peer.events.filter((event) => event.event === 'save').length, 2);

      // A half-open stream stays open at the peer but stops delivering bytes.
      // Exercise the real 15-second idle deadline once, rather than shortening
      // production timing through a test-only option.
      if (engine.name() === 'chromium') {
        const beforeIdle = peer.connections.length;
        await until(() => peer.connections.length > beforeIdle, 'idle stream did not reconnect', 20000);
        await page.locator('[data-zev-state="connected"]').waitFor();
        assertEquals(await page.locator('#name').inputValue(), 'Restored Draft');
        assertEquals(peer.events.filter((event) => event.event === 'save').length, 2);
      }

      peer.send(peer.active(), 'event: zev-ended\ndata: {}\n\n');
      await page.locator('[data-zev-state="ended"]').waitFor();
      assertEquals(await page.locator('input').count(), 0);
      assertEquals(await page.locator('#saved').count(), 0);
      assertEquals(await page.getByRole('status').innerText(), 'Access ended. Reload to continue.');
      peer.deny();
      await page.reload();
      await page.locator('[data-zev-state="ended"]').waitFor();
      assertEquals(await page.locator('input').count(), 0, 'HTTP 403 retained protected form fields');
      assertEquals(await page.getByRole('status').innerText(), 'Access ended. Reload to continue.');
      assertEquals(violations, []);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`live client recovery payloads: ${engine.name()}`, async () => {
    const peer = fixture();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const violations = await cspViolations(page);
      const errors = pageErrors(page);
      await page.goto(peer.url);
      await page.locator('[data-zev-state="connected"]').waitFor();

      // Recovery must leave an oversized browser draft editable on the same
      // connection, with a useful notice, rather than remounting forever.
      const oversized = 'é'.repeat(4097);
      await page.locator('#name').fill(oversized);
      const beforeOversized = peer.connections.length;
      peer.drop();
      await until(() => peer.connections.length > beforeOversized, 'oversized draft did not remount', 15000);
      await page.locator('[data-zev-state="connected"]').waitFor();
      assertEquals(await page.locator('#name').inputValue(), oversized);
      assertEquals(await page.getByRole('button', { name: 'Save', exact: true }).isEnabled(), true);
      assert((await page.getByRole('status').innerText()).includes('Check its field names and sizes'));
      const oversizedConnection = peer.active().id;
      await page.locator('#name').fill('Corrected size');
      await until(
        () =>
          peer.events.some((event) =>
            event.connection === oversizedConnection && event.fields.name === 'Corrected size'
          ),
        'corrected draft did not validate',
      );
      assertEquals(peer.events.at(-1)!.seq, 1, 'invalid recovery consumed an event sequence');
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.getByText('Saved: Corrected size / Blue', { exact: true }).waitFor();
      await page.locator('[data-zev-live][aria-busy="false"]').waitFor();
      assertEquals(peer.active().id, oversizedConnection, 'correcting the draft reconnected');
      assertEquals(await page.getByRole('status').innerText(), 'Connected.');

      // A 400 is rejected before the worker sees the event. Keep the current
      // owner and reuse its sequence after the user fixes the rejected draft.
      peer.rejectNext();
      const beforeRejected = peer.connections.length;
      peer.drop();
      await until(() => peer.connections.length > beforeRejected, 'rejected recovery did not remount', 15000);
      await until(() => peer.rejected.length === 1, 'recovery payload was not rejected');
      await page.locator('[data-zev-state="connected"]').waitFor();
      assert((await page.getByRole('status').innerText()).includes('This form cannot be sent.'));
      assertEquals(await page.getByRole('button', { name: 'Save', exact: true }).isEnabled(), true);
      const rejectedConnection = peer.active().id;
      assertEquals(peer.rejected[0].seq, 1);
      await page.locator('#name').fill('Corrected rejection');
      await until(
        () =>
          peer.events.some((event) =>
            event.connection === rejectedConnection && event.fields.name === 'Corrected rejection'
          ),
        'rejected draft could not be corrected',
      );
      assertEquals(peer.events.at(-1)!.seq, 1, 'HTTP 400 consumed an event sequence');
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.getByText('Saved: Corrected rejection / Blue', { exact: true }).waitFor();
      await page.locator('[data-zev-live][aria-busy="false"]').waitFor();
      assertEquals(peer.active().id, rejectedConnection, 'HTTP 400 replaced the component');
      assertEquals(await page.getByRole('status').innerText(), 'Connected.');

      // A queued explicit Save has not reached the server. Explain its loss
      // after disconnect, keep the draft, and require another explicit Save.
      peer.hold(true);
      await page.locator('#name').fill('Queued save draft');
      await until(
        () => peer.events.some((event) => event.fields.name === 'Queued save draft'),
        'held validation',
      );
      const saves = peer.events.filter((event) => event.event === 'save').length;
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      assertEquals(peer.events.filter((event) => event.event === 'save').length, saves);
      const beforeQueued = peer.connections.length;
      peer.drop();
      peer.hold(false);
      await until(() => peer.connections.length > beforeQueued, 'queued save did not reconnect', 15000);
      await page.locator('[data-zev-state="connected"]').waitFor();
      assertEquals(await page.locator('#name').inputValue(), 'Queued save draft');
      assert(
        (await page.getByRole('status').innerText()).includes(
          'Your save was not sent; save again when connected.',
        ),
      );
      assertEquals(
        peer.events.filter((event) => event.event === 'save').length,
        saves,
        'queued save was replayed',
      );
      await page.getByText('Saved: Corrected rejection / Blue', { exact: true }).waitFor();
      await page.getByRole('button', { name: 'Save', exact: true }).click();
      await page.getByText('Saved: Queued save draft / Blue', { exact: true }).waitFor();
      await page.locator('[data-zev-live][aria-busy="false"]').waitFor();
      assertEquals(peer.events.filter((event) => event.event === 'save').length, saves + 1);
      assertEquals(await page.getByRole('status').innerText(), 'Connected.');
      assertEquals(violations, []);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });
}

function componentPeer() {
  const editor = (message = 'Ready') =>
    `<output id="result">${message}</output>
<form id="edit" data-zev-change="check" data-zev-submit="save">
<input id="name" name="name"><input type="hidden" name="hidden" value="token"><button>Save</button>
</form><input id="inside" form="edit" name="inside" value="included">`;
  const note = `<form id="note" data-zev-submit="post"><input id="file" type="file" name="file">
<button>Post</button></form><input id="foreign" name="name" form="edit" value="other">`;
  const initial = { editor: editor(), note, broken: 'Broken', failed: 'Failed' };
  const connections: { document: string; regions: string[] }[] = [];
  const events: LiveEvent[] = [];
  const remounts: unknown[] = [];
  let stream: ReadableStreamDefaultController<Uint8Array>;
  let version = 0;
  let status = 204;
  function render(regions: Record<string, unknown>) {
    const frame = { connection: String(connections.length), version: version++, regions };
    stream.enqueue(encoder.encode(`event: zev-render\ndata: ${JSON.stringify(frame)}\n\n`));
  }
  const roots = Object.entries(initial).map(([id, html]) => root(id, html)).join('');
  const server = serve(() =>
    `${roots}
<button form="edit" id="outside">Outside</button>
<input form="edit" type="hidden" name="elements" value="private">
<input form="edit" type="hidden" name="name" value="private">`, async (request) => {
    const multipart = request.headers.get('x-zev-event');
    const body = multipart ? JSON.parse(multipart) : await request.json();
    if (body.op === 'connect') {
      connections.push(body);
      version = 0;
      return new Response(
        new ReadableStream<Uint8Array>({
          start(controller) {
            stream = controller;
            const active = { instance: 1, ack: 0, html: note };
            if (connections.length > 1) return render({ note: active });
            render({
              editor: { instance: 1, ack: 0, pending: true },
              broken: { instance: 1, ack: 0, html: 42 },
              failed: { instance: 1, ack: 0, failed: true },
              note: active,
            });
          },
        }),
        { headers: { 'content-type': 'text/event-stream' } },
      );
    }
    assertEquals(body.connection, String(connections.length));
    if (body.op === 'remount') {
      remounts.push(body);
      return new Response(null, { status: 204 });
    }
    if (multipart) {
      const file = (await request.formData()).get('file');
      assert(file instanceof File);
      assertEquals(await file.text(), 'example');
      body.fields = { file: file.name };
    }
    events.push(body);
    return new Response(null, { status });
  });
  return {
    url: `http://127.0.0.1:${(server.addr as Deno.NetAddr).port}/edit?id=1`,
    editor,
    note,
    render,
    connections,
    events,
    remounts,
    respond(code: number) {
      status = code;
    },
    close: () => server.shutdown(),
  };
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`a field named id cannot transfer a draft to a different form: ${engine.name()}`, async () => {
    const peer = componentPeer();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await page.goto(peer.url);
      await page.locator('[data-zev-region="note"][data-zev-state="connected"]').waitFor();
      const documents = await page.evaluateHandle(() => {
        const seen = new Set<Document>();
        let updates = 0;
        document.querySelector('[data-zev-region="editor"]')!.addEventListener('zev:updating', (e) => {
          const fragment: DocumentFragment = (e as CustomEvent).detail.fragment;
          seen.add(fragment.ownerDocument);
          // Controllers can read and change an otherwise unchanged part of every render.
          fragment.querySelector('output')!.textContent = 'Update ' + ++updates;
        });
        return seen;
      });
      const render = async (owner: string, count: number) => {
        const html = `<form id="${owner}"><input type="hidden" name="id" value="42">` +
          '<input id="draft" name="draft" value="server"></form><output></output>';
        peer.render({ editor: { instance: 1, ack: 0, html } });
        await page.getByText('Update ' + count, { exact: true }).waitFor();
      };
      await render('first', 1);
      const draft = page.locator('#draft');
      await draft.fill('private');
      const field = await draft.elementHandle();
      await render('first', 2);
      assert(await field.evaluate((node) => node === document.activeElement));
      assertEquals(await draft.inputValue(), 'private');
      await render('second', 3);
      assertEquals(await draft.inputValue(), 'server');
      assert(await draft.evaluate((node) => node !== document.activeElement));
      assertEquals(await documents.evaluate((seen) => seen.size), 3);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`independent live components: ${engine.name()}`, async () => {
    const peer = componentPeer();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      const errors = pageErrors(page);
      await holdCallbacks(page);
      await page.goto(peer.url);
      const editor = page.locator('[data-zev-region="editor"]');
      const note = page.locator('[data-zev-region="note"]');
      const save = editor.locator('button');
      const post = note.locator('button');
      await page.locator('[data-zev-region="note"][data-zev-state="connected"]').waitFor();
      assertEquals(peer.connections.length, 1);
      assertEquals(peer.connections[0].regions, ['editor', 'note', 'broken', 'failed']);
      assertEquals(await page.locator('[data-zev-state="failed"]').count(), 2);
      assert(await save.isDisabled());
      await page.locator('#name').fill('Draft');
      await page.locator('#name').blur();
      peer.render({ editor: { instance: 1, ack: 0, html: peer.editor() } });
      await until(() => peer.events.length === 1, 'draft typed during mount was not validated');
      assertEquals(peer.events[0].fields, { name: 'Draft', inside: 'included' });
      peer.render({ editor: { instance: 1, ack: 1 } });
      await until(() => save.isEnabled(), 'editor validation did not complete');
      await page.locator('#outside').click();
      assertEquals(await editor.getAttribute('aria-busy'), 'false');
      await page.evaluate(() => {
        (globalThis as HeldCallbacks).holdLiveReply = true;
      });
      await save.click();
      await until(
        async () => await page.evaluate(() => !!(globalThis as HeldCallbacks).liveReplyHeld),
        'save was not sent',
      );
      assertEquals(peer.events[1].fields, { name: 'Draft', inside: 'included', hidden: 'token' });
      assert(await page.locator('#foreign').isEnabled());

      // The editor's pending request and IME composition cannot hold up a sibling.
      await page.locator('#name').dispatchEvent('compositionstart');
      await post.click();
      await until(() => peer.events.length === 3, 'sibling blocked by pending save');
      assertEquals(peer.events.map(({ region, instance, seq }) => [region, instance, seq]), [
        ['editor', 1, 1],
        ['editor', 1, 2],
        ['note', 1, 1],
      ]);
      peer.render({
        editor: { instance: 1, ack: 1, html: peer.editor('Deferred') },
        note: { instance: 1, ack: 1, html: peer.note + '<p>Posted</p>' },
      });
      await page.getByText('Posted', { exact: true }).waitFor();
      assertEquals(await page.locator('#result').innerText(), 'Ready');
      assertEquals(await editor.getAttribute('aria-busy'), 'true');
      await page.locator('#name').dispatchEvent('compositionend');
      await page.getByText('Deferred').waitFor();

      // A worker restart supersedes both the old HTTP reply and the old queue.
      peer.render({ editor: { instance: 2, ack: 0, html: peer.editor('Restarted') } });
      await until(() => peer.events.length === 4, 'replacement did not validate the editor draft');
      assertEquals(peer.events[3], {
        op: 'event',
        connection: '1',
        instance: 2,
        region: 'editor',
        event: 'check',
        seq: 1,
        fields: { name: 'Draft', inside: 'included' },
      });
      peer.render({ editor: { instance: 2, ack: 1, html: peer.editor() } });
      await until(() => save.isEnabled(), 'replacement did not finish validation');
      await page.evaluate(() => (globalThis as HeldCallbacks).releaseLiveReply!());
      assert((await editor.innerText()).includes('was uncertain'));
      assertEquals(await page.locator('#name').inputValue(), 'Draft');

      peer.respond(409);
      await save.click();
      await until(() => peer.remounts.length === 1, 'stale editor did not request a remount');
      assertEquals(peer.remounts, [{ op: 'remount', connection: '1', region: 'editor', instance: 2 }]);
      assert(await save.isDisabled());
      peer.respond(204);
      peer.render({ editor: { instance: 2, ack: 2, html: peer.editor('Stale') } });
      await post.click();
      await until(() => peer.events.length === 6, 'targeted remount blocked the sibling');
      assertEquals(peer.events[5].seq, 2);
      assertEquals(await page.locator('#result').innerText(), 'Ready');
      peer.render({
        editor: { instance: 3, ack: 0, html: peer.editor() },
        note: { instance: 1, ack: 2, html: peer.note },
      });
      await until(() => peer.events.length === 7, 'remount did not recover');
      assertEquals(peer.events[6].event, 'check');
      assertEquals(peer.events[6].instance, 3);
      assertEquals(peer.events[6].seq, 1);
      assertEquals(peer.events.filter(({ event }) => event === 'save').length, 2);
      peer.render({ editor: { instance: 3, ack: 1, ended: true } });
      await page.locator('[data-zev-region="editor"][data-zev-state="ended"]').waitFor();
      assertEquals(await editor.locator('input').count(), 0);

      // The first root no longer has its CSRF attribute. The remaining root
      // can still upload, and a document reconnect skips all terminal roots.
      await page.locator('#file').setInputFiles({
        name: 'note.txt',
        mimeType: 'text/plain',
        buffer: Buffer.from('example'),
      });
      peer.respond(410);
      await post.click();
      await until(() => peer.connections.length === 2, 'lost stream did not reconnect');
      assertEquals(peer.events[7].fields, { file: 'note.txt' });
      assertEquals(peer.events[7].seq, 3);
      assertEquals(peer.connections[1].regions, ['note']);
      assertEquals(peer.connections[1].document, peer.connections[0].document);
      await page.locator('[data-zev-region="note"][data-zev-state="connected"]').waitFor();
      assertEquals(peer.events.length, 8);
      assertEquals(errors, []);
    } finally {
      await browser.close();
      await peer.close();
    }
  });

  Deno.test(`live component deadlines: ${engine.name()}`, async () => {
    const peer = componentPeer();
    const browser = await launch(engine);
    try {
      const page = await browser.newPage();
      await page.clock.install();
      await page.goto(peer.url);
      const editor = page.locator('[data-zev-region="editor"]');
      const note = page.locator('[data-zev-region="note"]');
      await page.locator('[data-zev-region="note"][data-zev-state="connected"]').waitFor();
      peer.render({ editor: { instance: 1, ack: 0, html: peer.editor('Mounted') } });
      await page.getByText('Mounted').waitFor();
      await note.locator('button').click();
      await until(() => peer.events.length === 1, 'missing post');
      // Keep the shared stream alive while withholding both the note's
      // acknowledgement and its subsequent replacement instance.
      for (const checkpoint of ['Waiting', 'Recovering', 'Still waiting', 'Expired']) {
        await page.clock.fastForward(11000);
        peer.render({ editor: { instance: 1, ack: 0, html: peer.editor(checkpoint) } });
        await page.getByText(checkpoint).waitFor();
        if (checkpoint === 'Recovering') await until(() => peer.remounts.length === 1, 'missing remount');
      }
      assertEquals(peer.remounts, [{ op: 'remount', connection: '1', region: 'note', instance: 1 }]);
      assertEquals(peer.connections.length, 1);
      assertEquals(await note.getAttribute('data-zev-state'), 'failed');
      assertEquals(await editor.getAttribute('data-zev-state'), 'connected');
      assert(await editor.locator('button').isEnabled());
      assertEquals(peer.events.length, 1);
    } finally {
      await browser.close();
      await peer.close();
    }
  });
}
