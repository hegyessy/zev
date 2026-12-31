// The textarea lives outside the Live region. Its model includes unsent text.
// Character objects survive local edits, so an acknowledgement can name the
// characters actually sent even if more typing happened during the request.
(() => {
  const draft = document.querySelector('#draft');
  const root = document.querySelector('[data-zev-live]');
  const status = document.querySelector('#sync');
  let base, latest, timer, before;
  let local = [];
  let busy = false, composing = false, paused = false;

  function pause(message) {
    paused = true;
    status.setAttribute('role', 'alert');
    status.textContent = message + ' Copy your text before reloading.';
  }

  // Common characters divide the two drafts into gaps. If both sides
  // removed an original character in a gap, the later replacement wins
  // there. Otherwise preserve both insertions, in commit order.
  function merge(note) {
    const old = new Set(base?.ids);
    const pending = new Map();
    const surviving = new Set(note.ids);
    let run = [], adjacent;
    for (const item of local) {
      if (surviving.has(item.id)) {
        pending.set(item.id, run);
        run = [];
      } else {
        // If a peer replaced the word immediately to our right, its
        // missing first letter can no longer anchor our replacement.
        // The last letter we remove still puts our word before theirs.
        if (item.id && run.length && !run.at(-1).id) {
          const edit = singleEdit(local);
          if (edit?.remove.length && edit.remove.every((id) => surviving.has(id))) {
            adjacent = edit;
            run = [];
          }
        }
        run.push(item);
      }
    }
    const overlap = new Set();
    let anchor = 0;
    const retained = new Set(local.map((item) => item.id));
    for (const id of old) {
      if (pending.has(id)) anchor = id;
      else if (!surviving.has(id) && !retained.has(id)) overlap.add(anchor);
    }
    anchor = 0;
    const next = [];
    function append(items) {
      // A partial overlap must retain the winning writer's entire gap.
      // Reinsert remotely deleted characters with fresh identities.
      for (const item of items) {
        if (overlap.has(anchor)) delete item.id;
        if (!item.id) next.push(item);
      }
    }
    const chars = Array.from(note.text);
    note.ids.forEach((id, i) => {
      if (pending.has(id)) {
        append(pending.get(id));
        anchor = id;
      } else if (adjacent && id === adjacent.remove.at(-1)) {
        return append(adjacent.run);
      } else if (old.has(id) || overlap.has(anchor)) return;
      next.push({ id, char: chars[i] });
    });
    append(run);
    show(next);
    base = note;
  }

  function show(next) {
    const text = next.map((item) => item.char).join('');
    if (draft.value !== text) {
      // Browser selection is in UTF-16 units. Anchor to the nearest surviving
      // character on the left, including local insertions without an ID.
      const positions = new Map();
      let offset = 0;
      for (const item of next) {
        offset += item.char.length;
        positions.set(item.id || item, offset);
      }
      const position = (end) => {
        let at = 0, mapped = 0;
        for (const item of local) {
          at += item.char.length;
          if (at > end) break;
          mapped = positions.get(item.id || item) ?? mapped;
        }
        return mapped;
      };
      const start = position(draft.selectionStart),
        end = position(draft.selectionEnd);
      const direction = draft.selectionDirection, top = draft.scrollTop;
      draft.value = text;
      draft.setSelectionRange(start, end, direction);
      draft.scrollTop = top;
    }
    redraw();
    local = next;
    draft.disabled = false;
  }

  function dirty() {
    return base && (local.length !== base.ids.length || local.some((c, i) => c.id !== base.ids[i]));
  }

  addEventListener('beforeunload', (event) => {
    if (busy || paused || dirty()) {
      event.preventDefault();
      event.returnValue = true;
    }
  });

  function sync(flush = false) {
    if (busy || composing || paused || !latest) return;
    if (base && base.epoch !== latest.epoch) {
      return pause('The document restarted.');
    }
    if (!base || latest.version > base.version) merge(latest);
    cursor();
    if (!dirty()) {
      status.textContent = 'Synced · v' + base.version;
      return;
    }
    if (local.length > 4096 || draft.value.split('\n').length > 256) {
      status.textContent = 'Over the limit. Shorten the draft to resume syncing.';
      return;
    }
    status.textContent = 'Syncing…';
    // Spread synchronized writers over a 50 ms window.
    if (flush) return send();
    timer ??= setTimeout(() => {
      timer = undefined;
      sync(true);
    }, 45 + Math.random() * 50);
  }

  // Trim the shared ends. A retained character inside the remaining
  // span separates independent edits, so keep the full version check.
  function singleEdit(sent) {
    const ids = base.ids;
    let left = 0, end = sent.length, oldEnd = ids.length;
    while (left < end && left < oldEnd && sent[left].id === ids[left]) left++;
    while (end > left && oldEnd > left && sent[end - 1].id === ids[oldEnd - 1]) {
      end--;
      oldEnd--;
    }
    const run = sent.slice(left, end);
    if (run.some((item) => item.id)) return;
    return { run, before: ids[oldEnd] || 0, remove: ids.slice(left, oldEnd) };
  }

  async function send() {
    const sent = local.slice();
    busy = true;
    try {
      const gap = singleEdit(sent);
      const edit = gap
        ? { insert: gap.run.map((item) => item.char).join(''), before: gap.before }
        : { parts: sent.map((item) => item.id || item.char) };
      if (gap?.remove.length) edit.remove = gap.remove;
      const response = await fetch(location.pathname, {
        method: 'POST',
        signal: AbortSignal.timeout(8000),
        headers: {
          'content-type': 'application/json',
          'x-csrf-token': root.dataset.zevCsrf,
        },
        body: JSON.stringify({
          epoch: base.epoch,
          version: base.version,
          ...edit,
        }),
      });
      if (response.status !== 200 && response.status !== 409) {
        return pause('Edit rejected.');
      }
      const note = await response.json();
      if (note.epoch !== base.epoch) return pause('The document restarted.');
      if (response.ok && gap && note.version > base.version + 1) {
        // The server inserted our run immediately before its anchor. Give
        // just those objects their IDs, then merge unseen edits in sync().
        const end = gap.before ? note.ids.indexOf(gap.before) : note.ids.length;
        gap.run.forEach((item, i) => item.id = note.ids[end - gap.run.length + i]);
        base = { ...base, ids: sent.map((item) => item.id) };
      } else if (response.ok) {
        sent.forEach((item, i) => item.id = note.ids[i]);
        base = note;
        // Live may already have delivered a peer pointing into this run.
        if (missingAnchor) redraw();
      }
      if (note.epoch === latest.epoch && note.version > latest.version) latest = note;
    } catch {
      // A lost response can mean the edit committed. Never replay it blindly.
      pause('Could not confirm your last edit.');
    } finally {
      busy = false;
      sync();
    }
  }

  // Positions use the preceding character ID. New characters acquire
  // their IDs on acknowledgement. Collapse movements to one per 100 ms.
  let cursorTimer, drawing, missingAnchor;
  function cursor() {
    if (document.activeElement !== draft || cursorTimer || paused) return;
    cursorTimer = setTimeout(() => {
      cursorTimer = undefined;
      if (composing || paused) return;
      function anchor(at) {
        let id = 0;
        for (const item of local) {
          at -= item.char.length;
          if (at < 0) break;
          if (item.id) id = item.id;
        }
        return id;
      }
      const value = JSON.stringify([anchor(draft.selectionStart), anchor(draft.selectionEnd)]);
      const input = root.querySelector('#position');
      if (!input || value === input.value) return;
      input.value = value;
      input.dispatchEvent(new Event('input', { bubbles: true }));
    }, 100);
  }
  draft.addEventListener('selectionchange', cursor);
  draft.addEventListener('focus', cursor);
  draft.addEventListener('select', cursor);

  // A text-only mirror wraps at the same width as the native textarea.
  // Range gives precise caret/selection rectangles, including wrapped lines.
  const mirror = document.querySelector('#mirror');
  const marks = document.querySelector('#marks');
  const people = document.querySelector('#people');
  const maxMarkers = 12;
  const guestColor = (id) => 'hsl(' + (id * 137 % 360) + ' 68% 34%)';
  let recent = new Map(), rosterKey;
  function draw(now) {
    drawing = undefined;
    missingAnchor = false;
    const form = root.querySelector('#presence');
    if (!form) return;
    const me = Number(form.dataset.guest);
    const next = new Map();
    for (const [id, a, b] of JSON.parse(form.dataset.cursors)) {
      if (id === me) continue;
      const old = recent.get(id);
      next.set(id, old?.a === a && old.b === b ? old : { id, a, b, moved: now });
    }
    recent = next;
    // Presence is independent of which cursors currently fit on screen.
    const roster = next.size > maxMarkers ? next.size + ' others' : [...next.keys()].join(',');
    if (rosterKey !== me + '/' + roster) {
      rosterKey = me + '/' + roster;
      people.dataset.peers = next.size;
      people.textContent = 'You · Guest ' + me;
      if (next.size > maxMarkers) people.append(' · ' + roster);
      else {
        for (const id of next.keys()) {
          const person = document.createElement('span');
          person.textContent = 'Guest ' + id;
          person.style.color = guestColor(id);
          people.append(person);
        }
      }
    }
    if (!next.size) return marks.replaceChildren();
    const positions = new Map([[0, 0]]);
    let offset = 0;
    for (const item of local) {
      offset += item.char.length;
      if (item.id) positions.set(item.id, offset);
    }
    mirror.style.width = draft.clientWidth + 'px';
    const text = draft.value + '\u200b';
    if (mirror.textContent !== text) mirror.textContent = text;
    const box = mirror.getBoundingClientRect();
    const top = box.top + draft.scrollTop;
    const bottom = top + draft.clientHeight;
    const left = box.left + draft.scrollLeft;
    const range = document.createRange();
    // Binary-search the wrapped lines once, so even hundreds of offscreen
    // cursors cost just two offset comparisons each.
    function boundary(edge, y) {
      let lo = 0, hi = text.length;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        range.setStart(mirror.firstChild, mid);
        range.collapse(true);
        if (range.getBoundingClientRect()[edge] < y) lo = mid + 1;
        else hi = mid;
      }
      return lo;
    }
    const crowded = next.size > maxMarkers;
    const first = crowded && top > box.top ? boundary('bottom', top) : 0;
    const last = crowded && bottom < box.bottom ? boundary('top', bottom) : text.length;
    const guests = [...next.values()].sort((x, y) =>
      y.moved - x.moved || Number(y.a !== y.b) - Number(x.a !== x.b)
    );
    const fragment = document.createDocumentFragment();
    let remaining = maxMarkers;
    for (const { id, a, b } of guests) {
      if (!positions.has(a) || !positions.has(b)) {
        missingAnchor = true;
        continue;
      }
      if (positions.get(b) < first || positions.get(a) >= last) continue;
      if (remaining === 0) break;
      remaining--;
      const color = guestColor(id);
      range.setStart(mirror.firstChild, positions.get(a));
      range.setEnd(mirror.firstChild, positions.get(b));
      const mark = (tag, rect) => {
        const node = document.createElement(tag);
        node.style.color = color;
        node.style.left = (rect.left - left) + 'px';
        node.style.top = (rect.top - top) + 'px';
        // Paint the most recent guest above older guests at the same spot.
        fragment.prepend(node);
        return node;
      };
      if (a !== b) {
        for (const rect of range.getClientRects()) {
          if (rect.bottom < top || rect.top >= bottom) continue;
          const area = mark('i', rect);
          area.style.width = rect.width + 'px';
          area.style.height = rect.height + 'px';
        }
      }
      range.collapse(false);
      const rect = range.getBoundingClientRect();
      if (rect.bottom < top || rect.top >= bottom) continue;
      const caret = mark('b', rect);
      const label = document.createElement('span');
      label.textContent = 'Guest ' + id;
      label.style.background = color;
      if (rect.left > box.right - 95) label.style.right = '0';
      caret.append(label);
    }
    marks.replaceChildren(fragment);
  }
  function redraw() {
    drawing ??= requestAnimationFrame(draw);
  }
  draft.addEventListener('scroll', redraw);
  new ResizeObserver(redraw).observe(draft);

  // Keep the rendered preview outside Live. All user text goes into
  // text nodes, including text that looks like HTML.
  function preview(note) {
    document.querySelector('#preview strong').textContent = 'Live preview · v' + note.version;
    const out = document.createDocumentFragment();
    let list;
    for (const line of note.text.split('\n')) {
      if (!line.startsWith('- ')) list = undefined;
      if (!line) continue;
      const prefix = line.match(/^(##? |- )/)?.[0] || '';
      const tag = { '# ': 'h2', '## ': 'h3', '- ': 'li' }[prefix] || 'p';
      const block = document.createElement(tag);
      block.textContent = line.slice(prefix.length);
      if (tag === 'li') {
        if (!list) out.append(list = document.createElement('ul'));
        list.append(block);
      } else out.append(block);
    }
    document.querySelector('#preview article').replaceChildren(out);
  }

  // Each Live view is independently recoverable after a skipped frame.
  // Reuse already applied operations when the checkpoint hasn't changed.
  let checkpoint, streamed, logPrefix = '';
  function receive() {
    const view = root.querySelector('[data-note]');
    if (!view) return;
    redraw();
    const raw = view.dataset.note;
    const log = root.querySelector('[data-inserts]')?.dataset.inserts || '[]';
    // The server appends to a JSON array until it rotates the checkpoint.
    // Decode only the new tail. A reconnect may replace the whole array.
    const prefix = log.slice(0, -1);
    const same = raw === checkpoint && prefix.startsWith(logPrefix);
    if (same && prefix === logPrefix) return;
    const more = same && logPrefix.length > 1 ? '[' + log.slice(logPrefix.length + 1) : log;
    const edits = JSON.parse(more);
    const start = same ? streamed : JSON.parse(raw);
    const chars = Array.from(start.text);
    const ids = start.ids.slice();
    for (const [offset, text, added] of edits) {
      chars.splice(offset, 0, ...text);
      ids.splice(offset, 0, ...added);
    }
    checkpoint = raw;
    logPrefix = prefix;
    streamed = { epoch: start.epoch, version: start.version + edits.length, ids, text: chars.join('') };
    preview(streamed);
    if (!latest || streamed.epoch !== latest.epoch || streamed.version > latest.version) latest = streamed;
    sync();
  }

  draft.addEventListener('compositionstart', () => composing = true);
  draft.addEventListener('compositionend', () => {
    composing = false;
    input();
  });
  draft.addEventListener('beforeinput', (event) => {
    if (event.inputType?.startsWith('history')) {
      before = undefined;
      return;
    }
    before = Array.from(draft.value.slice(0, draft.selectionStart)).length;
    if (event.inputType === 'deleteContentBackward' && draft.selectionStart === draft.selectionEnd) {
      before = Math.max(0, before - 1);
    }
  });
  function input() {
    cursor();
    redraw();
    const chars = Array.from(draft.value);
    let left = 0, right = 0;
    while (
      left < (before ?? Infinity) && left < local.length &&
      local[left].char === chars[left]
    ) left++;
    before = undefined;
    while (
      right < Math.min(chars.length, local.length) - left &&
      local.at(-1 - right).char === chars.at(-1 - right)
    ) right++;
    local = local.slice(0, left).concat(
      chars.slice(left, chars.length - right).map((char) => ({ char })),
      local.slice(local.length - right),
    );
    sync();
  }
  draft.addEventListener('input', input);
  root.addEventListener('zev:updated', receive);
  receive();
})();
