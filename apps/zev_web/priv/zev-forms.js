// A form owns its draft. Only a visitor's action can edit a field.
// Server replies update named outputs and the revision of a confirmed Save.
(() => {
  'use strict';

  function local(path) {
    if (!path?.trim()) return;
    try {
      const url = new URL(path, document.baseURI);
      if (url.origin === location.origin) return url;
    } catch { /* Leave the native form alone. */ }
  }

  // A form control named "closest" can shadow the method on its form.
  const liveRoot = element => Element.prototype.closest.call(element, '[data-zev-live]');

  function enhance(form) {
    if (liveRoot(form) || form.hasAttribute('data-zev-enhanced')) return;
    const action = local(form.getAttribute('action') || location.href);
    const check = local(form.dataset.zevCheck);
    const inline = form.dataset.zevSubmit === 'inline';
    const id = form.getAttribute('id');
    if (!id || (!check && !inline) || !action || check?.pathname === action.pathname ||
        form.method !== 'post' || form.enctype !== 'application/x-www-form-urlencoded' ||
        form.target || document.querySelector('base[target]') || !globalThis.AbortController) return;

    const outsideLive = el => !liveRoot(el);
    const outputs = [...form.querySelectorAll('output[id]:not([data-zev-stream])')].filter(outsideLive);
    const notice = outputs.find(out => !out.hasAttribute('for'));
    // A control named "elements" can shadow the collection. Recheck it
    // before serializing, including controls associated by form=.
    const controls = Reflect.get(HTMLFormElement.prototype, 'elements', form);
    const supported = () => ![...controls].some(el => el.type === 'file' || el.type === 'password' ||
      (el.name && el.localName !== 'output' && !outsideLive(el)));
    if (!notice || !supported()) return;
    const revision = form.querySelector('input[type=hidden][data-zev-revision]');
    form.setAttribute('data-zev-enhanced', '');

    let generation = 0;
    let timer, pending;
    let saving = false;
    let composing = false;
    let review = notice.getAttribute('role') === 'alert';

    function invalidate() {
      generation++;
      clearTimeout(timer);
      pending?.abort();
    }

    async function request(url, intent, body, controller = new AbortController()) {
      const timeout = setTimeout(() => controller.abort(), 15000);
      try {
        const response = await fetch(url, {
          method: 'POST', body, signal: controller.signal, mode: 'same-origin', redirect: 'error',
          headers: { 'zev-form': intent, accept: 'text/html' },
        });
        return await feedback(response, intent);
      } finally {
        clearTimeout(timeout);
      }
    }

    async function feedback(response, intent) {
      const saved = intent === 'save' && response.status === 200;
      if (saved && response.headers.get('zev-form') !== 'saved') throw Error('Missing acknowledgement');
      if (![200, 409, 422].includes(response.status) ||
          !response.headers.get('content-type')?.startsWith('text/html')) throw Error('Unexpected reply');

      // Parse inertly. Never inject markup, replace controls or accept arbitrary
      // hidden fields from a preview, an error or a background notification.
      const template = document.createElement('template');
      template.innerHTML = await response.text();
      const incoming = template.content.getElementById(id);
      if (incoming?.localName !== 'form') throw Error('Missing form');
      const messages = new Map();
      for (const out of outputs) {
        const copy = template.content.getElementById(out.id);
        if (copy?.localName !== 'output' || !incoming.contains(copy)) throw Error('Missing output');
        messages.set(out, copy.textContent);
      }
      let next;
      if (saved && revision) {
        const input = incoming.querySelector('input[type=hidden][data-zev-revision]');
        if (!input?.value || input.name !== revision.name) throw Error('Missing revision');
        next = input.value;
      }
      return { messages, next, saved, conflict: response.status === 409 };
    }

    function show(messages) {
      for (const [out, text] of messages) {
        if (out.textContent !== text) out.textContent = text;
      }
    }

    async function validate() {
      if (!supported()) return;
      const at = generation;
      pending = new AbortController();
      try {
        const body = new URLSearchParams(new FormData(form));
        const { messages } = await request(check, 'check', body, pending);
        if (review) messages.delete(notice);
        if (at === generation) show(messages);
      } catch {
        if (at === generation && !review) notice.textContent = 'Could not check the fields. Save checks them again.';
      }
    }

    function changed(event) {
      invalidate();
      if (saving) return;
      if (!review && event.type === 'input') notice.textContent = '';
      if (!composing && check) timer = setTimeout(validate, 160);
    }

    form.addEventListener('input', changed);
    form.addEventListener('compositionstart', () => { composing = true; invalidate(); });
    form.addEventListener('compositionend', event => { composing = false; changed(event); });
    form.addEventListener('reset', changed);
    globalThis.addEventListener('pagehide', invalidate);

    if (!inline) return;
    form.addEventListener('submit', async event => {
      if (saving) return event.preventDefault();
      const button = event.submitter;
      if (event.defaultPrevented || !supported() || button?.type === 'image' ||
          ['formaction', 'formmethod', 'formtarget', 'formenctype'].some(a => button?.hasAttribute(a))) return;
      const body = new URLSearchParams(new FormData(form, button || undefined));
      event.preventDefault();
      invalidate();
      const at = generation;
      saving = true;
      form.setAttribute('aria-busy', 'true');
      if (button) button.disabled = true;
      notice.textContent = 'Saving…';
      try {
        const result = await request(action, 'save', body);
        // The acknowledgement belongs to this write even if its messages
        // belong to an older draft. Keep anything typed while it was in flight.
        if (result.next) revision.value = result.next;
        if (at === generation) show(result.messages);
        else if (result.conflict) notice.textContent = result.messages.get(notice);
        else notice.textContent = result.saved ? 'Earlier changes saved. You have newer edits.' : 'Check the newer edits.';
        review = result.conflict;
      } catch {
        review = true;
        notice.textContent = 'Save unconfirmed. Check the saved copy before trying again.';
      } finally {
        if (button) button.disabled = false;
        form.removeAttribute('aria-busy');
        saving = false;
        if (at !== generation && check && !composing) timer = setTimeout(validate, 160);
      }
    });
  }

  function choiceField(field) {
    const text = field instanceof HTMLInputElement && field.type === 'text';
    const select = field instanceof HTMLSelectElement && !field.multiple;
    if ((!text && !select) || liveRoot(field)) return false;
    // form= can associate an outside input with a live form.
    return !field.form || !liveRoot(field.form);
  }

  // With no original option, Reset would select the first added value.
  // A disabled default keeps the field absent from the submission.
  const placeholders = new WeakSet();
  function addChoice(field, button, value) {
    if (field.size <= 1 && !field.querySelector('option[selected],option:enabled')) {
      const empty = new Option('', '', true);
      empty.disabled = empty.hidden = true;
      placeholders.add(empty);
      field.add(empty, 0);
    }
    field.add(new Option(button.textContent.trim(), value, false, true));
  }

  // The page fixes the destination. A component may replace the buttons,
  // but a render or reconnect never applies a value to the draft.
  function choices(group) {
    if (liveRoot(group) || group.hasAttribute('data-zev-choices-ready')) return;
    const field = document.getElementById(group.dataset.zevChoicesFor);
    if (!choiceField(field)) return;

    group.addEventListener('click', event => {
      const button = event.target.closest('button[type=button][data-zev-choice]:enabled');
      if (event.defaultPrevented || !button || button.closest('[data-zev-choices-for]') !== group) return;
      const live = liveRoot(button);
      if (live && live.dataset.zevState !== 'connected') return;
      if (!field.isConnected || !choiceField(field) || field.readOnly || field.matches(':disabled')) return;

      const value = button.dataset.zevChoice;
      const select = field instanceof HTMLSelectElement;
      // No selection omits the field. A blank option submits an empty value.
      const before = select ? field.querySelector('option:checked:enabled')?.value : field.value;
      if (value === before) return field.focus();
      if (select) {
        const option = [...field.options].find(item => item.value === value && !placeholders.has(item));
        if (option?.matches(':disabled')) return;
        if (option) option.selected = true;
        else addChoice(field, button, value);
      } else {
        field.value = value;
      }
      if (field.value !== before) field.dispatchEvent(new Event('input', { bubbles: true }));
      field.focus();
    });
    group.setAttribute('data-zev-choices-ready', '');
  }

  for (const form of document.querySelectorAll('form[data-zev-check],form[data-zev-submit]')) enhance(form);
  for (const group of document.querySelectorAll('[data-zev-choices-for]')) choices(group);

  if ('EventSource' in globalThis) {
    for (const out of document.querySelectorAll('output[data-zev-stream]')) {
      if (liveRoot(out) || out.hasAttribute('data-zev-enhanced')) continue;
      const url = local(out.dataset.zevStream);
      if (!url) continue;
      out.setAttribute('data-zev-enhanced', '');
      let stream;
      const connect = () => {
        stream = new EventSource(url);
        stream.onmessage = e => { out.textContent = e.data; };
        stream.onerror = () => {
          out.textContent = stream.readyState === EventSource.CLOSED
            ? 'Live updates unavailable.'
            : 'Reconnecting…';
        };
      };
      globalThis.addEventListener('pagehide', () => stream.close());
      globalThis.addEventListener('pageshow', event => { if (event.persisted) connect(); });
      connect();
    }
  }
})();
