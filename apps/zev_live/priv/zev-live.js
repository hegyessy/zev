/* Independent live components share a single ordered stream per document. */
(() => {
  'use strict';
  const roots = document.querySelectorAll('[data-zev-live]');
  if (!roots.length || typeof ZevMorph === 'undefined') return;
  const wrappers = new Map();
  for (const root of roots) {
    const region = root.dataset.zevRegion;
    const content = root.querySelector(':scope > [data-zev-content]');
    const status = root.querySelector(':scope > [data-zev-status]');
    if (!region || !content || !status || wrappers.has(region) || root.dataset.zevStarted ||
        root.parentElement?.closest('[data-zev-live]')) return;
    wrappers.set(region, { root, content, status });
  }

  const firstRoot = roots[0];
  const csrf = firstRoot.dataset.zevCsrf;
  const documentId = crypto.randomUUID();
  const encoder = new TextEncoder();
  // The host layout may set <base> for assets. Post to the document itself.
  const endpoint = location.href;
  function destination(path) {
    if (!path || path.length > 2048 || !path.startsWith('/') || path.startsWith('//') ||
        /[^!-~]|[\\#]/.test(path)) return;
    const url = new URL(path, endpoint);
    if (url.origin === location.origin) return url.href;
  }
  let limits = { request_bytes: 16384, max_fields: 64, field_bytes: 8192, upload_bytes: 524288,
    frame_bytes: Number(firstRoot.dataset.zevFrameBytes) || 65536,
    transport_timeout_ms: Number(firstRoot.dataset.zevTimeoutMs) || 15000 };
  let stream;
  let retry;
  let handshake;
  let attempts = 0;
  let connection;
  let version = -1;

  // A control named "id" shadows the form's id property.
  const elementId = (node) => node && Element.prototype.getAttribute.call(node, 'id');
  function ownerId(element) {
    if (element.hasAttribute('form')) return element.getAttribute('form');
    return elementId(element.form || element.closest('form'));
  }
  const editable = (element) => element instanceof HTMLInputElement
    ? !['hidden', 'password', 'file', 'submit', 'button', 'reset', 'image'].includes(element.type)
    : element instanceof HTMLTextAreaElement || element instanceof HTMLSelectElement;
  const identity = (element) => [ownerId(element),
    element.name, element.localName, element.type,
    ['checkbox', 'radio'].includes(element.type) ? element.value : ''].join('\n');

  function formData(form, recovery, submitter) {
    // Native FormData follows form= across the entire document. Preserve
    // same-region associations without including another region's controls.
    const content = form.closest('[data-zev-content]');
    // A field named "elements" can shadow the form's own collection.
    const controls = Reflect.get(HTMLFormElement.prototype, 'elements', form);
    // Omit controls individually. A hidden fallback and a checkbox may
    // deliberately share a name. Disabling a fieldset would hide both.
    const omitted = [];
    for (const element of controls) {
      if (element instanceof HTMLFieldSetElement || element.hasAttribute('disabled')) continue;
      if (!content.contains(element) || (recovery && !editable(element))) omitted.push(element);
    }
    try {
      for (const element of omitted) element.setAttribute('disabled', '');
      return new FormData(form, submitter);
    } finally {
      for (const element of omitted) element.removeAttribute('disabled');
    }
  }
  function fields(form, recovery = false, submitter, upload = false) {
    const values = Object.create(null);
    let count = 0;
    for (const [name, value] of formData(form, recovery, submitter)) {
      if (value instanceof File && (!upload || (!value.name && !value.size))) continue;
      if (!name || encoder.encode(name).length > 128 || ++count > limits.max_fields) {
        throw new Error('Form has too many or invalid field names');
      }
      if (typeof value === 'string' ? encoder.encode(value).length > limits.field_bytes : value.size > limits.upload_bytes) {
        throw new Error('Form value is too large');
      }
      if (Object.hasOwn(values, name)) {
        if (!Array.isArray(values[name])) values[name] = [values[name]];
        values[name].push(value);
      } else values[name] = value;
    }
    return values;
  }
  function post({ body, headers }, signal) {
    return fetch(endpoint, { method: 'POST', body, signal,
      headers: { 'x-csrf-token': csrf, 'x-zev-live': 'components',
        'content-type': 'application/json', accept: 'application/json', ...headers },
      mode: 'same-origin', cache: 'no-store', redirect: 'error' });
  }
  async function encodeEvent(meta, values) {
    const entries = Object.entries(values).flatMap(([name, value]) =>
      (Array.isArray(value) ? value : [value]).map((entry) => [name, entry]));
    if (!entries.some(([, value]) => value instanceof File)) {
      const body = JSON.stringify({ ...meta, fields: values });
      if (encoder.encode(body).length > limits.request_bytes) throw new Error('Form is too large');
      return { body };
    }
    // The browser supplies multipart boundaries and escaping. Measure the exact
    // encoded body before sending; no base64 copies or reserved field names.
    const total = entries.reduce((size, [, value]) => size + (value instanceof File ? value.size : encoder.encode(value).length), 0);
    if (total > limits.request_bytes) throw new Error('Form is too large');
    const data = new FormData();
    for (const [name, value] of entries) data.append(name, value);
    const encoded = new Response(data);
    const body = await encoded.blob();
    if (body.size > limits.request_bytes) throw new Error('Form is too large');
    return { body, headers: {
      'content-type': encoded.headers.get('content-type'), 'x-zev-event': JSON.stringify(meta) } };
  }

  function applyDelta(html, { base, prefix, suffix, insert }, previousVersion) {
    if (base !== previousVersion || typeof insert !== 'string' ||
        !Number.isSafeInteger(prefix) || prefix < 0 || !Number.isSafeInteger(suffix) || suffix < 0) {
      return;
    }
    // Only surrogate pairs occupy two UTF-16 units per code point. Count
    // them without allocating an array of every character in the region.
    const pairs = /[\uD800-\uDBFF][\uDC00-\uDFFF]/g;
    let points = html.length;
    while (pairs.test(html)) points--;
    if (prefix + suffix > points) return;
    let left = prefix, right = points - suffix;
    if (points !== html.length) {
      // A failed global test rewinds lastIndex. Each earlier pair moves
      // the corresponding slice boundary one code unit to the right.
      while (pairs.test(html) && pairs.lastIndex - 2 < right) {
        if (pairs.lastIndex - 2 < left) left++;
        right++;
      }
    }
    return html.slice(0, left) + insert + html.slice(right);
  }

  // References are disjoint UTF-16 slices of the previous server HTML.
  // Verify the whole edit before handing a complete fragment to controllers.
  function applyParts(html, { base, parts, units }, previousVersion) {
    if (base !== previousVersion || !Array.isArray(parts) || !parts.length || parts.length > 4097 ||
        !Number.isSafeInteger(units) || units < 0 || units > limits.frame_bytes) return;
    const ranges = [], chunks = [];
    const split = (i) => i < html.length && /[\uDC00-\uDFFF]/.test(html[i]);
    for (const part of parts) {
      if (typeof part === 'string') {
        chunks.push(part);
        continue;
      }
      if (!Array.isArray(part) || part.length !== 2) return;
      const [start, length] = part;
      if (!Number.isSafeInteger(start) || !Number.isSafeInteger(length) || start < 0 || length <= 0 ||
          start + length > html.length || split(start) || split(start + length)) return;
      ranges.push(part);
      chunks.push(html.slice(start, start + length));
    }
    ranges.sort((a, b) => a[0] - b[0]);
    let end = 0;
    for (const [start, length] of ranges) {
      if (start < end) return;
      end = start + length;
    }
    const result = chunks.join('');
    if (ranges.length && result.length === units) return result;
  }

  function component(region, { root, content, status }) {
    root.dataset.zevStarted = 'true';
    const selectAll = (selector) => [...content.querySelectorAll(selector)];
    const drafts = new Map();
    const changes = new Map();
    const invalidForms = new Set();
    const blocked = new Map();
    let epoch = 0;
    let serverHtml;
    let pendingVersion;
    let seq = 0;
    let busy;
    let submission;
    let connectedBefore = false;
    let mounted = false;
    let ready = false;
    let terminal;
    let uncertain = false;
    let unsent = false;
    let composing = false;
    let instance;
    let remount;
    let deadline;

    const announce = (name, detail) => root.dispatchEvent(new CustomEvent(`zev:${name}`, {
      detail: { connection, epoch, region, ...detail },
    }));
    const message = (text) => { status.textContent = text; };
    const formById = (id) => selectAll('form[id]').find((form) => elementId(form) === id);
    const controls = () => selectAll('input[id],textarea[id],select[id]')
      .filter((element) => editable(element) && element.form && elementId(element.form));
    function idleMessage() {
      if (busy?.submit) return;
      const notices = [];
      if (invalidForms.size) notices.push('This form cannot be sent. Check its field names and sizes, then edit it and try again.');
      if (unsent) notices.push('Your save was not sent; save again when connected.');
      if (uncertain) notices.push('The save result was uncertain. Saved information is now current. Review it before saving again.');
      message(notices.join(' ') || 'Connected.');
    }

    function unblock() {
      for (const [button, disabled] of blocked) button.disabled = disabled;
      blocked.clear();
    }
    function gate() {
      unblock();
      root.dataset.zevState = terminal || (ready ? 'connected' : 'connecting');
      root.setAttribute('aria-busy', busy?.submit ? 'true' : 'false');
      if (ready || terminal) return;
      const submitting = new Set(selectAll('form[id][data-zev-submit]'));
      for (const button of selectAll('button,input[type="submit"],input[type="image"]')) {
        if (submitting.has(button.form) && (button.type === 'submit' || button.type === 'image')) {
          blocked.set(button, button.disabled);
          button.disabled = true;
        }
      }
    }
    function remember(form) {
      for (const element of controls().filter((element) => element.form === form)) {
        drafts.set(element.id, {
          identity: identity(element), value: element.value, checked: element.checked,
          selected: element instanceof HTMLSelectElement
            ? [...element.selectedOptions].map((option) => option.value) : undefined,
        });
      }
    }
    function mergeDrafts(fragment) {
      for (const element of fragment.querySelectorAll('input[id],textarea[id],select[id]')) {
        const draft = drafts.get(element.id);
        if (!draft || !editable(element) || draft.identity !== identity(element)) continue;
        if (element instanceof HTMLInputElement) {
          element.setAttribute('value', draft.value);
          element.value = draft.value;
          element.toggleAttribute('checked', !!draft.checked);
          element.checked = !!draft.checked;
        } else if (element instanceof HTMLTextAreaElement) {
          element.textContent = draft.value;
        } else {
          for (const option of element.options) {
            const selected = draft.selected.includes(option.value);
            option.toggleAttribute('selected', selected);
            option.selected = selected;
          }
        }
      }
    }

    // Values and selection belong to the browser draft; errors and other markup
    // still belong to the render. Never skip an entire dirty form during a morph.
    function flush() {
      if (composing || pendingVersion === undefined) return;
      const version = pendingVersion;
      pendingVersion = undefined;
      const active = document.activeElement;
      const activeId = content.contains(active) && elementId(active);
      const focus = activeId ? {
        id: activeId, identity: identity(active), start: active.selectionStart,
        end: active.selectionEnd, direction: active.selectionDirection,
      } : undefined;
      const scroll = [...content.querySelectorAll('[id]'), content].map((element) => ({
        element, id: elementId(element), top: element.scrollTop, left: element.scrollLeft,
      }));
      const x = globalThis.scrollX;
      const y = globalThis.scrollY;
      // Reading forms in earlier fragments can slow later template parses
      // in Chromium. Give this render and its controllers their own document.
      const fragment = document.implementation.createHTMLDocument('').createElement('template');
      fragment.innerHTML = serverHtml;
      if (drafts.size) mergeDrafts(fragment.content);
      unblock();
      announce('updating', { version, fragment: fragment.content });
      ZevMorph.patch(content, fragment.content);
      announce('patched', { version });
      if (drafts.size) {
        const current = new Map(controls().map((element) => [element.id, identity(element)]));
        for (const [id, draft] of drafts) if (current.get(id) !== draft.identity) drafts.delete(id);
      }
      for (const id of invalidForms) if (!formById(id)) invalidForms.delete(id);
      if (focus) {
        const element = content.querySelector(`#${CSS.escape(focus.id)}`);
        if (element && identity(element) === focus.identity && typeof element.focus === 'function') {
          element.focus({ preventScroll: true });
          if (focus.start !== null && focus.start !== undefined && typeof element.setSelectionRange === 'function') {
            element.setSelectionRange(focus.start, focus.end, focus.direction);
          }
        }
      }
      for (const saved of scroll) {
        const element = saved.element.isConnected ? saved.element
          : saved.id && content.querySelector(`#${CSS.escape(saved.id)}`);
        if (element) { element.scrollTop = saved.top; element.scrollLeft = saved.left; }
      }
      globalThis.scrollTo(x, y);
      // Composition can defer the first patch of a replacement. Only
      // revalidate forms that survived that patch, with their new handlers.
      if (!mounted) {
        if (connectedBefore || drafts.size) {
          for (const form of selectAll('form[id][data-zev-change]')) queueChange(form);
        }
        mounted = true;
        connectedBefore = true;
      }
      gate();
      announce('updated', { version });
    }

    function cancel() {
      uncertain ||= !!busy?.submit;
      unsent ||= !!submission;
      epoch++;
      clearTimeout(deadline);
      deadline = undefined;
      remount?.abort();
      remount = undefined;
      if (busy) { clearTimeout(busy.timer); busy.controller.abort(); }
      busy = undefined;
      submission = undefined;
      changes.clear();
      pendingVersion = undefined;
      mounted = false;
      ready = false;
      seq = 0;
      serverHtml = undefined;
      gate();
    }
    function reset(nextInstance, detail) {
      cancel();
      instance = nextInstance;
      const notice = uncertain
        ? 'The save result is uncertain. Reconnecting to refresh saved information; your draft is kept.'
        : 'Connection lost. Reconnecting; your draft is kept.';
      message(detail ? `${detail} ${uncertain ? notice : ''}`.trim() : notice);
    }
    function finish(text = 'Access ended. Reload to continue.', state = 'ended') {
      if (terminal) return;
      terminal = state;
      cancel();
      drafts.clear();
      invalidForms.clear();
      content.replaceChildren();
      root.removeAttribute('data-zev-csrf');
      status.setAttribute('role', 'status');
      message(text);
      root.replaceChildren(status);
      announce('ended');
      owners.delete(region);
      if (!owners.size) stop();
    }
    function failed() {
      finish('This component is unavailable. Reload to try again.', 'failed');
    }

    // A lost response or acknowledgement may mean a write committed. Never
    // replay it. Fence off the old instance until the stream shows its successor.
    async function recover() {
      reset(instance);
      const current = epoch;
      remount = new AbortController();
      let accepted = false;
      deadline = setTimeout(() => {
        if (accepted) failed();
        else disconnected();
      }, limits.transport_timeout_ms);
      try {
        const body = JSON.stringify({ op: 'remount', connection, region, instance });
        const response = await post({ body }, remount.signal);
        if (current !== epoch) return;
        if (response.status === 410) disconnected();
        else if (response.status === 403) finish();
        else if (response.status === 204) accepted = true;
        else failed();
      } catch (_) {
        // The stream may still be readable while outgoing requests fail.
        // Reconnect with the draft intact unless a successor already arrived.
        if (current === epoch) disconnected();
      }
    }

    function complete() {
      if (!busy?.http || !busy.ack) return;
      const url = busy.replace;
      invalidForms.delete(busy.form);
      advance();
      // Consume the result once. Only pagehide tears down the stream:
      // a cancelled navigation or a 204 destination leaves this page active.
      if (url) location.replace(url);
    }
    function reject() {
      invalidForms.add(busy.form);
      unsent ||= busy.submit;
      advance();
    }
    function advance() {
      clearTimeout(busy.timer);
      busy = undefined;
      gate();
      drain();
      if (ready) idleMessage();
    }
    function queueChange(form) {
      const id = elementId(form);
      changes.set(id, { form: id, recovery: !ready });
    }
    async function drain() {
      if (!mounted || pendingVersion !== undefined || busy) return;
      const item = submission || changes.values().next().value;
      if (!item) {
        if (!ready) {
          ready = true;
          gate();
          idleMessage();
          announce('connected');
        }
        return;
      }
      if (submission) submission = undefined;
      else changes.delete(item.form);
      const form = formById(item.form);
      if (!form || (!item.submit && !form.hasAttribute('data-zev-change'))) { drain(); return; }
      const current = epoch;
      const controller = new AbortController();
      const request = { seq: seq + 1, form: item.form, submit: !!item.submit,
        controller, http: false, ack: false };
      busy = request;
      let encoded;
      try {
        const event = item.submit ? item.event : form.dataset.zevChange;
        if (!event || event.length > 128 || /[^A-Za-z0-9_-]/.test(event)) throw new Error('Invalid event name');
        encoded = await encodeEvent({ op: 'event', connection, instance, seq: request.seq, event, region },
          item.fields || fields(form, item.recovery));
      } catch (_) {
        if (current === epoch) reject();
        return;
      }
      if (current !== epoch) return;
      seq++;
      request.timer = setTimeout(recover, limits.transport_timeout_ms);
      if (request.submit) { unsent = false; uncertain = false; message('Saving…'); gate(); }
      try {
        const response = await post(encoded, controller.signal);
        if (current !== epoch) return;
        if (response.status === 403) { finish(); return; }
        if ([400, 413, 415].includes(response.status)) {
          // Rejected before dispatch. Reuse the sequence after the next edit.
          seq--;
          return reject();
        }
        if (response.status === 410) { disconnected(); return; }
        if (response.status !== 204) { recover(); return; }
        if (request.submit) request.replace = destination(response.headers.get('x-zev-replace'));
        request.http = true;
        complete();
      } catch (_) { if (current === epoch) recover(); }
    }

    function update({ instance: nextInstance, ack, ...view }, previousVersion) {
      if (!Number.isSafeInteger(nextInstance) || nextInstance < 1) return failed();
      if (instance !== undefined && nextInstance < instance) return;
      if (view.ended === true) return finish();
      if (view.failed === true) return failed();
      if (nextInstance === instance && remount) return;
      if (instance === undefined) instance = nextInstance;
      else if (nextInstance !== instance) reset(nextInstance);

      const first = serverHtml === undefined;
      if (!Number.isSafeInteger(ack) || ack < 0 || ack > seq) return failed();
      if (view.pending === true) {
        if (!first) return failed();
        deadline ??= setTimeout(failed, limits.transport_timeout_ms);
        return;
      }
      clearTimeout(deadline);
      // Apply every delta to the last server HTML, even during composition.
      // Only the DOM waits. An acknowledgement alone needs no morph.
      if (first && typeof view.html !== 'string') return failed();
      if (Object.keys(view).length) {
        const html = typeof view.html === 'string' ? view.html :
          Object.hasOwn(view, 'parts') ? applyParts(serverHtml, view, previousVersion) :
          applyDelta(serverHtml, view, previousVersion);
        if (html === undefined) return recover();
        serverHtml = html;
        pendingVersion = version;
        flush();
      }
      if (busy && ack >= busy.seq) { busy.ack = true; complete(); }
      drain();
    }

    function changed(event) {
      const element = event.target;
      if (!editable(element) && !(element instanceof HTMLInputElement && element.type === 'file')) return;
      const form = element.form;
      if (!form || !content.contains(form) || !elementId(form)) return;
      remember(form);
      if (composing || !mounted || !form.hasAttribute('data-zev-change')) return;
      queueChange(form);
      drain();
    }
    content.addEventListener('input', changed);
    content.addEventListener('compositionstart', () => { composing = true; });
    content.addEventListener('compositionend', (event) => {
      composing = false;
      changed(event);
      try { flush(); drain(); } catch (_) { failed(); }
    });
    content.addEventListener('submit', (event) => {
      const form = event.target;
      if (!(form instanceof HTMLFormElement) || !form.hasAttribute('data-zev-submit')) return;
      event.preventDefault();
      if (event.submitter && !content.contains(event.submitter)) return;
      if (!ready || !connection) { message('Wait for the connection before saving.'); return; }
      if (submission || busy?.submit) { message('A save is already pending.'); return; }
      try {
        remember(form);
        submission = { form: elementId(form), event: form.dataset.zevSubmit, submit: true,
          fields: fields(form, false, event.submitter || undefined, true) };
        changes.delete(elementId(form));
        drain();
      } catch (_) {
        invalidForms.add(elementId(form));
        unsent = true;
        idleMessage();
      }
    });
    gate();
    message('Connecting; your draft is kept.');
    return { update, reset, finish, failed };
  }

  function stop() {
    clearTimeout(retry);
    clearTimeout(handshake);
    stream?.abort();
    stream = undefined;
    connection = undefined;
    version = -1;
  }
  function finish(text) {
    for (const owner of owners.values()) owner.finish(text);
  }
  function disconnected(detail) {
    stop();
    for (const owner of owners.values()) owner.reset(undefined, detail);
    const delay = Math.max(1000, Math.min(10000, 1000 * 2 ** Math.min(attempts++, 4) * (0.75 + Math.random() / 2)));
    retry = setTimeout(connect, delay);
  }

  // Arm the stream timeout before any component mount deadline. If no
  // more bytes arrive, reconnect the stream and retain every pending draft.
  function watchStream() {
    clearTimeout(handshake);
    handshake = setTimeout(disconnected, limits.transport_timeout_ms);
  }
  function render(data) {
    const frame = JSON.parse(data);
    if (!frame || typeof frame.connection !== 'string' || !frame.connection || frame.connection.length > 512 ||
        !Number.isSafeInteger(frame.version) || frame.version < 0) {
      throw new Error('Invalid live render');
    }
    if (connection && connection !== frame.connection) throw new Error('Connection changed');
    if (frame.version <= version) return;
    const first = !connection;
    const updates = frame.regions;
    if (!updates || typeof updates !== 'object' || Array.isArray(updates)) throw new Error('Missing live regions');
    if (first && frame.limits) {
      for (const key of Object.keys(limits)) {
        if (!Number.isSafeInteger(frame.limits[key]) || frame.limits[key] < 1) throw new Error('Invalid live limits');
      }
      limits = { ...limits, ...frame.limits };
      watchStream();
    }
    connection = frame.connection;
    // Delta bases identify the previous stream frame, which may have
    // updated only a different component.
    const previousVersion = version;
    version = frame.version;
    if (first) attempts = 0;
    for (const [id, owner] of owners) {
      if (!first && !Object.hasOwn(updates, id)) continue;
      try { owner.update(updates[id], previousVersion); }
      catch (_) { owner.failed(); }
    }
  }

  // Each SSE frame, including incomplete lines and comments, is bounded. CR,
  // LF and CRLF work across reader boundaries; only named Ze'ev events run.
  function parser() {
    let line = '';
    let event = '';
    let data = [];
    let size = 0;
    let skipLF = false;
    function consume() {
      size += encoder.encode(line).length + 1;
      if (size > limits.frame_bytes) throw new Error('Live frame is too large');
      if (!line) {
        const text = data.join('\n');
        if (event === 'zev-ended') finish();
        if (event === 'zev-render' && data.length && stream) {
          render(text);
        }
        event = ''; data = []; size = 0;
      } else {
        const colon = line.indexOf(':');
        const name = colon < 0 ? line : line.slice(0, colon);
        let value = colon < 0 ? '' : line.slice(colon + 1);
        if (value.startsWith(' ')) value = value.slice(1);
        if (name === 'event') event = value;
        if (name === 'data') data.push(value);
      }
      line = '';
    }
    return (text) => {
      for (const character of text) {
        if (character === '\n' && skipLF) { skipLF = false; continue; }
        skipLF = character === '\r';
        if (character === '\r' || character === '\n') consume();
        else line += character;
        if (line.length > limits.frame_bytes || !stream) break;
      }
      if (size + encoder.encode(line).length > limits.frame_bytes) throw new Error('Live frame is too large');
    };
  }
  async function connect() {
    if (!owners.size || stream) return;
    stream = new AbortController();
    const { signal } = stream;
    watchStream();
    try {
      const body = JSON.stringify({ op: 'connect', document: documentId, regions: [...owners.keys()] });
      const response = await post({ body, headers: { accept: 'text/event-stream', 'x-zev-rows': '1' } }, signal);
      if (signal.aborted) return;
      if (response.status === 403) { finish(); return; }
      if ([400, 413, 415].includes(response.status)) {
        finish('This page changed. Reload to continue.');
        return;
      }
      if (response.status === 429) {
        disconnected('Connection limit reached. Close another tab. Retrying with your draft kept.');
        return;
      }
      if (response.status !== 200 || !response.headers.get('content-type')?.startsWith('text/event-stream') || !response.body) {
        throw new Error('Invalid live stream');
      }
      const read = parser();
      const decoder = new TextDecoder('utf-8', { fatal: true });
      const reader = response.body.getReader();
      try {
        while (!signal.aborted) {
          const chunk = await reader.read();
          if (signal.aborted) return;
          if (chunk.done) break;
          watchStream();
          read(decoder.decode(chunk.value, { stream: true }));
        }
      } finally { reader.releaseLock(); }
    } catch (_) {
      // A bad frame or transport failure invalidates the shared stream.
    }
    if (!signal.aborted) disconnected();
  }
  globalThis.addEventListener('pagehide', () => {
    stop();
    for (const owner of owners.values()) owner.reset();
  });
  globalThis.addEventListener('pageshow', (event) => {
    if (event.persisted) connect();
  });
  const owners = new Map();
  for (const [id, wrapper] of wrappers) owners.set(id, component(id, wrapper));
  connect();
})();
